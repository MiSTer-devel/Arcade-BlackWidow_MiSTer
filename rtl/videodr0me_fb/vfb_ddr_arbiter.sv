// ============================================================================
// Fixed-priority DDRAM burst arbiter.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Priority is readout, flush, fill, then composition.
// Game and video resets block new requests while the active Avalon burst drains.
// Keep the DDR bridge active until the last accepted beat completes.
// vfb_top resets the clients when reset_busy and arbiter_idle are both high.
// ============================================================================

`default_nettype none

module vfb_ddr_arbiter (
	input  wire         clk_sys,
	input  wire         rst_sys,
	input  wire         cache_reset_active,

	// DDRAM interface
	input  wire         DDRAM_BUSY,
	output logic [7:0]  DDRAM_BURSTCNT,
	output logic [28:0] DDRAM_ADDR,
	output wire         DDRAM_RD,
	output wire         DDRAM_WE,
	output wire  [63:0] DDRAM_DIN,
	output wire  [7:0]  DDRAM_BE,
	input  wire  [63:0] DDRAM_DOUT,
	input  wire         DDRAM_DOUT_READY,

	// Client interfaces

	// Framebuffer readout (highest priority)
	input  wire         readout_ready,
	output logic        readout_grant,
	input  wire  [28:0] readout_addr,
	input  wire  [7:0]  readout_burstcnt,
	output logic [63:0] readout_data,
	output logic        readout_data_valid,

	// Cache fill
	input  wire         fill_ready,
	output logic        fill_grant,
	input  wire  [28:0] fill_addr,
	input  wire  [7:0]  fill_burstcnt,
	output logic [63:0] fill_data,
	output logic        fill_data_valid,

	// Cache flush
	input  wire         flush_ready,
	output logic        flush_grant,
	output logic        flush_done,     // Pulse: last beat accepted
	input  wire  [28:0] flush_addr,
	input  wire  [7:0]  flush_burstcnt,
	input  wire  [63:0] flush_din,      // Current beat data from requester
	input  wire  [7:0]  flush_be,       // Current beat byte enables
	output wire         flush_advance,  // Beat accepted; present next beat

	// Composition (lowest priority)
	input  wire         compose_read_ready,
	output logic        compose_read_grant,
	input  wire  [28:0] compose_read_addr,
	input  wire  [7:0]  compose_read_burstcnt,
	output logic [63:0] compose_read_data,
	output logic        compose_read_data_valid,

	input  wire         compose_write_ready,
	output logic        compose_write_grant,
	output logic        compose_write_done,
	input  wire  [28:0] compose_write_addr,
	input  wire  [7:0]  compose_write_burstcnt,
	input  wire  [63:0] compose_write_data,
	input  wire  [7:0]  compose_write_be,
	output wire         compose_write_advance,

	output wire         arbiter_idle,
	output wire         reset_busy          // Active during reset or burst drain
);

	typedef enum logic [2:0] {
		ARB_IDLE,
		ARB_READOUT,
		ARB_FILL,
		ARB_FLUSH,
		ARB_COMPOSE_READ,
		ARB_COMPOSE_WRITE
	} arb_state_t;

	arb_state_t arb_state     = ARB_IDLE;
	logic [8:0] burst_counter = 0;
	logic [8:0] burst_target  = 0;    // Beats in the current burst

	// rst_sys is synchronous to clk_sys at this module boundary. Retain a short
	// request until an in-flight burst reaches its mandatory safe boundary.
	logic  reset_pending = 0;
	assign reset_busy    = rst_sys || reset_pending;

	// Grant and issue the burst on the same clock after checking its starting address.
	logic internal_rd = 0;
	logic internal_we = 0;

	// Cache and compositor requests are one tile each. Readout issues only nonempty
	// runs of 1 to 7 tiles (16 to 112 64-bit words, 128 to 896 bytes).
	// The producers bound the length, so the grant path checks only the start.
	function automatic logic is_safe_address(input logic [28:0] addr);
		is_safe_address = (addr >= vfb_layout_pkg::VFB_FRAMEBUFFER_BASE) &&
		                  (addr <= vfb_layout_pkg::VFB_FRAMEBUFFER_LAST);
	endfunction

	assign DDRAM_WE = internal_we;
	assign DDRAM_RD = internal_rd;

	assign DDRAM_DIN = (arb_state == ARB_FLUSH) ? flush_din :
	                   (arb_state == ARB_COMPOSE_WRITE) ? compose_write_data : 64'd0;
	assign DDRAM_BE  = (arb_state == ARB_FLUSH) ? flush_be :
	                   (arb_state == ARB_COMPOSE_WRITE) ? compose_write_be : 8'h00;

	assign flush_advance         = (arb_state == ARB_FLUSH) && DDRAM_WE && !DDRAM_BUSY;
	assign compose_write_advance = (arb_state == ARB_COMPOSE_WRITE) && DDRAM_WE && !DDRAM_BUSY;
	assign arbiter_idle          = (arb_state == ARB_IDLE);

	wire         last_beat = (burst_counter == burst_target - 9'd1);
	logic        grant_valid;
	arb_state_t  grant_state;
	logic [28:0] grant_addr;
	logic  [7:0] grant_burst;
	logic        grant_is_write;

	always_comb begin
		grant_valid    =  1'b0;
		grant_state    = ARB_IDLE;
		grant_addr     = 29'd0;
		grant_burst    =  8'd0;
		grant_is_write =  1'b0;

		if (readout_ready) begin
			grant_valid = 1'b1;
			grant_state = ARB_READOUT;
			grant_addr  = readout_addr;
			grant_burst = readout_burstcnt;
		end else if (flush_ready) begin
			grant_valid    = 1'b1;
			grant_state    = ARB_FLUSH;
			grant_addr     = flush_addr;
			grant_burst    = flush_burstcnt;
			grant_is_write = 1'b1;
		end else if (fill_ready) begin
			grant_valid = 1'b1;
			grant_state = ARB_FILL;
			grant_addr  = fill_addr;
			grant_burst = fill_burstcnt;
		end else if (compose_read_ready) begin
			grant_valid = 1'b1;
			grant_state = ARB_COMPOSE_READ;
			grant_addr  = compose_read_addr;
			grant_burst = compose_read_burstcnt;
		end else if (compose_write_ready) begin
			grant_valid    = 1'b1;
			grant_state    = ARB_COMPOSE_WRITE;
			grant_addr     = compose_write_addr;
			grant_burst    = compose_write_burstcnt;
			grant_is_write = 1'b1;
		end
	end

	always_ff @(posedge clk_sys) begin
		// Hold the request through waitrequest and drain every accepted beat before reset.
		if (rst_sys) begin
			reset_pending <= 1'b1;
		end else if (arb_state == ARB_IDLE) begin
			reset_pending <= 1'b0;
		end

		// Pulses remain low unless set below.
		readout_grant           <= 0;
		fill_grant              <= 0;
		flush_grant             <= 0;
		flush_done              <= 0;
		compose_read_grant      <= 0;
		compose_write_grant     <= 0;
		compose_write_done      <= 0;
		readout_data_valid      <= 0;
		fill_data_valid         <= 0;
		compose_read_data_valid <= 0;

		case (arb_state)
			ARB_IDLE: begin
				burst_counter <= 0;

				// Maximum last word = 0x06440000 + (0xffff << 4) + 112 - 1 = 0x0654005f.
				// This stays within VFB_FRAMEBUFFER_LAST even at the largest tile index.
				if (!reset_busy && !cache_reset_active && grant_valid) begin
					// Reject an invalid start before grant. After grant the owner must
					// complete every beat before reset can release the bus.
					if (is_safe_address(grant_addr)) begin
						arb_state      <= grant_state;
						if (grant_is_write) internal_we <= 1'b1;
						else                internal_rd <= 1'b1;
						DDRAM_ADDR     <= grant_addr;
						DDRAM_BURSTCNT <= grant_burst;
						burst_target   <= {1'b0, grant_burst};
						case (grant_state)
							ARB_READOUT:       readout_grant       <= 1'b1;
							ARB_FLUSH:         flush_grant         <= 1'b1;
							ARB_FILL:          fill_grant          <= 1'b1;
							ARB_COMPOSE_READ:  compose_read_grant  <= 1'b1;
							ARB_COMPOSE_WRITE: compose_write_grant <= 1'b1;
							default: ;
						endcase
					end else begin
						reset_pending <= 1'b1;
					end
				end
			end

			ARB_READOUT, ARB_FILL, ARB_COMPOSE_READ: begin
				if (DDRAM_RD && !DDRAM_BUSY) internal_rd <= 0;

				if (DDRAM_DOUT_READY) begin
					if (!reset_busy) begin
						case (arb_state)
							ARB_READOUT: begin
								readout_data       <= DDRAM_DOUT;
								readout_data_valid <= 1'b1;
							end
							ARB_FILL: begin
								fill_data       <= DDRAM_DOUT;
								fill_data_valid <= 1'b1;
							end
							default: begin
								compose_read_data       <= DDRAM_DOUT;
								compose_read_data_valid <= 1'b1;
							end
						endcase
					end
					burst_counter <= burst_counter + 1'b1;
					if (last_beat) arb_state <= ARB_IDLE;
				end
			end

			ARB_FLUSH, ARB_COMPOSE_WRITE: begin
				if (flush_advance || compose_write_advance) begin
					burst_counter <= burst_counter + 1'b1;
					if (last_beat) begin
						internal_we <= 1'b0;
						if (!reset_busy) begin
							if (arb_state == ARB_FLUSH) flush_done         <= 1'b1;
							else                        compose_write_done <= 1'b1;
						end
						arb_state <= ARB_IDLE;
					end
				end
			end

			default: begin
				arb_state               <= ARB_IDLE;
				reset_pending           <= 1'b0;
				internal_rd             <= 1'b0;
				internal_we             <= 1'b0;
				burst_counter           <=   '0;
				burst_target            <=   '0;
				readout_data_valid      <= 1'b0;
				fill_data_valid         <= 1'b0;
				flush_done              <= 1'b0;
				compose_read_data_valid <= 1'b0;
				compose_write_done      <= 1'b0;
			end
		endcase
	end

endmodule
`default_nettype wire

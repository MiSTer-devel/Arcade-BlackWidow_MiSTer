// ============================================================================
// Line-local RLE decoder for post-decay display words.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// The run FIFO supplies one pixel per active advance. During horizontal
// blanking, skip_run retires the rest of the current run in one advance.
// ============================================================================

`default_nettype none

module vfb_rle_decoder (
	input  wire         clk_sys,
	input  wire         reset,

	input  wire         token_valid,
	output logic        token_ready,
	input  wire  [15:0] token_data,
	input  wire         token_eol,

	// Sample canonical_out on the rising edge with advance asserted.
	// After the edge, pixel_valid reports each successful advance, including a
	// skip_run that consumes the rest of a run. line_done marks the final run's end.
	input  wire         advance,
	input  wire         skip_run,
	output logic [15:0] canonical_out,
	output logic        pixel_valid,
	output logic        line_done,
	output logic        underflow // Sticky until reset: empty advance or unsupported opcode
);

	localparam integer RUN_FIFO_DEPTH = 16;
	localparam integer RUN_FIFO_AW    = $clog2(RUN_FIFO_DEPTH);

	logic [15:0] previous_sample;
	(* ramstyle = "logic" *)
	logic [15:0]            fifo_sample [0:RUN_FIFO_DEPTH-1];
	logic [11:0]            fifo_count [0:RUN_FIFO_DEPTH-1];
	logic                   fifo_eol [0:RUN_FIFO_DEPTH-1];
	logic [RUN_FIFO_AW-1:0] fifo_wr_ptr;
	logic [RUN_FIFO_AW-1:0] fifo_rd_ptr;
	// Keep occupancy separate from the empty/full predicates during retiming.
	(* preserve, dont_retime *) logic [RUN_FIFO_AW:0] fifo_used;
	logic [15:0] run_sample;
	logic [11:0] run_remaining;
	logic        run_eol;

	wire fifo_full    = (fifo_used == RUN_FIFO_DEPTH);
	wire fifo_empty   = (fifo_used == 0);
	wire consume_run  = advance && (run_remaining != 0);
	wire consume_fifo = advance && (run_remaining == 0) && !fifo_empty;
	wire fifo_pop     = consume_fifo;

	logic        token_supported;
	logic [15:0] push_sample;
	logic [11:0] push_count;
	always_comb begin
		token_supported =  1'b1;
		push_sample     = 16'd0;
		push_count      = 12'd0;

		if (token_data[15]) begin
			push_sample = {1'b0, token_data[14:0]};
			push_count  = 12'd1;
		end else begin
			push_count = {1'b0, token_data[10:0]} + 1'b1;
			// The encoder clears bits 14:13 on runs. Ignore those reserved bits
			// because rejecting a run also discards its end-of-line flag.
			case (token_data[12:11])
				2'b00:   push_sample     = 16'd0;
				2'b01:   push_sample     = previous_sample;
				default: token_supported = 1'b0;
			endcase
		end
	end

	// Resume input one clock after a full FIFO pops.
	assign token_ready = !fifo_full;
	wire   fifo_push   = token_valid && token_ready && token_supported;

	always_comb begin
		if (run_remaining != 0)
			canonical_out = run_sample;
		else if (!fifo_empty)
			canonical_out = fifo_sample[fifo_rd_ptr];
		else
			canonical_out = 16'd0;
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			previous_sample <= 16'd0;
			fifo_wr_ptr     <=    '0;
			fifo_rd_ptr     <=    '0;
			fifo_used       <=    '0;
			run_sample      <= 16'd0;
			run_remaining   <= 12'd0;
			run_eol         <=  1'b0;
			pixel_valid     <=  1'b0;
			line_done       <=  1'b0;
			underflow       <=  1'b0;
		end else begin
			pixel_valid <= 1'b0;
			line_done   <= 1'b0;

			if (token_valid && token_ready) begin
				if (token_supported) begin
					fifo_sample[fifo_wr_ptr] <= push_sample;
					fifo_count[fifo_wr_ptr]  <= push_count;
					fifo_eol[fifo_wr_ptr]    <= token_eol;
					fifo_wr_ptr              <= fifo_wr_ptr + 1'b1;
					if (token_data[15])
						previous_sample <= push_sample;
					else if (token_data[12:11] == 2'b00)
						previous_sample <= 16'd0;
					if (token_eol) previous_sample <= 16'd0;
				end else begin
					underflow <= 1'b1;
				end
			end

			if (consume_run) begin
				pixel_valid <= 1'b1;
				if (skip_run || run_remaining == 12'd1) begin
					run_remaining <= 12'd0;
					if (run_eol) line_done <= 1'b1;
				end else begin
					run_remaining <= run_remaining - 1'b1;
				end
			end else if (consume_fifo) begin
				pixel_valid <= 1'b1;
				run_sample  <= fifo_sample[fifo_rd_ptr];
				run_eol     <= fifo_eol[fifo_rd_ptr];
				if (skip_run || fifo_count[fifo_rd_ptr] == 12'd1) begin
					run_remaining <= 12'd0;
					if (fifo_eol[fifo_rd_ptr]) line_done <= 1'b1;
				end else begin
					run_remaining <= fifo_count[fifo_rd_ptr] - 1'b1;
				end
				fifo_rd_ptr <= fifo_rd_ptr + 1'b1;
			end else if (advance) begin
				underflow <= 1'b1;
			end

			case ({fifo_push, fifo_pop})
				2'b10:   fifo_used <= fifo_used + 1'b1;
				2'b01:   fifo_used <= fifo_used - 1'b1;
				default: fifo_used <= fifo_used;
			endcase
		end
	end

endmodule

`default_nettype wire

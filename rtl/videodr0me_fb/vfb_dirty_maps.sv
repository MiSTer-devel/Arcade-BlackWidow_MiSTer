// ============================================================================
// Per-buffer dirty tile maps, display lookup and background clear.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module vfb_dirty_maps #(
	parameter integer BUFFER_COUNT = vfb_layout_pkg::VFB_BUFFER_COUNT,
	parameter integer BUF_IDX_W    = $clog2(BUFFER_COUNT)
) (
	input wire         clk_sys,
	input wire         rst_sys,
	input wire  [11:0] FB_HEIGHT,

	output logic                 clearer_init_done = 0,
	input  wire                  clear_req,
	input  wire  [BUF_IDX_W-1:0] clear_buf_idx,
	output logic                 clear_done,

	input  wire  [BUF_IDX_W-1:0]                          buf_draw,
	input  wire  [BUFFER_COUNT-1:0]                       buf_draw_hot,
	input  wire  [vfb_layout_pkg::VFB_TILEMAP_ADDR_W-1:0] draw_tilemap_addr,
	input  wire                                           draw_mark,
	output wire                                           draw_tile_dirty,

	input  wire  [BUF_IDX_W-1:0]                          buf_display,
	input  wire                                           display_valid,
	input  wire  [vfb_layout_pkg::VFB_TILEMAP_ADDR_W-1:0] display_tile_addr,
	output wire                                           display_tile_dirty,

	input  wire  [vfb_layout_pkg::VFB_TILEMAP_ADDR_W-1:0] compose_tilemap_addr,
	input  wire  [BUFFER_COUNT-1:0]                       compose_tilemap_write_hot,
	input  wire                                           compose_tilemap_write_din,
	output logic [BUFFER_COUNT-1:0]                       compose_tilemap_dout
);
	import vfb_layout_pkg::*;

	localparam TILEMAP_DEPTH = 1 << VFB_TILEMAP_ADDR_W;

	// At 192 entries per row, 15 address bits cover 170 complete tile rows (1360 lines).
	// The 1440 x 1080 raster uses 180 x 135 tiles and ends at index 25907.
	logic [VFB_TILEMAP_ADDR_W-1:0] buf_tilemap_addr [0:BUFFER_COUNT-1];
	logic                          buf_tilemap_we [0:BUFFER_COUNT-1];
	logic                          buf_tilemap_din [0:BUFFER_COUNT-1];
	logic                          buf_tilemap_dout [0:BUFFER_COUNT-1];

	genvar g;
	generate
		for (g = 0; g < BUFFER_COUNT; g++) begin : gen_dirty_ram
			(* ramstyle = "no_rw_check, M10K" *) logic buf_tilemap [0:TILEMAP_DEPTH-1];
			// Each buffer has its own tilemap. Port A handles display reads, clears,
			// draw accesses and composition writes. Buffer ownership selects one client.
			// Port B reads the tilemap for composition.
			wire                          compose_write       = compose_tilemap_write_hot[g];
			wire                          tilemap_port_a_we   = compose_write || buf_tilemap_we[g];
			wire [VFB_TILEMAP_ADDR_W-1:0] tilemap_port_a_addr = compose_write ? compose_tilemap_addr
			                                                                  : buf_tilemap_addr[g];
			wire                          tilemap_port_a_din  = compose_write ?
			                                                    compose_tilemap_write_din :
			                                                    buf_tilemap_din[g];

			always_ff @(posedge clk_sys) begin
				if (tilemap_port_a_we) buf_tilemap[tilemap_port_a_addr] <= tilemap_port_a_din;
				buf_tilemap_dout[g]     <= buf_tilemap[tilemap_port_a_addr];
				compose_tilemap_dout[g] <= buf_tilemap[compose_tilemap_addr];
			end
		end
	endgenerate

	// Tilemap clearing.
	logic [VFB_TILEMAP_ADDR_W-1:0] bg_clear_tile;
	logic [BUF_IDX_W-1:0]          active_clear_buf;

	typedef enum logic [1:0] {
		CLEAR_INIT,
		CLEAR_IDLE,
		CLEAR_PROCESS,
		CLEAR_WAIT_FINISH
	} clear_state_t;
	clear_state_t clear_state = CLEAR_INIT;

	always_ff @(posedge clk_sys) begin
		if (rst_sys) clearer_init_done <= 0;
		else if (!clearer_init_done && clear_state != CLEAR_INIT)
			clearer_init_done <= 1;
	end

	// Resolution-dependent clear limit for CLEAR_PROCESS (3-cycle pipeline from FB_HEIGHT).
	// FB_HEIGHT only changes during a framebuffer reset sequence, after which
	// CLEAR_INIT sweeps the full tilemap before CLEAR_PROCESS uses tilemap_max.
	localparam logic [8:0]                    TILE_ROWS_DEFAULT       = vfb_tile_rows(12'd480);
	localparam logic [15:0]                   TILEMAP_ENTRIES_DEFAULT =
	    vfb_tilemap_entries(TILE_ROWS_DEFAULT);
	localparam logic [VFB_TILEMAP_ADDR_W-1:0] TILEMAP_MAX_DEFAULT     =
	    VFB_TILEMAP_ADDR_W'(TILEMAP_ENTRIES_DEFAULT - 16'd1);

	logic [8:0]                    tile_rows_r       = TILE_ROWS_DEFAULT;
	logic [15:0]                   tilemap_entries_r = TILEMAP_ENTRIES_DEFAULT;
	logic [VFB_TILEMAP_ADDR_W-1:0] tilemap_max       = TILEMAP_MAX_DEFAULT;

	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			tile_rows_r       <= TILE_ROWS_DEFAULT;
			tilemap_entries_r <= TILEMAP_ENTRIES_DEFAULT;
			tilemap_max       <= TILEMAP_MAX_DEFAULT;
		end else begin
			tile_rows_r       <= vfb_tile_rows(FB_HEIGHT);
			tilemap_entries_r <= vfb_tilemap_entries(tile_rows_r);
			tilemap_max       <= tilemap_entries_r[VFB_TILEMAP_ADDR_W-1:0] - 1'b1;
		end
	end

	// Delay buf_display to match the tilemap RAM.
	logic [BUF_IDX_W-1:0] buf_display_d1;
	always_ff @(posedge clk_sys) begin
		buf_display_d1 <= buf_display;
	end

	// Report clean until initialization completes.
	assign display_tile_dirty = (clearer_init_done &&
	                             display_valid) ? buf_tilemap_dout[buf_display_d1] : 1'b0;
	assign draw_tile_dirty    = buf_tilemap_dout[buf_draw];

	always_comb begin
		for (int i=0; i<BUFFER_COUNT; i++) begin
			buf_tilemap_we[i]   = 0;
			buf_tilemap_addr[i] = 0;
			buf_tilemap_din[i]  = 0;
		end

		if (!clearer_init_done) begin
			for (int i=0; i<BUFFER_COUNT; i++) begin
				buf_tilemap_addr[i] = bg_clear_tile;
				buf_tilemap_din[i]  = 0;
				buf_tilemap_we[i]   = 1;
			end
		end else begin
			for (int i=0; i<BUFFER_COUNT; i++) begin
				automatic logic is_display = display_valid && (buf_display == BUF_IDX_W'(i));
				automatic logic is_clear   = (clear_state == CLEAR_PROCESS &&
				                              active_clear_buf == BUF_IDX_W'(i));
				automatic logic is_draw    = buf_draw_hot[i];

				if (is_display) begin
					buf_tilemap_addr[i] = display_tile_addr;
				end else if (is_clear) begin
					buf_tilemap_addr[i] = bg_clear_tile;
					buf_tilemap_we[i]   = 1;
					buf_tilemap_din[i]  = 0;
				end else if (is_draw) begin
					buf_tilemap_addr[i] = draw_tilemap_addr;
					buf_tilemap_we[i]   = draw_mark;
					buf_tilemap_din[i]  = draw_mark;
				end
			end
		end
	end

	// Clear tilemaps.
	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			clear_state      <= CLEAR_INIT;
			bg_clear_tile    <=  0;
			clear_done       <=  0;
			active_clear_buf <= '0;
		end else begin
			case (clear_state)
				CLEAR_INIT: begin
					if (bg_clear_tile == VFB_TILEMAP_ADDR_W'(TILEMAP_DEPTH-1)) begin
						clear_state   <= CLEAR_IDLE;
						bg_clear_tile <= 0;
					end else begin
						bg_clear_tile <= bg_clear_tile + 1'b1;
					end
				end

				CLEAR_IDLE: begin
					if (clear_req) begin
						bg_clear_tile    <= 0;
						active_clear_buf <= clear_buf_idx;  // Keep fixed for the sweep.
						clear_state      <= CLEAR_PROCESS;
					end
				end

				CLEAR_PROCESS: begin
					if (bg_clear_tile >= tilemap_max) clear_state <= CLEAR_WAIT_FINISH;
					else bg_clear_tile <= bg_clear_tile + 1'b1;
				end

				CLEAR_WAIT_FINISH: begin
					// Hold completion until the request is released.
					if (!clear_req) begin
						clear_done  <= 0;
						clear_state <= CLEAR_IDLE;
					end else begin
						clear_done <= 1;
					end
				end
			endcase
		end
	end
endmodule
`default_nettype wire

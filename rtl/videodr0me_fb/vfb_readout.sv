// ============================================================================
// Framebuffer readout and Atari display conversion.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module vfb_readout #(
	parameter MAX_BURST_TILES = 7
) (
	input  wire  clk_sys,
	input  wire  reset,

	// DDRAM read interface
	output logic        readout_ready,
	input  wire         readout_grant,
	output logic [15:0] readout_tile_id,
	output logic [7:0]  readout_burstcnt,
	input  wire  [63:0] readout_data,
	input  wire         readout_data_valid,

	output logic        vbl_swap_req,
	input  wire         frame_start_req,
	output wire         readout_hold,

	// Video output
	output logic [15:0] CANONICAL_PIXEL,
	output logic [23:0] VISIBLE_RGB,
	output logic        VGA_HS,
	output logic        VGA_VS,
	output logic        VGA_HBLANK,
	output logic        VGA_VBLANK,

	input  wire  [10:0] h_cnt,
	input  wire  [10:0] v_cnt,
	input  wire         ce_pix,
	input  wire         hsync,
	input  wire         vsync,
	input  wire         hblank,
	input  wire         vblank,

	input  wire  [11:0] RENDER_WIDTH,
	input  wire  [11:0] RENDER_HEIGHT,

	input wire [1:0] intra_frame_mode,
	input wire [3:0] draw_idx,
	input wire [63:0] phosphor_age_map,
	input wire display_is_composed, expand_highlights,
	input wire [7:0] flash_level,

	output logic [vfb_layout_pkg::VFB_TILEMAP_ADDR_W-1:0] display_tile_addr,
	input  wire                                           display_tile_dirty
);
	import vfb_layout_pkg::*;

	initial begin
		if (MAX_BURST_TILES < 1 || MAX_BURST_TILES > 7)
			$error("vfb_readout MAX_BURST_TILES must be between 1 and 7");
	end

	// Each row buffer holds the active tiles plus one guard tile for blanking.
	// Split the row between 2K and 1K word banks.
	localparam ROW_TILES      = vfb_tile_columns(12'(VFB_MAX_ACTIVE_WIDTH)) + 1;
	localparam ROW_LOW_WORDS  = 2048;
	localparam ROW_HIGH_WORDS = 1024;
	logic [11:0] render_width_q  = 12'd720;
	logic [11:0] render_height_q = 12'd480;

	always_ff @(posedge clk_sys) begin
		render_width_q  <= RENDER_WIDTH;
		render_height_q <= RENDER_HEIGHT;
	end

	(* ramstyle = "M10K" *) logic [63:0] buffer_0_low [0:ROW_LOW_WORDS-1];
	(* ramstyle = "M10K" *) logic [63:0] buffer_0_high [0:ROW_HIGH_WORDS-1];
	(* ramstyle = "M10K" *) logic [63:0] buffer_1_low [0:ROW_LOW_WORDS-1];
	(* ramstyle = "M10K" *) logic [63:0] buffer_1_high [0:ROW_HIGH_WORDS-1];

	logic buf_state;

	// Register timing before tile addressing and edge detection.
	logic [10:0] h_cnt_r, v_cnt_r;
	logic        hsync_r, vsync_r, hblank_r, vblank_r;
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			// Reset registered timing state so the line-edge detector restarts
			// from a known blank state.
			h_cnt_r  <= 0;
			v_cnt_r  <= 0;
			hsync_r  <= 1'b1;
			vsync_r  <= 1'b1;
			hblank_r <= 1;
			vblank_r <= 1;
		end else begin
			h_cnt_r  <= h_cnt;
			v_cnt_r  <= v_cnt;
			hsync_r  <= hsync;
			vsync_r  <= vsync;
			hblank_r <= hblank;
			vblank_r <= vblank;
		end
	end

	// Detect line and VBLANK edges.
	logic [10:0] prev_h_cnt;
	logic        prev_hblank_r;
	logic        advance_row;
	logic [7:0]  advance_fetch_y;

	typedef enum logic [2:0] {
		IDLE,
		SCAN_WAIT,
		SCAN_CAPTURE,
		SCAN_DECIDE,
		ZERO_DATA,
		BURST_REQ,
		BURST_WAIT,
		BURST_DATA
	} fetch_state_t;
	fetch_state_t fetch_state = IDLE;

	// Keep the tilemap and DDR base aligned until the arbiter latches the burst.
	// Local zero fill and returning data no longer depend on the display selection.
	assign readout_hold = !frame_start_req && (fetch_state != IDLE) &&
	                      (fetch_state != ZERO_DATA) && (fetch_state != BURST_DATA);

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			prev_h_cnt      <= 0;
			prev_hblank_r   <= 1;
			advance_row     <= 0;
			advance_fetch_y <= 0;
			vbl_swap_req    <= 0;
		end else begin
			prev_h_cnt    <= h_cnt_r;
			prev_hblank_r <= hblank_r;

			advance_row   <= 0;
			vbl_swap_req  <= 0;

			// Start a new output line.
			if (h_cnt_r == 0 && prev_h_cnt != 0) begin
				if (v_cnt_r == render_height_q) begin
					// VBLANK starts: request a display-buffer handoff.
					vbl_swap_req <= 1;
				end
			end

			// At horizontal blank on the last line of each eight-line tile row,
			// switch banks only if the next row is complete.
			// If the fetch is late, repeat the current eight lines to avoid a black stripe
			// through the picture or a partially written row.
			if (!prev_hblank_r && hblank_r) begin
				if ((v_cnt_r + 11'd1) < render_height_q && v_cnt_r[2:0] == 3'd7) begin
					if (fetch_state == IDLE) begin
						advance_row     <= 1;
						advance_fetch_y <= v_cnt_r[10:3] + 8'd2;
					end
				end
			end
		end
	end

	// Tile-grid dimensions change only with the video mode.
	logic [8:0] render_tile_cols;  // ceil(RENDER_WIDTH / 8)
	logic [8:0] render_tile_rows;  // ceil(RENDER_HEIGHT / 8)
	logic [8:0] render_last_tile_col;
	wire  [8:0] tile_cols_next = vfb_tile_columns(render_width_q);
	always_ff @(posedge clk_sys) begin
		render_tile_cols <= tile_cols_next;
		render_tile_rows <= vfb_tile_rows(render_height_q);
		// Keep the row-end threshold aligned with the same width sample.
		render_last_tile_col <= (tile_cols_next == 0) ? 9'd0 : tile_cols_next - 9'd1;
	end

	logic [7:0]                    fetch_tile_x;
	logic [7:0]                    target_fetch_y;
	(* preserve, dont_merge *)
	logic [VFB_TILEMAP_ADDR_W-1:0] fetch_tile_addr;
	logic                          row0_prefetch_active;
	logic                          scan_tile_dirty = 1'b0;

	logic [7:0] run_start_x;
	logic [4:0] run_length;      // Tile count, up to MAX_BURST_TILES.
	logic [3:0] zero_word_cnt;   // 0 to 15 for inline zeroing
	logic [8:0] burst_beat_cnt;  // Zero-based beat index within the burst.

	assign display_tile_addr = fetch_tile_addr;

	wire row_end  = ({1'b0, fetch_tile_x} >= render_last_tile_col);
	wire row_done = ({4'd0, fetch_tile_x} >= {3'd0, render_tile_cols});

	// Row-buffer write pipeline.
	logic        bram_we_r;
	logic        bram_buf_r;
	logic [11:0] bram_addr_r;
	logic [63:0] bram_data_r;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			fetch_state          <= IDLE;
			readout_ready        <=    0;
			buf_state            <=    0;
			bram_we_r            <=    0;
			fetch_tile_addr      <=    0;
			row0_prefetch_active <=    0;
			scan_tile_dirty      <= 1'b0;
		end else begin
			// Restart prefetch at row zero after reset or at vertical blanking.
			// A mid-frame EOF handoff keeps the current scan position.
			if (frame_start_req) begin
				buf_state            <= 0;
				target_fetch_y       <= 0;
				fetch_tile_x         <= 0;
				fetch_tile_addr      <= 0;
				run_length           <= 0;
				fetch_state          <= SCAN_WAIT;
				readout_ready        <= 0;
				row0_prefetch_active <= 1;
			end else begin
				logic finish_row;
				finish_row = 1'b0;
				case (fetch_state)
					IDLE: begin
						if (advance_row) begin
							buf_state      <= ~buf_state;
							target_fetch_y <= advance_fetch_y;
							// Fetch only if the following row is visible.
							if ({1'b0, advance_fetch_y} < render_tile_rows) begin
								fetch_tile_x    <= 0;
								fetch_tile_addr <= vfb_tile_row_addr(advance_fetch_y);
								run_length      <= 0;
								fetch_state     <= SCAN_WAIT;
							end
						end
					end

					SCAN_WAIT: begin
						// Wait one cycle for the synchronous tilemap query.
						fetch_state <= SCAN_CAPTURE;
					end

					SCAN_CAPTURE: begin
						scan_tile_dirty <= display_tile_dirty;
						fetch_state     <= SCAN_DECIDE;
					end

					SCAN_DECIDE: begin
						if (scan_tile_dirty) begin
							if (run_length == 0) run_start_x <= fetch_tile_x;
							run_length      <= run_length + 5'd1;
							fetch_tile_x    <= fetch_tile_x + 8'd1;
							fetch_tile_addr <= fetch_tile_addr + 1'd1;
							if (row_end || run_length + 5'd1 == MAX_BURST_TILES[4:0])
								fetch_state <= BURST_REQ;
							else
								fetch_state <= SCAN_WAIT;
						end else if (run_length > 0) begin
							// Request the pending dirty run before checking this clean tile again.
							fetch_state <= BURST_REQ;
						end else begin
							// No dirty run is pending; clear the clean tile locally.
							zero_word_cnt <= 0;
							fetch_state   <= ZERO_DATA;
						end
					end

					ZERO_DATA: begin
						if (zero_word_cnt == 4'd15) begin
							if (row_end) begin
								finish_row = 1'b1;
							end else begin
								fetch_tile_x    <= fetch_tile_x + 8'd1;
								fetch_tile_addr <= fetch_tile_addr + 1'd1;
								fetch_state     <= SCAN_WAIT;
							end
						end else begin
							zero_word_cnt <= zero_word_cnt + 4'd1;
						end
					end

					BURST_REQ: begin
						readout_ready    <= 1;
						readout_tile_id  <= {target_fetch_y, run_start_x};
						readout_burstcnt <= {run_length[3:0], 4'b0000}; // 16 beats per tile
						burst_beat_cnt   <= 0;
						fetch_state      <= BURST_WAIT;
					end

					BURST_WAIT: begin
						if (readout_grant) begin
							readout_ready <= 0;
							fetch_state   <= BURST_DATA;
						end
					end

					BURST_DATA: begin
						if (readout_data_valid) begin
							if (burst_beat_cnt + 9'd1 == {1'b0, readout_burstcnt}) begin
								run_length <= 0;
								if (row_done) begin
									finish_row = 1'b1;
								end else begin
									fetch_state <= SCAN_WAIT;
								end
							end else begin
								burst_beat_cnt <= burst_beat_cnt + 9'd1;
							end
						end
					end
				endcase

				if (finish_row) begin
					if (row0_prefetch_active) begin
						row0_prefetch_active <= 0;
						buf_state            <= ~buf_state;
						target_fetch_y       <= 8'd1;
						if (render_tile_rows > 9'd1) begin
							fetch_tile_x    <= 0;
							fetch_tile_addr <= vfb_tile_row_addr(8'd1);
							fetch_state     <= SCAN_WAIT;
						end else begin
							fetch_state <= IDLE;
						end
					end else begin
						fetch_state <= IDLE;
					end
				end
			end

			// Write the prepared row-buffer word.
			bram_we_r <= 0;
			if (fetch_state == BURST_DATA && readout_data_valid) begin
				bram_we_r   <= 1;
				bram_buf_r  <= ~buf_state;
				bram_addr_r <= {run_start_x + burst_beat_cnt[8:4], burst_beat_cnt[3:0]};
				bram_data_r <= readout_data;
			end else if (fetch_state == ZERO_DATA) begin
				bram_we_r   <= 1;
				bram_buf_r  <= ~buf_state;
				bram_addr_r <= {fetch_tile_x, zero_word_cnt};
				bram_data_r <= 64'd0;
			end

			if (bram_we_r) begin
				if (bram_buf_r == 0) begin
					if (!bram_addr_r[11])
						buffer_0_low[bram_addr_r[10:0]] <= bram_data_r;
					else
						buffer_0_high[bram_addr_r[9:0]] <= bram_data_r;
				end else begin
					if (!bram_addr_r[11])
						buffer_1_low[bram_addr_r[10:0]] <= bram_data_r;
					else
						buffer_1_high[bram_addr_r[9:0]] <= bram_data_r;
				end
			end
		end
	end

	// Convert tile words back to pixels. Canonical data, sync, and blanking
	// follow the row-read, color conversion and alignment stages.
	localparam READ_ADVANCE = 11;
	localparam SYNC_TAP     = READ_ADVANCE - 2;

	logic [SYNC_TAP:0] hs_pipe, vs_pipe, hb_pipe, vb_pipe;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			hs_pipe <= '1;
			vs_pipe <= '1;
			hb_pipe <= '1;
			vb_pipe <= '1;
		end else if (ce_pix) begin
			hs_pipe <= {hs_pipe[SYNC_TAP-1:0], hsync_r};
			vs_pipe <= {vs_pipe[SYNC_TAP-1:0], vsync_r};
			hb_pipe <= {hb_pipe[SYNC_TAP-1:0], hblank_r};
			vb_pipe <= {vb_pipe[SYNC_TAP-1:0], vblank_r};
		end
	end

	wire vga_hs_pre     = hs_pipe[SYNC_TAP];
	wire vga_vs_pre     = vs_pipe[SYNC_TAP];
	wire vga_hblank_pre = hb_pipe[SYNC_TAP];
	wire vga_vblank_pre = vb_pipe[SYNC_TAP];

	// Pixel read addresses.
	wire  [7:0]  cur_tile_x     = h_cnt_r[10:3];
	wire  [5:0]  cur_offset     = {v_cnt_r[2:0], h_cnt_r[2:0]};
	wire  [7:0]  safe_tile_x    = (hblank_r || cur_tile_x >= ROW_TILES) ? 8'(ROW_TILES-1)
	                                                                    : cur_tile_x;
	wire  [13:0] read_addr      = {safe_tile_x, cur_offset}; // [13:2] word addr, [1:0] lane
	wire  [11:0] read_word_addr = read_addr[13:2];
	logic [1:0]  pixel_sel_d1;
	logic [1:0]  pixel_sel_d2;
	logic        buf_state_d1;
	logic        word_bank_d1;
	logic [63:0] raw_word_0_low, raw_word_0_high;
	logic [63:0] raw_word_1_low, raw_word_1_high;

	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			pixel_sel_d1    <= read_addr[1:0];
			buf_state_d1    <= buf_state;
			word_bank_d1    <= read_word_addr[11];
			raw_word_0_low  <= buffer_0_low[read_word_addr[10:0]];
			raw_word_0_high <= buffer_0_high[read_word_addr[9:0]];
			raw_word_1_low  <= buffer_1_low[read_word_addr[10:0]];
			raw_word_1_high <= buffer_1_high[read_word_addr[9:0]];
		end
	end

	logic [63:0] raw_word;
	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			pixel_sel_d2 <= pixel_sel_d1;
			case ({buf_state_d1, word_bank_d1})
				2'b00: raw_word <= raw_word_0_low;
				2'b01: raw_word <= raw_word_0_high;
				2'b10: raw_word <= raw_word_1_low;
				2'b11: raw_word <= raw_word_1_high;
			endcase
		end
	end

	logic [15:0] raw_pixel;
	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			raw_pixel <= raw_word[{pixel_sel_d2, 4'b0000} +: 16];
		end
	end


	// Match the seven pixel enables between raw_pixel and the sync tap.
	// Composed buffers already include intra-frame attenuation.
	wire [3:0] phase_delta = draw_idx - raw_pixel[12:9];
	logic [3:0] age_q;
	logic [1:0] mode_q;
	logic bypass_q, bypass_d;
	logic [15:0] pixel_q, pixel_d;
	logic [7:0] factor_q;
	logic [14:0] canonical_pipe [3:7];
	wire [16:0] product = pixel_d[8:0] * factor_q;
	wire [8:0] final_z = bypass_d ? pixel_d[8:0] : product[16:8];
	wire [14:0] background = flash_level == 0 ? 15'd0 : {3'd0, 3'b111, 1'b0, flash_level};
	always_ff @(posedge clk_sys) if (ce_pix) begin
		pixel_q  <= raw_pixel;
		age_q    <= phosphor_age_map[{phase_delta, 2'b00} +: 4];
		mode_q   <= intra_frame_mode;
		bypass_q <= display_is_composed || intra_frame_mode == 0;
		pixel_d  <= pixel_q;
		factor_q <= vfb_decay_factor(mode_q, age_q);
		bypass_d <= bypass_q;
		canonical_pipe[3] <= (final_z == 0 || pixel_d[15:13] == 0) ? background :
		                     {3'd0, pixel_d[15:13], final_z};
		for (int i = 4; i <= 7; i++) canonical_pipe[i] <= canonical_pipe[i-1];
	end

	wire [23:0] live_rgb;
	vfb_atari_dac live_dac (
		.clk_sys(clk_sys), .ce_pix(ce_pix), .pixel(canonical_pipe[3]), .rgb(live_rgb)
	);

	// Registered output stage.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			CANONICAL_PIXEL <= 16'd0;
			VISIBLE_RGB     <= 24'd0;
			VGA_HS          <=  1'b1;
			VGA_VS          <=  1'b1;
			VGA_HBLANK      <=  1'b1;
			VGA_VBLANK      <=  1'b1;
		end else if (ce_pix) begin
			VGA_HS     <= vga_hs_pre;
			VGA_VS     <= vga_vs_pre;
			VGA_HBLANK <= vga_hblank_pre;
			VGA_VBLANK <= vga_vblank_pre;

			CANONICAL_PIXEL <= (vga_hblank_pre || vga_vblank_pre) ? 16'd0
			                                                      : {1'b0, canonical_pipe[7]};
			VISIBLE_RGB     <= (vga_hblank_pre || vga_vblank_pre) ? 24'd0 : live_rgb;
		end
	end

endmodule
`default_nettype wire

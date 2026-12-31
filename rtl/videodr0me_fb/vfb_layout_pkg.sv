// ============================================================================
// Shared framebuffer layout, pipeline delays and addressing helpers.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Defines DDRAM buffer and 8x8 tilemap constants, buffer-swap and halo grid
// selectors, bloom/halo delay counts, tile and halo coordinate helpers, and
// the shared Q8 gain scaler (vfb_apply_curve_gain_10).
// ============================================================================

`default_nettype none

package vfb_layout_pkg;

	// DDRAM addresses count 64-bit words; each 8x8 tile occupies 16 words.
	// Tile IDs pack {tile_y, tile_x}; tilemaps use a 192-entry row stride.

	localparam integer     VFB_BUFFER_COUNT = 5;
	localparam logic [1:0] EOF_VBL = 2'd0, VBL_ONLY = 2'd1, EOF_ONLY = 2'd2;
	localparam logic [1:0] GRID_V16 = 2'd0, GRID_V8 = 2'd1, GRID_V4 = 2'd2;
	localparam int         VFB_TILEMAP_ADDR_W = 15;

	localparam logic [28:0] VFB_FRAMEBUFFER_BASE = 29'h06000000;
	localparam logic [28:0] VFB_BUFFER_STRIDE    = 29'h00110000;
	localparam logic [28:0] VFB_FRAMEBUFFER_LAST =
		VFB_FRAMEBUFFER_BASE + 29'(VFB_BUFFER_COUNT) * VFB_BUFFER_STRIDE - 29'd1;

	// Line storage allows 1472 pixels. The widest active mode uses 1440 pixels,
	// or 180 cells at grid 8.
	localparam int VFB_MAX_ACTIVE_WIDTH = 1472;
	localparam int VFB_MAX_COARSE_WIDTH = VFB_MAX_ACTIVE_WIDTH / 8;

	// Four reconstruction taps use rows and columns 2..5 at the top left.
	// The fifth row bank accepts writes while the other four supply the taps.
	localparam int VFB_RECON_FIRST_ROW = 2, VFB_RECON_FIRST_COL = 2;
	localparam int VFB_HALO_RIGHT_PAD = 5, VFB_HALO_BOTTOM_PAD = 5;
	localparam int VFB_HALO_ROW_BANKS = 5;

	// Three bloom source stages precede the blur passes, then one stage
	// scales the result and two align it with the primary image.
	// The composite read, two delay registers and two output stages add five enables.
	localparam int VFB_BLUR_CE_DELAY      = 8;
	localparam int VFB_COMP_SERVICE_STAGE = 3 + 3 * VFB_BLUR_CE_DELAY + 1 + 2;
	localparam int VFB_FILTER_CE_DELAY    = VFB_COMP_SERVICE_STAGE + 1 + 2 + 2;
	localparam int VFB_RECON_H_DELAY      = 77;
	localparam int VFB_PRIMARY_H_DELAY    = VFB_RECON_H_DELAY - VFB_FILTER_CE_DELAY;

	// Reconstructing halo cell row N requires filtered rows N+2 through N+5.
	// Delay the primary image by six cell heights so row N+5 is ready.
	// vfb_filter delays the primary by six scanlines to align it with bloom,
	// then delays the combined image by three more. For cells 16, 8 or 4 lines high,
	// vfb_sdram_delay adds the remaining 87, 39 or 15 scanlines (6 * cell height - 9).
	localparam int          VFB_HALO_LOCAL_LINES    = 3 * 2 + 3;
	localparam logic [11:0] VFB_HALO_DELAY_16_LINES = 12'(6 * 16 - VFB_HALO_LOCAL_LINES);
	localparam logic [11:0] VFB_HALO_DELAY_8_LINES  = 12'(6 * 8 - VFB_HALO_LOCAL_LINES);
	localparam logic [11:0] VFB_HALO_DELAY_4_LINES  = 12'(6 * 4 - VFB_HALO_LOCAL_LINES);

	function automatic logic [11:0] vfb_halo_delay_lines(input logic [1:0] grid);
		return grid == GRID_V4 ? VFB_HALO_DELAY_4_LINES :
		       grid == GRID_V8 ? VFB_HALO_DELAY_8_LINES : VFB_HALO_DELAY_16_LINES;
	endfunction

	// Align Y for reconstruction in scanlines.
	// sample_y = max(0, line_y + cell height - VFB_HALO_LOCAL_LINES).
	// The upper bits select the cell row and the low bits give the phase.
	function automatic logic [12:0] vfb_halo_sample_y(
		input logic [11:0] line_y,
		input logic  [1:0] grid
	);
		localparam logic [12:0] TOP4  = 13'(VFB_HALO_LOCAL_LINES - 4);
		localparam logic [12:0] TOP8  = 13'(VFB_HALO_LOCAL_LINES - 8);
		localparam logic [12:0] ADD16 = 13'(16 - VFB_HALO_LOCAL_LINES);
		logic [12:0]            y;
		y                 = {1'b0, line_y};
		vfb_halo_sample_y = (grid == GRID_V4) ?
		                    ((y >= TOP4) ? y - TOP4 : 13'd0) :
		                    (grid == GRID_V8) ? ((y >= TOP8) ? y - TOP8 : 13'd0) : y + ADD16;
	endfunction

	function automatic logic [7:0] vfb_halo_coarse_y(
		input logic [12:0] sample_y,
		input logic  [1:0] grid
	);
		vfb_halo_coarse_y = (grid == GRID_V4) ? sample_y[9:2] :
		                    (grid == GRID_V8) ? sample_y[10:3] : sample_y[11:4];
	endfunction

	function automatic logic [28:0] vfb_buffer_base(
		input logic [2:0] index
	);
		begin
			case (index)
				3'd1:    vfb_buffer_base = VFB_FRAMEBUFFER_BASE + VFB_BUFFER_STRIDE;
				3'd2:    vfb_buffer_base = VFB_FRAMEBUFFER_BASE + 29'd2 * VFB_BUFFER_STRIDE;
				3'd3:    vfb_buffer_base = VFB_FRAMEBUFFER_BASE + 29'd3 * VFB_BUFFER_STRIDE;
				3'd4:    vfb_buffer_base = VFB_FRAMEBUFFER_BASE + 29'd4 * VFB_BUFFER_STRIDE;
				default: vfb_buffer_base = VFB_FRAMEBUFFER_BASE;
			endcase
		end
	endfunction

	function automatic logic [28:0] vfb_tile_word_addr(
		input logic [28:0] base,
		input logic [15:0] tile_id
	);
		vfb_tile_word_addr = base + ({13'd0, tile_id} << 4);
	endfunction

	function automatic logic [8:0] vfb_tile_columns(
		input logic [11:0] width
	);
		vfb_tile_columns = 9'((width + 12'd7) >> 3);
	endfunction

	function automatic logic [8:0] vfb_tile_rows(
		input logic [11:0] height
	);
		vfb_tile_rows = 9'((height + 12'd7) >> 3);
	endfunction

	function automatic logic [VFB_TILEMAP_ADDR_W-1:0] vfb_tile_row_addr(
		input logic [7:0] tile_y
	);
		logic [15:0] row_base;
		begin
			row_base          = ({8'd0, tile_y} << 7) + ({8'd0, tile_y} << 6);
			vfb_tile_row_addr = row_base[VFB_TILEMAP_ADDR_W-1:0];
		end
	endfunction

	function automatic logic [VFB_TILEMAP_ADDR_W-1:0] vfb_linear_tile_addr(
		input logic [15:0] tile_id
	);
		vfb_linear_tile_addr = vfb_tile_row_addr(tile_id[15:8]) + {7'd0, tile_id[7:0]};
	endfunction

	function automatic logic [15:0] vfb_tilemap_entries(
		input logic [8:0] rows
	);
		vfb_tilemap_entries = ({7'd0, rows} << 7) + ({7'd0, rows} << 6);
	endfunction

	// Apply the Q8 gain (256 = unity) and limit excitation to 255.
	// Gains 64 and 128 truncate. Other fractional gains round half up.
	function automatic [9:0] vfb_apply_curve_gain_10(
		input logic [9:0] curved,
		input logic [9:0] gain
	);
		logic [13:0] scaled;
		logic [10:0] scaled11;
		begin
			scaled   = 14'd0;
			scaled11 = 11'd0;
			case (gain)
				10'd64:  begin
					vfb_apply_curve_gain_10 = {2'b00, curved[9:2]};
				end
				10'd96:  begin
					scaled                  = ({4'd0, curved} << 1) + {4'd0, curved} + 14'd4;
					vfb_apply_curve_gain_10 = {1'b0, scaled[11:3]};
				end
				10'd128: begin
					vfb_apply_curve_gain_10 = {1'b0, curved[9:1]};
				end
				10'd192: begin
					scaled                  = ({4'd0, curved} << 1) + {4'd0, curved} + 14'd2;
					vfb_apply_curve_gain_10 = scaled[11:2];
				end
				10'd256: begin
					vfb_apply_curve_gain_10 = curved;
				end
				10'd320: begin
					scaled                  = ({4'd0, curved} << 2) + {4'd0, curved} + 14'd2;
					scaled11                = scaled[12:2];
					vfb_apply_curve_gain_10 = scaled11[10] ? 10'd1023 : scaled11[9:0];
				end
				10'd384: begin
					scaled                  = ({4'd0, curved} << 1) + {4'd0, curved} + 14'd1;
					scaled11                = scaled[11:1];
					vfb_apply_curve_gain_10 = scaled11[10] ? 10'd1023 : scaled11[9:0];
				end
				default: begin
					vfb_apply_curve_gain_10 = curved[9] ? 10'd1023 : {curved[8:0], 1'b0};
				end
			endcase
			if (vfb_apply_curve_gain_10 > 10'd255) vfb_apply_curve_gain_10 = 10'd255;
		end
	endfunction

	function automatic [2:0] vfb_halo_row_bank(input logic [7:0] y);
		logic [4:0] folded;
		begin
			// 16 is congruent to 1 modulo five; the nibble sum is at most 30.
			folded = {1'b0, y[7:4]} + {1'b0, y[3:0]};
			case (folded)
				5'd0, 5'd5, 5'd10, 5'd15, 5'd20, 5'd25, 5'd30: vfb_halo_row_bank = 3'd0;
				5'd1, 5'd6, 5'd11, 5'd16, 5'd21, 5'd26:        vfb_halo_row_bank = 3'd1;
				5'd2, 5'd7, 5'd12, 5'd17, 5'd22, 5'd27:        vfb_halo_row_bank = 3'd2;
				5'd3, 5'd8, 5'd13, 5'd18, 5'd23, 5'd28:        vfb_halo_row_bank = 3'd3;
				default:                                       vfb_halo_row_bank = 3'd4;
			endcase
		end
	endfunction


	// The age map selects a decay step. Modes 1 to 3 retain about 94%, 96% and 98% per step.
	function automatic logic [7:0] vfb_decay_factor(input logic [1:0] mode, input logic [3:0] age);
		case ({mode, age})
			{2'd1, 4'd0}:  vfb_decay_factor = 8'd255;
			{2'd1, 4'd1}:  vfb_decay_factor = 8'd240;
			{2'd1, 4'd2}:  vfb_decay_factor = 8'd225;
			{2'd1, 4'd3}:  vfb_decay_factor = 8'd212;
			{2'd1, 4'd4}:  vfb_decay_factor = 8'd199;
			{2'd1, 4'd5}:  vfb_decay_factor = 8'd187;
			{2'd1, 4'd6}:  vfb_decay_factor = 8'd176;
			{2'd1, 4'd7}:  vfb_decay_factor = 8'd165;
			{2'd1, 4'd8}:  vfb_decay_factor = 8'd155;
			{2'd1, 4'd9}:  vfb_decay_factor = 8'd146;
			{2'd1, 4'd10}: vfb_decay_factor = 8'd137;
			{2'd1, 4'd11}: vfb_decay_factor = 8'd129;
			{2'd1, 4'd12}: vfb_decay_factor = 8'd121;
			{2'd1, 4'd13}: vfb_decay_factor = 8'd114;
			{2'd1, 4'd14}: vfb_decay_factor = 8'd107;
			{2'd1, 4'd15}: vfb_decay_factor = 8'd101;
			{2'd2, 4'd0}:  vfb_decay_factor = 8'd255;
			{2'd2, 4'd1}:  vfb_decay_factor = 8'd245;
			{2'd2, 4'd2}:  vfb_decay_factor = 8'd235;
			{2'd2, 4'd3}:  vfb_decay_factor = 8'd226;
			{2'd2, 4'd4}:  vfb_decay_factor = 8'd217;
			{2'd2, 4'd5}:  vfb_decay_factor = 8'd208;
			{2'd2, 4'd6}:  vfb_decay_factor = 8'd200;
			{2'd2, 4'd7}:  vfb_decay_factor = 8'd192;
			{2'd2, 4'd8}:  vfb_decay_factor = 8'd184;
			{2'd2, 4'd9}:  vfb_decay_factor = 8'd177;
			{2'd2, 4'd10}: vfb_decay_factor = 8'd170;
			{2'd2, 4'd11}: vfb_decay_factor = 8'd163;
			{2'd2, 4'd12}: vfb_decay_factor = 8'd156;
			{2'd2, 4'd13}: vfb_decay_factor = 8'd150;
			{2'd2, 4'd14}: vfb_decay_factor = 8'd144;
			{2'd2, 4'd15}: vfb_decay_factor = 8'd138;
			{2'd3, 4'd0}:  vfb_decay_factor = 8'd255;
			{2'd3, 4'd1}:  vfb_decay_factor = 8'd250;
			{2'd3, 4'd2}:  vfb_decay_factor = 8'd245;
			{2'd3, 4'd3}:  vfb_decay_factor = 8'd240;
			{2'd3, 4'd4}:  vfb_decay_factor = 8'd235;
			{2'd3, 4'd5}:  vfb_decay_factor = 8'd230;
			{2'd3, 4'd6}:  vfb_decay_factor = 8'd225;
			{2'd3, 4'd7}:  vfb_decay_factor = 8'd221;
			{2'd3, 4'd8}:  vfb_decay_factor = 8'd216;
			{2'd3, 4'd9}:  vfb_decay_factor = 8'd212;
			{2'd3, 4'd10}: vfb_decay_factor = 8'd208;
			{2'd3, 4'd11}: vfb_decay_factor = 8'd204;
			{2'd3, 4'd12}: vfb_decay_factor = 8'd200;
			{2'd3, 4'd13}: vfb_decay_factor = 8'd196;
			{2'd3, 4'd14}: vfb_decay_factor = 8'd192;
			{2'd3, 4'd15}: vfb_decay_factor = 8'd188;
			// Off bypasses the multiplier result. A factor of 255 would still attenuate by 1/256.
			default: vfb_decay_factor = 8'd255;
		endcase
	endfunction
endpackage
`default_nettype wire

// ============================================================================
// Atari vector output window and MiSTer aspect ratio.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module atari_viewport (
	input  wire         clk_render,
	input  wire         restart,
	input  wire         ce_pixel,
	input  wire         direct_video,
	input  wire         is_interlaced,
	input  wire  [11:0] disp_width,
	input  wire  [11:0] disp_height,
	input  wire  [11:0] fb_width,
	input  wire  [11:0] fb_height,
	input  wire   [1:0] aspect_ratio,
	input  wire         hblank,
	input  wire         vblank,

	output wire         video_de,
	output logic [12:0] video_arx,
	output logic [12:0] video_ary
);
	import vfb_video_modes_pkg::*;

	localparam logic [1:0] ASPECT_AUTO   = 2'd0;
	localparam logic [1:0] PIXEL_PERFECT = 2'd3;

	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0] direct_video_sync = 2'b11;

	always_ff @(posedge clk_render)
		direct_video_sync <= {direct_video_sync[0], direct_video};

	// Auto uses the active raster for both automatic and forced video modes.
	wire sd_display = disp_height != 12'd0 && disp_height < 12'd720;
	wire native_720 = fb_height == 12'd720 && disp_height >= 12'd720 && disp_height <= 12'd800;
	wire double_720 = fb_height == 12'd720 && disp_height >= 12'd1440;

	// Allow a centered 1080p crop near 4:3 down to 1360x1024.
	// At 1440 columns the full 4:3 width fits even on taller displays.
	wire [13:0] width_x3    = {1'b0, disp_width, 1'b0} + {2'b0, disp_width};
	wire        native_1080 = fb_height == 12'd1080 &&
	                          disp_height >= 12'd1024 &&
	                          disp_height <= 12'd1200 &&
	                          (disp_width >= 12'd1440 || width_x3 + 14'd16 >= {disp_height, 2'b00});

	typedef enum logic [1:0] {
		SIZE_NATIVE, SIZE_FILL, SIZE_FIT, SIZE_DOUBLE
	} output_size_t;

	output_size_t size_next;
	output_size_t size_q = SIZE_NATIVE;

	always_comb begin
		size_next = SIZE_NATIVE;
		case (aspect_ratio)
			ASPECT_AUTO: begin
				if (sd_display)
					size_next = SIZE_FILL;
				else if (double_720)
					size_next = SIZE_DOUBLE;
				else if (disp_height != 12'd0 && !native_720 && !native_1080)
					size_next = SIZE_FIT;
			end
			2'd1:        size_next = sd_display ? SIZE_FILL : SIZE_FIT;
			2'd2:        size_next = SIZE_FILL;
			default:     size_next = SIZE_NATIVE;
		endcase
	end

	wire [11:0] width  = (disp_width < fb_width) ? disp_width : fb_width;
	wire [11:0] height = (disp_height < fb_height) ? disp_height : fb_height;
	wire        crop   = !direct_video_sync[1] &&
	                     disp_width != 12'd0 &&
	                     (disp_width < fb_width || disp_height < fb_height) &&
	                     (aspect_ratio == PIXEL_PERFECT ||
	                      (aspect_ratio == ASPECT_AUTO && native_1080));

	// Both 480i fields use the same row interval. Retain complete line pairs
	// when an odd number of lines would fit on the display.
	wire [11:0] raster_rows = is_interlaced ? 12'(SD_FIELD_LINES) : fb_height;
	wire [11:0] window_rows = is_interlaced ? (height >> 1) : height;

	logic        crop_q            = 1'b0;
	logic        crop_interlaced_q = 1'b0;
	logic [10:0] x_start, x_end, y_start, y_end;

	// Change DE and the exact scaler dimensions in the same vertical blank.
	// Unequal margins leave more space on the right or bottom.
	always_ff @(posedge clk_render) begin
		if (restart || vblank || (!crop && !crop_q)) begin
			size_q <= size_next;
			crop_q <= crop;
		end
		if (restart || vblank) begin
			crop_interlaced_q <= is_interlaced;
			x_start           <= 11'((fb_width - width) >> 1);
			x_end             <= 11'((fb_width + width) >> 1);
			y_start           <= 11'((raster_rows - window_rows) >> 1);
			y_end             <= 11'((raster_rows + window_rows) >> 1);
		end
	end

	// Count the complete output raster. The raw and filtered paths have different delays.
	logic [10:0] x = 11'd0,
	             y = 11'd0;
	always_ff @(posedge clk_render) begin
		if (restart || (ce_pixel && vblank)) begin
			x <= 11'd0;
			y <= 11'd0;
		end else if (ce_pixel) begin
			if (hblank) begin
				if (x != 11'd0) y <= y + 1'd1;
				x <= 11'd0;
			end else begin
				x <= x + 1'd1;
			end
		end
	end

	wire inside_crop = x >= x_start && x < x_end && y >= y_start && y < y_end;

	// The interlacer holds RGB between pixel enables. Hold the crop decision for the same pixel.
	logic inside_crop_q = 1'b0;
	always_ff @(posedge clk_render) begin
		if (restart || vblank) inside_crop_q <= 1'b0;
		else if (ce_pixel)     inside_crop_q <= inside_crop;
	end

	wire   crop_visible = (crop_interlaced_q && !ce_pixel) ? inside_crop_q : inside_crop;
	assign video_de     = !hblank && !vblank && (!crop_q || crop_visible);

	wire [11:0] visible_width = crop_q ? 12'(x_end - x_start) : fb_width;

	// The scaler needs the full frame height. Use the field mode captured
	// with the bounds so a 480p to 480i switch preserves the active window.
	wire [10:0] crop_rows   = y_end - y_start;
	wire [11:0] crop_height = crop_interlaced_q ? {crop_rows, 1'b0} : {1'b0, crop_rows};

	always_comb begin
		case (size_q)
			SIZE_FILL:   {video_arx, video_ary} = {13'd0, 13'd0};
			SIZE_FIT:    {video_arx, video_ary} = {13'd4, 13'd3};
			SIZE_DOUBLE: begin
				video_arx = AR_EXACT_SIZE | 13'd1920;
				video_ary = AR_EXACT_SIZE | 13'd1440;
			end
			default:     begin
				video_arx = AR_EXACT_SIZE | 13'(visible_width);
				video_ary = AR_EXACT_SIZE | {1'b0, crop_q ? crop_height : fb_height};
			end
		endcase
	end
endmodule

`default_nettype wire

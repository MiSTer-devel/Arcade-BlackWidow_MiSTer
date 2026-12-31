// ============================================================================
// Video timing descriptors, SD/HD mode decode, and CRT position offset helpers.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

package vfb_video_modes_pkg;
	// Render clocks per 240p line and per 480p half-line at 125 MHz (about 59.94 Hz).
	// 480p 120 Hz emits LINE_SAMPLES over one CLKS_PER_480P_HALF_LINE (about 119.89 Hz).
	localparam logic [12:0] CLKS_PER_240P_LINE      = 13'd7899;
	localparam logic [12:0] CLKS_PER_480P_HALF_LINE = 13'd1971;
	// Bit 12 selects explicit pixel dimensions in VIDEO_ARX and VIDEO_ARY.
	localparam logic [12:0] AR_EXACT_SIZE           = 13'h1000;

	localparam int SD_LINES        = 529;
	localparam int SD_240P_LINES   = 264;
	localparam int SD_ACTIVE_LINES = 480;
	localparam int SD_FIELD_LINES  = SD_ACTIVE_LINES / 2;
	// The 480i output uses 529 half-lines per field. The odd field starts half a line later.
	localparam logic  [9:0] H_ACTIVE                  = 10'd720;
	localparam logic  [9:0] LINE_SAMPLES              = 10'd884;
	localparam logic  [9:0] HALF_LINE                 = LINE_SAMPLES / 10'd2;
	localparam logic  [9:0] HS_START_DEFAULT          = 10'd755;
	localparam logic  [9:0] HS_END_DEFAULT            = 10'd821;
	localparam logic [18:0] VS_END_DEFAULT            = HS_START_DEFAULT + 19'd3 * LINE_SAMPLES;
	localparam logic [18:0] FIELD_SAMPLES             = 19'(SD_LINES) * HALF_LINE;
	localparam logic [18:0] ACTIVE_START_EVEN_DEFAULT = 19'd18 * LINE_SAMPLES;
	localparam logic [18:0] ACTIVE_START_ODD_DEFAULT  = ACTIVE_START_EVEN_DEFAULT + HALF_LINE;
	localparam logic [18:0] ACTIVE_END_EVEN_DEFAULT   = ACTIVE_START_EVEN_DEFAULT +
	                                                    19'(SD_FIELD_LINES) * LINE_SAMPLES;
	localparam logic [18:0] ACTIVE_END_ODD_DEFAULT    = ACTIVE_END_EVEN_DEFAULT + HALF_LINE;
	localparam logic [18:0] FIELD_PHASE_INIT_DEFAULT  = ACTIVE_START_EVEN_DEFAULT - HALF_LINE;

	function automatic logic [11:0] auto_raster_height(input logic [11:0] height);
		if (height >= 12'd1080 && height < 12'd1440) return 12'd1080;
		if (height >= 12'd720) return 12'd720;
		return 12'd480;
	endfunction

	function automatic logic [18:0] shift_phase(
		input logic        [18:0] base,
		input logic signed [19:0] shift
	);
		logic signed [19:0] sum;
		begin
			sum         = $signed({1'b0, base}) + shift;
			shift_phase = sum[18:0];
		end
	endfunction

	// The full positioning range allows compensation for CRT centering
	// and overscan. Extreme offsets can move active lines outside the
	// Direct Video display window.
	// The interlacer converts the 480-line vertical offset from source lines to field samples.
	function automatic logic signed [4:0] decode_crt_vertical_position(
		input logic [2:0] selection
	);
		begin
			case (selection)
				3'd1:    decode_crt_vertical_position =  5'sd4;
				3'd2:    decode_crt_vertical_position =  5'sd8;
				3'd3:    decode_crt_vertical_position = 5'sd12;
				3'd4:    decode_crt_vertical_position = -5'sd4;
				3'd5:    decode_crt_vertical_position = -5'sd8;
				3'd6:    decode_crt_vertical_position = -5'sd10;
				default: decode_crt_vertical_position = 5'sd0;
			endcase
		end
	endfunction

	// One 480p source line shifts interlaced field timing by half an output line.
	function automatic logic signed [19:0] decode_crt_vertical_shift(
		input logic signed [4:0] offset
	);
		begin
			case (offset)
				5'sd4:   decode_crt_vertical_shift = 20'(  4 * int'(HALF_LINE));
				5'sd8:   decode_crt_vertical_shift = 20'(  8 * int'(HALF_LINE));
				5'sd12:  decode_crt_vertical_shift = 20'( 12 * int'(HALF_LINE));
				-5'sd4:  decode_crt_vertical_shift = 20'( -4 * int'(HALF_LINE));
				-5'sd8:  decode_crt_vertical_shift = 20'( -8 * int'(HALF_LINE));
				-5'sd10: decode_crt_vertical_shift = 20'(-10 * int'(HALF_LINE));
				default: decode_crt_vertical_shift = 20'sd0;
			endcase
		end
	endfunction

	function automatic logic signed [4:0] decode_crt_vertical_position_240p(
		input logic [2:0] selection
	);
		begin
			case (selection)
				3'd1:    decode_crt_vertical_position_240p = 5'sd2;
				3'd2:    decode_crt_vertical_position_240p = 5'sd4;
				3'd3:    decode_crt_vertical_position_240p = 5'sd6;
				3'd4:    decode_crt_vertical_position_240p = -5'sd2;
				3'd5:    decode_crt_vertical_position_240p = -5'sd4;
				3'd6:    decode_crt_vertical_position_240p = -5'sd6;
				default: decode_crt_vertical_position_240p = 5'sd0;
			endcase
		end
	endfunction

	typedef struct packed {
		logic [11:0] fb_width;
		logic [11:0] fb_height;
		// h_total and v_total are inclusive terminal counts (period - 1);
		// hs_end and vs_end are exclusive upper bounds.
		logic        [11:0] h_total;
		logic        [11:0] v_total;
		logic        [11:0] hs_start;
		logic        [11:0] hs_end;
		logic        [11:0] vs_start;
		logic        [11:0] vs_end;
		logic        [12:0] pixel_step;
		logic        [12:0] pixel_wrap;
		logic               is_1080p;
		logic               is_480p;
		logic               is_240p;
		logic               is_120hz;
		logic               is_interlaced;
		logic signed [4:0]  crt_vertical_offset;
		logic signed [4:0]  crt_horizontal_offset;
	} video_mode_t;

	function automatic video_mode_t decode_video_mode(
		input logic [11:0] height,
		input logic        mode_120hz,
		input logic        interlaced,
		input logic  [2:0] crt_position,
		input logic  [2:0] horizontal_position
	);
		video_mode_t        mode;
		logic signed [4:0]  vertical_offset, horizontal_offset;
		logic signed [12:0] shifted_vs_start;
		logic signed [12:0] shifted_vs_end;
		logic               enable_120;
		begin
			mode             =   '0;
			shifted_vs_start =   '0;
			shifted_vs_end   =   '0;
			enable_120       = 1'b0;
			vertical_offset = (height < 12'(SD_ACTIVE_LINES)) ?
			                  decode_crt_vertical_position_240p(crt_position) :
			                  decode_crt_vertical_position(crt_position);
			case (horizontal_position)
				3'd1:    horizontal_offset =  5'sd4;
				3'd2:    horizontal_offset =  5'sd8;
				3'd3:    horizontal_offset = 5'sd12;
				3'd4:    horizontal_offset = -5'sd4;
				3'd5:    horizontal_offset = -5'sd8;
				3'd6:    horizontal_offset = -5'sd12;
				default: horizontal_offset = 5'sd0;
			endcase
			// Auto doubles the 960 x 720 raster at display heights of 1440 and above.
			if ((height >= 12'd1080) && (height < 12'd1440)) begin
				mode.fb_width      = 12'd1440;
				mode.fb_height     = 12'd1080;
				mode.h_total       = 12'd1851;
				mode.v_total       = 12'd1124;
				mode.hs_start      = 12'd1600;
				mode.hs_end        = 12'd1688;
				mode.vs_start      = 12'd1088;
				mode.vs_end        = 12'd1093;
				mode.is_1080p      =     1'b1;
			end else if (height < 12'(SD_ACTIVE_LINES)) begin
				mode.fb_width            = 12'(H_ACTIVE);
				mode.fb_height           = 12'(SD_FIELD_LINES);
				mode.h_total             = 12'(LINE_SAMPLES - 1);
				mode.v_total             = 12'(SD_240P_LINES - 1);
				mode.hs_start            = 12'(HS_START_DEFAULT);
				mode.hs_end              = 12'(HS_END_DEFAULT);
				mode.pixel_step          = 13'(LINE_SAMPLES);
				mode.pixel_wrap          = CLKS_PER_240P_LINE - 13'(LINE_SAMPLES);
				shifted_vs_start         = 13'sd246 - vertical_offset;
				shifted_vs_end           = 13'sd249 - vertical_offset;
				mode.vs_start            = shifted_vs_start[11:0];
				mode.vs_end              = shifted_vs_end[11:0];
				mode.is_240p             = 1'b1;
				mode.crt_vertical_offset = vertical_offset;
			end else if (height < 12'd720) begin
				mode.fb_width            = 12'(H_ACTIVE);
				mode.fb_height           = 12'(SD_ACTIVE_LINES);
				mode.h_total             = 12'(LINE_SAMPLES - 1);
				mode.v_total             = 12'(SD_LINES - 1);
				mode.hs_start            = 12'(HS_START_DEFAULT);
				mode.hs_end              = 12'(HS_END_DEFAULT);
				enable_120               = mode_120hz && !interlaced;
				mode.pixel_step          = enable_120 ? 13'(LINE_SAMPLES) : 13'(HALF_LINE);
				mode.pixel_wrap          = CLKS_PER_480P_HALF_LINE - mode.pixel_step;
				shifted_vs_start         = 13'sd493 - vertical_offset;
				shifted_vs_end           = 13'sd499 - vertical_offset;
				mode.vs_start            = shifted_vs_start[11:0];
				mode.vs_end              = shifted_vs_end[11:0];
				mode.is_480p             = 1'b1;
				mode.is_120hz            = enable_120;
				mode.is_interlaced       = interlaced;
				mode.crt_vertical_offset = vertical_offset;
			end else begin
				mode.fb_width      = 12'd960;
				mode.fb_height     = 12'd720;
				mode.h_total       = 12'd1388;
				mode.v_total       =  12'd749;
				mode.hs_start      = 12'd1108;
				mode.hs_end        = 12'd1196;
				mode.vs_start      =  12'd728;
				mode.vs_end        =  12'd733;
				mode.is_120hz      = mode_120hz;
			end
			if (height < 12'd720) begin
				mode.hs_start              = 12'($signed({1'b0, mode.hs_start}) -
				                                 horizontal_offset);
				mode.hs_end                = 12'($signed({1'b0, mode.hs_end}) - horizontal_offset);
				mode.crt_horizontal_offset = horizontal_offset;
			end
			decode_video_mode = mode;
		end
	endfunction

	localparam video_mode_t DEFAULT_VIDEO_MODE = decode_video_mode(12'(SD_ACTIVE_LINES),
	                                                               1'b0, 1'b0, 3'd0, 3'd0);
endpackage
`default_nettype wire

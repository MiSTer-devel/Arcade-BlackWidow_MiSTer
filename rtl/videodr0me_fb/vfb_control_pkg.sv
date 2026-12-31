// ============================================================================
// Vector framebuffer profile types, effect constants and gain decoders.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

package vfb_control_pkg;
	// Field order defines the saved bit layout of each Custom profile.
	typedef struct packed {
		logic       halo_grid;
		logic [2:0] halo_knee;
		logic [1:0] halo_spread;
		logic [2:0] halo_curve;
		logic [2:0] halo_filter;
		logic [2:0] bloom_curve;
		logic [2:0] bloom_width;
		logic [1:0] inter_decay;
		logic [1:0] intra_decay;
		logic [2:0] dot_mode;
		logic [1:0] slot_mask;
		logic       color_space;
		logic [2:0] color_channels;
		logic [1:0] tone;
	} vfb_profile_settings_t;

	localparam logic [2:0] DOT_1X     = 3'd0;
	localparam logic [2:0] DOT_15X    = 3'd1;
	localparam logic [2:0] DOT_2X     = 3'd2;
	localparam logic [2:0] DOT_25X    = 3'd3;
	localparam logic [2:0] DOT_3X     = 3'd4;
	localparam logic [2:0] DOT_4X     = 3'd5;
	localparam logic [2:0] DOT_5X     = 3'd6;

	localparam logic [1:0] TONE_LINEAR1 = 2'd0;
	localparam logic [1:0] TONE_LINEAR2 = 2'd1;
	localparam logic [1:0] TONE_BRIGHT  = 2'd2;
	localparam logic [1:0] TONE_OFF     = 2'd3;

	localparam logic [2:0] BLOOM_OFF    = 3'd0;
	localparam logic [2:0] BLOOM_THIN   = 3'd1;
	localparam logic [2:0] BLOOM_TIGHT  = 3'd2;
	localparam logic [2:0] BLOOM_SOFT   = 3'd3;
	localparam logic [2:0] BLOOM_NORMAL = 3'd4;
	localparam logic [2:0] BLOOM_BROAD  = 3'd5;
	localparam logic [2:0] BLOOM_WIDE_M = 3'd6;
	localparam logic [2:0] BLOOM_WIDE   = 3'd7;

	localparam logic [2:0] CURVE_MINIMAL  = 3'd0;
	localparam logic [2:0] CURVE_MIN_PLUS = 3'd1;
	localparam logic [2:0] CURVE_MILD     = 3'd2;
	localparam logic [2:0] CURVE_MILD_P   = 3'd3;
	localparam logic [2:0] CURVE_MODERATE = 3'd4;
	localparam logic [2:0] CURVE_MOD_PLUS = 3'd5;
	localparam logic [2:0] CURVE_STRONG_M = 3'd6;
	localparam logic [2:0] CURVE_STRONG   = 3'd7;

	localparam logic [2:0] HALO_OFF  = 3'd0;
	localparam logic [2:0] HALO_025X = 3'd1;
	localparam logic [2:0] HALO_033X = 3'd2;
	localparam logic [2:0] HALO_050X = 3'd3;
	localparam logic [2:0] HALO_075X = 3'd4;
	localparam logic [2:0] HALO_100X = 3'd5;
	localparam logic [2:0] HALO_125X = 3'd6;
	localparam logic [2:0] HALO_150X = 3'd7;

	localparam logic [1:0] SPREAD_ORIGINAL = 2'd0;
	localparam logic [1:0] SPREAD_WIDE1    = 2'd1;
	localparam logic [1:0] SPREAD_WIDE2    = 2'd2;
	localparam logic [1:0] SPREAD_WIDE3    = 2'd3;

	localparam logic [2:0] KNEE_OFF = 3'd0;
	localparam logic [2:0] KNEE_2   = 3'd1;
	localparam logic [2:0] KNEE_4   = 3'd2;
	localparam logic [2:0] KNEE_6   = 3'd3;
	localparam logic [2:0] KNEE_8   = 3'd4;
	localparam logic [2:0] KNEE_16  = 3'd5;
	localparam logic [2:0] KNEE_24  = 3'd6;
	localparam logic [2:0] KNEE_32  = 3'd7;

	localparam logic HALO_GRID_16 = 1'b0;
	localparam logic HALO_GRID_8  = 1'b1;

	localparam logic [1:0] INTER_OFF    = 2'd0;
	localparam logic [1:0] INTER_SHORT  = 2'd1;
	localparam logic [1:0] INTER_MEDIUM = 2'd2;
	localparam logic [1:0] INTER_LONG   = 2'd3;

	localparam logic [1:0] INTRA_OFF    = 2'd0;
	localparam logic [1:0] INTRA_LUT_A  = 2'd1;
	localparam logic [1:0] INTRA_LUT_B  = 2'd2;
	localparam logic [1:0] INTRA_LUT_C  = 2'd3;

	localparam logic       COLORSPACE_OFF    = 1'b0;
	localparam logic       COLORSPACE_AMP709 = 1'b1;

	localparam logic [2:0] CHANNEL_RGB      = 3'd0;
	localparam logic [2:0] CHANNEL_RBG      = 3'd1;
	localparam logic [2:0] CHANNEL_GRB      = 3'd2;
	localparam logic [2:0] CHANNEL_GBR      = 3'd3;
	localparam logic [2:0] CHANNEL_BRG      = 3'd4;
	localparam logic [2:0] CHANNEL_BGR      = 3'd5;
	localparam logic [2:0] CHANNEL_BW       = 3'd6;
	localparam logic [2:0] CHANNEL_TOE      = 3'd7;

	localparam logic [1:0] SLOT_MASK_OFF    = 2'd0;
	localparam logic [1:0] SLOT_MASK_MILD   = 2'd1;
	localparam logic [1:0] SLOT_MASK_MEDIUM = 2'd2;
	localparam logic [1:0] SLOT_MASK_MAX    = 2'd3;

	localparam logic [1:0] BLOOM_EXP_250 = 2'd0, BLOOM_EXP_225 = 2'd1;
	localparam logic [1:0] BLOOM_EXP_200 = 2'd2, BLOOM_EXP_150 = 2'd3;

	// Bloom Curve and Halo Curve select Q8 gains (256 = unity).
	// vfb_apply_curve_gain_10 truncates gains 64 and 128 and rounds other fractional gains.
	function automatic logic [9:0] decode_curve_gain(input logic [2:0] sel);
		case (sel)
			CURVE_MINIMAL:  decode_curve_gain = 10'd64;
			CURVE_MIN_PLUS: decode_curve_gain = 10'd96;
			CURVE_MILD:     decode_curve_gain = 10'd128;
			CURVE_MILD_P:   decode_curve_gain = 10'd192;
			CURVE_MODERATE: decode_curve_gain = 10'd256;
			CURVE_MOD_PLUS: decode_curve_gain = 10'd320;
			CURVE_STRONG_M: decode_curve_gain = 10'd384;
			default:        decode_curve_gain = 10'd512;
		endcase
	endfunction

	// The Halo setting scales the reconstructed halo in steps of 1/32.
	function automatic logic [5:0] decode_halo_gain(input logic [2:0] sel);
		case (sel)
			HALO_OFF:  decode_halo_gain = 6'd0;
			HALO_025X: decode_halo_gain = 6'd8;
			HALO_033X: decode_halo_gain = 6'd11;
			HALO_050X: decode_halo_gain = 6'd16;
			HALO_075X: decode_halo_gain = 6'd24;
			HALO_100X: decode_halo_gain = 6'd32;
			HALO_125X: decode_halo_gain = 6'd40;
			default:   decode_halo_gain = 6'd48;
		endcase
	endfunction

	localparam logic [2:0] ORIENT_NORMAL       = 3'd0;
	localparam logic [2:0] ORIENT_CW           = 3'd1;
	localparam logic [2:0] ORIENT_180          = 3'd2;
	localparam logic [2:0] ORIENT_CCW          = 3'd3;
	localparam logic [2:0] ORIENT_MIRROR_H     = 3'd4;
	localparam logic [2:0] ORIENT_MIRROR_V     = 3'd5;
	localparam logic [2:0] ORIENT_MIRROR_H_CW  = 3'd6;
	localparam logic [2:0] ORIENT_MIRROR_H_CCW = 3'd7;

	function automatic logic orientation_swaps_axes(input logic [2:0] orientation);
		return (orientation == ORIENT_CW) || (orientation == ORIENT_CCW) ||
		       (orientation == ORIENT_MIRROR_H_CW) || (orientation == ORIENT_MIRROR_H_CCW);
	endfunction

	function automatic logic orientation_flips_x(input logic [2:0] orientation);
		return (orientation == ORIENT_CW) || (orientation == ORIENT_180) ||
		       (orientation == ORIENT_MIRROR_H) || (orientation == ORIENT_MIRROR_H_CW);
	endfunction

	function automatic logic orientation_flips_y(input logic [2:0] orientation);
		return (orientation == ORIENT_180) || (orientation == ORIENT_CCW) ||
		       (orientation == ORIENT_MIRROR_V) || (orientation == ORIENT_MIRROR_H_CW);
	endfunction
endpackage

`default_nettype wire

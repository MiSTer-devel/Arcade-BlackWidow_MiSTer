// ============================================================================
// Delayed-primary, bloom, and broad-halo video pipeline.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// External SDRAM delays the primary vertically. A local delay aligns its horizontal position.
// The delayed primary and local bloom combine with the broad halo in saturated 10-bit RGB.
// Limit to 8 bits after combining light. The Atari DAC has already applied white spill.
// ============================================================================

`default_nettype none

module vfb_halo_pipeline #(
	parameter integer MAX_WIDTH       = vfb_layout_pkg::VFB_MAX_ACTIVE_WIDTH,
	parameter integer SDR_FIFO_DEPTH  = 512, // Write FIFO depth in pairs of 16-bit words
	parameter integer PRIMARY_H_DELAY = vfb_layout_pkg::VFB_PRIMARY_H_DELAY
) (
	input  wire         clk_sys,
	input  wire         reset,
	input  wire         ce_pix,

	input  wire  [2:0]  osd_bloom_width,
	input wire [23:0] live_rgb,
	input  wire  [1:0]  bloom_exp,
	input  wire  [9:0]  bloom_curve_gain,
	input  wire  [9:0]  halo_curve_gain,
	input  wire  [5:0]  halo_filter,
	input  wire  [1:0]  halo_spread_mode,
	input  wire  [2:0]  halo_knee_mode,
	input  wire         halo_grid_8,
	input  wire  [11:0] active_height,
	input  wire         color_space_amp709,
	input  wire  [2:0]  presentation_color,
	input  wire  [1:0]  slot_mask_mode,
	input  wire         slot_mask_rows,

	input  wire  [15:0] CANONICAL_IN,
	input  wire         VGA_HS_IN,
	input  wire         VGA_VS_IN,
	input  wire         VGA_HBLANK_IN,
	input  wire         VGA_VBLANK_IN,

	output logic [7:0]  VGA_R_OUT,
	output logic [7:0]  VGA_G_OUT,
	output logic [7:0]  VGA_B_OUT,
	output logic        VGA_HS_OUT,
	output logic        VGA_VS_OUT,
	output logic        VGA_HBLANK_OUT,
	output logic        VGA_VBLANK_OUT,

	input  wire  [15:0] sdram_data_in,
	output logic [15:0] sdram_data_out,
	output logic        sdram_data_oe,
	output logic        sdram_cke,
	output logic        sdram_cs,
	output logic        sdram_ras,
	output logic        sdram_cas,
	output logic        sdram_we,
	output logic [1:0]  sdram_dqm,
	output logic [12:0] sdram_addr,
	output logic [1:0]  sdram_ba,

	output logic        sdram_overflow,
	output logic        sdram_underflow,
	output logic        sdram_init_done
);

	logic [2:0] osd_bloom_width_q        =   3'd0;
	logic [1:0] bloom_exp_q              =   2'd0;
	logic [9:0] bloom_curve_gain_q       = 10'd64;
	logic [9:0] halo_curve_gain_q        = 10'd64;
	logic [5:0] halo_filter_q            =   6'd0;
	logic [1:0] halo_spread_mode_q       =   2'd0;
	logic [2:0] halo_knee_mode_q         = vfb_control_pkg::KNEE_16;
	logic       halo_grid_8_q            = 1'b0;
	wire        half_v_240p_next         = active_height < 12'd400;
	logic       half_v_240p_q            = 1'b0;
	logic       color_space_amp709_q = 1'b0;
	logic [2:0] presentation_color_q     = 3'd0;
	logic [1:0] slot_mask_mode_q         = 2'd0;
	logic       slot_mask_rows_q         = 1'b0;

	always_ff @(posedge clk_sys) begin
		osd_bloom_width_q        <= osd_bloom_width;
		bloom_exp_q              <= bloom_exp;
		bloom_curve_gain_q       <= bloom_curve_gain;
		halo_curve_gain_q        <= halo_curve_gain;
		halo_filter_q            <= halo_filter;
		halo_spread_mode_q       <= halo_spread_mode;
		halo_knee_mode_q         <= halo_knee_mode;
		halo_grid_8_q            <= halo_grid_8;
		half_v_240p_q            <= half_v_240p_next;
		color_space_amp709_q <= color_space_amp709;
		presentation_color_q     <= presentation_color;
		slot_mask_mode_q         <= slot_mask_mode;
		slot_mask_rows_q         <= slot_mask_rows;
	end

	logic [15:0] delayed_canonical;
	logic        delayed_hs;
	logic        delayed_vs;
	logic        delayed_hblank;
	logic        delayed_vblank;
	import vfb_layout_pkg::*;
	// 2'd0 = 16 lines, 2'd1 = 8 lines, 2'd2 = 4 lines (240p halves vertical cell height).
	wire [1:0]  halo_v_grid_q = half_v_240p_q ? (halo_grid_8_q ? GRID_V4 : GRID_V8)
	                                          : (halo_grid_8_q ? GRID_V8 : GRID_V16);
	wire [11:0] line_delay    = vfb_halo_delay_lines(halo_v_grid_q);
	// Give the line-delay logic, SDRAM controller, and wide halo separate
	// registered reset drivers. Discard coarse history when cell dimensions change.
	(* preserve, dont_merge *) logic primary_line_delay_reset_q = 1'b1;
	(* preserve, dont_merge *) logic primary_sdram_reset_q      = 1'b1;
	(* preserve, dont_merge *) logic wide_halo_reset_q          = 1'b1;
	always_ff @(posedge clk_sys) begin
		primary_line_delay_reset_q <= reset;
		primary_sdram_reset_q      <= reset;
		wide_halo_reset_q          <= reset || (halo_grid_8_q != halo_grid_8) ||
		                              (half_v_240p_q != half_v_240p_next);
	end

	vfb_sdram_delay #(
		.SDRAM_MHZ(125),
		.FIFO_DEPTH(SDR_FIFO_DEPTH)
	) primary_line_delay (
		.clk_sys(clk_sys),
		.reset(primary_line_delay_reset_q),
		.controller_reset(primary_sdram_reset_q),
		.ce_pix(ce_pix),
		.line_delay(line_delay),
		.CANONICAL_IN(CANONICAL_IN),
		.VGA_HS_IN(VGA_HS_IN),
		.VGA_VS_IN(VGA_VS_IN),
		.VGA_HBLANK_IN(VGA_HBLANK_IN),
		.VGA_VBLANK_IN(VGA_VBLANK_IN),
		.CANONICAL_OUT(delayed_canonical),
		.VGA_HS_OUT(delayed_hs),
		.VGA_VS_OUT(delayed_vs),
		.VGA_HBLANK_OUT(delayed_hblank),
		.VGA_VBLANK_OUT(delayed_vblank),
		.sdram_data_in(sdram_data_in),
		.sdram_data_out(sdram_data_out),
		.sdram_data_oe(sdram_data_oe),
		.sdram_cke(sdram_cke),
		.sdram_cs(sdram_cs),
		.sdram_ras(sdram_ras),
		.sdram_cas(sdram_cas),
		.sdram_we(sdram_we),
		.sdram_dqm(sdram_dqm),
		.sdram_addr(sdram_addr),
		.sdram_ba(sdram_ba),
		.overflow(sdram_overflow),
		.underflow(sdram_underflow),
		.init_done(sdram_init_done)
	);

	// Align primary pixels and video timing with the halo.
	initial begin
		if (PRIMARY_H_DELAY < 5)
			$error("vfb_halo_pipeline invalid primary delay");
	end

	(* ramstyle = "MLAB" *) logic [19:0] horizontal_delay [0:PRIMARY_H_DELAY-1];
	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			horizontal_delay[0] <= {delayed_hs, delayed_vs, delayed_hblank,
			                        delayed_vblank, delayed_canonical};
			for (int i = 1; i < PRIMARY_H_DELAY; i = i + 1)
				horizontal_delay[i] <= horizontal_delay[i-1];
		end
	end

	wire [19:0] filter_input = horizontal_delay[PRIMARY_H_DELAY-1];

	// Tap four enables early so the calibrated RGB and compact primary stay aligned.
	wire [23:0] bloom_input;
	vfb_atari_dac delayed_dac (
		.clk_sys(clk_sys), .ce_pix(ce_pix),
		.pixel(horizontal_delay[PRIMARY_H_DELAY-5][14:0]), .rgb(bloom_input)
	);

	logic [9:0] composite_r;
	logic [9:0] composite_g;
	logic [9:0] composite_b;
	logic       composite_hs;
	logic       composite_vs;
	logic       composite_hblank;
	logic       composite_vblank;

	vfb_filter bloom_filter (
		.clk_sys(clk_sys),
		.ce_pix(ce_pix),
		.reset(reset),
		.osd_bloom_width(osd_bloom_width_q),
		.rgb_in(bloom_input),
		.bloom_exp(bloom_exp_q),
		.bloom_curve_gain(bloom_curve_gain_q),
		.half_v(half_v_240p_q),
		.CANONICAL_IN(filter_input[15:0]),
		.VGA_HS_IN(filter_input[19]),
		.VGA_VS_IN(filter_input[18]),
		.VGA_HBLANK_IN(filter_input[17]),
		.VGA_VBLANK_IN(filter_input[16]),
		.VGA_R_OUT(composite_r),
		.VGA_G_OUT(composite_g),
		.VGA_B_OUT(composite_b),
		.VGA_HS_OUT(composite_hs),
		.VGA_VS_OUT(composite_vs),
		.VGA_HBLANK_OUT(composite_hblank),
		.VGA_VBLANK_OUT(composite_vblank)
	);

	logic [15:0] wide_halo_r;
	logic [15:0] wide_halo_g;
	logic [15:0] wide_halo_b;
	logic        wide_halo_valid;

	vfb_halo_wide #(
		.MAX_WIDTH(MAX_WIDTH)
	) wide_halo (
		.clk_sys(clk_sys),
		.reset(wide_halo_reset_q),
		.ce_pix(ce_pix),
		.halo_curve_gain(halo_curve_gain_q),
		.halo_spread_mode(halo_spread_mode_q),
		.halo_knee_mode(halo_knee_mode_q),
		.halo_grid_8(halo_grid_8_q),
		.halo_v_grid(halo_v_grid_q),
		.active_height(active_height),
		.rgb_in(live_rgb),
		.VGA_HBLANK_IN(VGA_HBLANK_IN),
		.VGA_VBLANK_IN(VGA_VBLANK_IN),
		.HALO_R_OUT(wide_halo_r),
		.HALO_G_OUT(wide_halo_g),
		.HALO_B_OUT(wide_halo_b),
		.HALO_VALID_OUT(wide_halo_valid)
	);

	// Keep one fractional bit after multiplying the Q10.6 sample by gain/32.
	// Round once when adding the halo to the primary image and bloom.
	function automatic [11:0] scaled_halo_q1(
		input logic [15:0] channel_q6,
		input logic [5:0]  gain
	);
		logic [21:0] product;
		begin
			product        = channel_q6 * gain;
			scaled_halo_q1 = product[21:10];
		end
	endfunction

	function automatic [9:0] add_halo_10(
		input logic [9:0]  primary,
		input logic [11:0] halo_q1
	);
		logic [12:0] sum;
		begin
			sum         = {2'b00, primary, 1'b1} + {1'b0, halo_q1};
			add_halo_10 = (|sum[12:11]) ? 10'd1023 : sum[10:1];
		end
	endfunction

	logic [9:0]  mix_composite_r;
	logic [9:0]  mix_composite_g;
	logic [9:0]  mix_composite_b;
	logic [11:0] mix_halo_r_q1;
	logic [11:0] mix_halo_g_q1;
	logic [11:0] mix_halo_b_q1;
	logic        mix_hs;
	logic        mix_vs;
	logic        mix_hblank;
	logic        mix_vblank;
	logic [9:0]  mixed_r;
	logic [9:0]  mixed_g;
	logic [9:0]  mixed_b;
	logic        mixed_hs;
	logic        mixed_vs;
	logic        mixed_hblank;
	logic        mixed_vblank;

	function automatic logic [7:0] clamp_channel(input logic [9:0] value);
		clamp_channel = |value[9:8] ? 8'hff : value[7:0];
	endfunction

	vfb_final_present final_present (
		.clk_sys(clk_sys),
		.reset(reset),
		.ce_pix(ce_pix),
		.color_space_amp709(color_space_amp709_q),
		.presentation_color(presentation_color_q),
		.slot_mask_mode(slot_mask_mode_q),
		.slot_mask_rows(slot_mask_rows_q),
		.VGA_R_IN(clamp_channel(mixed_r)),
		.VGA_G_IN(clamp_channel(mixed_g)),
		.VGA_B_IN(clamp_channel(mixed_b)),
		.VGA_HS_IN(mixed_hs),
		.VGA_VS_IN(mixed_vs),
		.VGA_HBLANK_IN(mixed_hblank),
		.VGA_VBLANK_IN(mixed_vblank),
		.VGA_R_OUT(VGA_R_OUT),
		.VGA_G_OUT(VGA_G_OUT),
		.VGA_B_OUT(VGA_B_OUT),
		.VGA_HS_OUT(VGA_HS_OUT),
		.VGA_VS_OUT(VGA_VS_OUT),
		.VGA_HBLANK_OUT(VGA_HBLANK_OUT),
		.VGA_VBLANK_OUT(VGA_VBLANK_OUT)
	);

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			mix_composite_r  <= 10'd0;
			mix_composite_g  <= 10'd0;
			mix_composite_b  <= 10'd0;
			mix_halo_r_q1    <= 12'd0;
			mix_halo_g_q1    <= 12'd0;
			mix_halo_b_q1    <= 12'd0;
			mix_hs           <=  1'b1;
			mix_vs           <=  1'b1;
			mix_hblank       <=  1'b1;
			mix_vblank       <=  1'b1;
			mixed_r      <= 10'd0;
			mixed_g      <= 10'd0;
			mixed_b      <= 10'd0;
			mixed_hs     <=  1'b1;
			mixed_vs     <=  1'b1;
			mixed_hblank <=  1'b1;
			mixed_vblank <=  1'b1;
		end else if (ce_pix) begin
			logic [5:0] halo_gain;

			if (mix_hblank || mix_vblank) begin
				mixed_r <= 10'd0;
				mixed_g <= 10'd0;
				mixed_b <= 10'd0;
			end else begin
				mixed_r <= add_halo_10(mix_composite_r, mix_halo_r_q1);
				mixed_g <= add_halo_10(mix_composite_g, mix_halo_g_q1);
				mixed_b <= add_halo_10(mix_composite_b, mix_halo_b_q1);
			end
			mixed_hs     <= mix_hs;
			mixed_vs     <= mix_vs;
			mixed_hblank <= mix_hblank;
			mixed_vblank <= mix_vblank;

			halo_gain = wide_halo_valid ? halo_filter_q : 6'd0;
			mix_composite_r <= composite_r;
			mix_composite_g <= composite_g;
			mix_composite_b <= composite_b;
			mix_halo_r_q1   <= scaled_halo_q1(wide_halo_r, halo_gain);
			mix_halo_g_q1   <= scaled_halo_q1(wide_halo_g, halo_gain);
			mix_halo_b_q1   <= scaled_halo_q1(wide_halo_b, halo_gain);
			mix_hs          <= composite_hs;
			mix_vs          <= composite_vs;
			mix_hblank      <= composite_hblank;
			mix_vblank      <= composite_vblank;
		end
	end

endmodule
`default_nettype wire

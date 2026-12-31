// ============================================================================
// Raster counters, pixel enable and sync timing for the vector framebuffer.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module vfb_raster_timing (
	input wire                              clk_render,
	input wire                              timing_reset,
	input vfb_video_modes_pkg::video_mode_t mode,
	input wire                              mode_commit,
	input wire                              grid_commit,
	input wire                              grid_8,

	output wire         frame_wrap,
	output wire         grid_boundary,
	output logic        ce_pixel  =  1'b0,
	output logic [10:0] h_counter = 11'd0,
	output logic [10:0] v_counter = 11'd0,
	output logic        raw_hsync,
	output logic        raw_vsync,
	output logic        raw_hblank,
	output logic        raw_vblank
);

	logic        half_rate_phase  =  1'b0;
	logic [12:0] fractional_phase = 13'd0;
	logic        v_end_q          =  1'b0;

	// When only the halo grid changes, HDMI_FREEZE holds the picture while readout continues.
	// To keep VSYNC on time, skip whole tile rows when the halo delay increases and repeat
	// them when it decreases. The adjustment is 48 scanlines, or 24 in 240p.
	localparam logic [10:0] GRID_LINE      = 11'd192;
	localparam logic [10:0] GRID_STEP      = 11'(vfb_layout_pkg::VFB_HALO_DELAY_16_LINES -
	                                             vfb_layout_pkg::VFB_HALO_DELAY_8_LINES);
	localparam logic [10:0] GRID_STEP_240P = 11'(vfb_layout_pkg::VFB_HALO_DELAY_8_LINES -
	                                             vfb_layout_pkg::VFB_HALO_DELAY_4_LINES);
	wire [10:0]             grid_step      = mode.is_240p ? GRID_STEP_240P : GRID_STEP;

	wire   h_end         = (h_counter == mode.h_total[10:0]);
	assign frame_wrap    = ce_pixel && h_end && v_end_q;
	assign grid_boundary = ce_pixel && h_end && (v_counter == GRID_LINE - 1'd1);

	always_ff @(posedge clk_render) begin
		if (timing_reset || mode_commit) begin
			fractional_phase <= 13'd0;
			ce_pixel         <=  1'b0;
		end else if (mode.is_1080p || (mode.is_120hz && !mode.is_480p)) begin
			ce_pixel <= 1'b1;
		end else if (mode.is_240p || mode.is_480p) begin
			// Emit step / (step + wrap) pixels per 125 MHz clock.
			if (fractional_phase >= mode.pixel_wrap) begin
				fractional_phase <= fractional_phase - mode.pixel_wrap;
				ce_pixel         <= 1'b1;
			end else begin
				fractional_phase <= fractional_phase + mode.pixel_step;
				ce_pixel         <= 1'b0;
			end
		end else begin
			ce_pixel <= !half_rate_phase;
		end
	end

	always_ff @(posedge clk_render) begin
		if (timing_reset || mode_commit)
			v_end_q <= 1'b0;
		else
			v_end_q <= (v_counter >= mode.v_total[10:0]);
	end

	always_ff @(posedge clk_render) begin
		if (timing_reset) begin
			// Start in vertical blanking at the end of a complete line.
			half_rate_phase <= 1'b0;
			h_counter       <= mode.h_total[10:0];
			v_counter       <= mode.fb_height[10:0] + 11'd2;
		end else if (mode_commit) begin
			// Restarting the pixel cadence can add one render clock to the
			// first line after a mode change. The pixel count stays the same.
			half_rate_phase <=  1'b0;
			h_counter       <= 11'd0;
			v_counter       <= 11'd0;
		end else begin
			half_rate_phase <= !half_rate_phase;
			if (ce_pixel) begin
				if (h_end) begin
					h_counter <= 11'd0;
					if (grid_commit)
						v_counter <= grid_8 ? GRID_LINE - grid_step : GRID_LINE + grid_step;
					else
						v_counter <= v_end_q ? 11'd0 : v_counter + 1'd1;
				end else begin
					h_counter <= h_counter + 1'd1;
				end
			end
		end
	end

	// Active-low sync pulses, active-high blanking.
	always_comb begin
		raw_hsync  = !((h_counter >= mode.hs_start[10:0]) && (h_counter < mode.hs_end[10:0]));
		raw_vsync  = !((v_counter >= mode.vs_start[10:0]) && (v_counter < mode.vs_end[10:0]));
		raw_hblank = (h_counter >= mode.fb_width[10:0]);
		raw_vblank = (v_counter >= mode.fb_height[10:0]);
	end
endmodule

`default_nettype wire

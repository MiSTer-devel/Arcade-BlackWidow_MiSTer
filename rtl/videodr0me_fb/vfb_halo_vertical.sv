// ============================================================================
// Vertical halo filter and seven-row history for each frame epoch.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Applies an eight-tap symmetric filter with six-cycle latency (in_valid to
// out_valid). out_safe is high when at least one tap lies within 0..in_height-1.
// ============================================================================

`default_nettype none

module vfb_halo_vertical #(
	parameter integer MAX_COARSE_WIDTH = vfb_layout_pkg::VFB_MAX_COARSE_WIDTH,
	parameter integer COARSE_W         = $clog2(MAX_COARSE_WIDTH +
	                                            vfb_layout_pkg::VFB_HALO_RIGHT_PAD + 1)
) (
	input wire        clk_sys,
	input wire        reset,
	input wire  [1:0] spread_mode,

	input wire                                          in_valid,
	input wire  [COARSE_W-1:0]                          in_x,
	input wire  [7:0]                                   in_y,
	input wire  [7:0]                                   in_height,
	input wire                                          in_epoch,
	input wire  [vfb_halo_kernel_pkg::ENERGY_RGB_W-1:0] in_rgb,

	output logic                                         out_valid,
	output logic                                         out_safe,
	output logic [COARSE_W-1:0]                          out_x,
	output logic [7:0]                                   out_y,
	output logic [2:0]                                   out_bank,
	output logic                                         out_epoch,
	output logic [vfb_halo_kernel_pkg::ENERGY_RGB_W-1:0] out_rgb
);
	import vfb_halo_kernel_pkg::*;

	function automatic logic reduced_y_tap_valid(
		input logic [7:0] y,
		input logic [2:0] tap,
		input logic [7:0] height
	);
		logic [7:0] tap_ext;
		logic [7:0] tap_y;
		begin
			tap_ext = {5'd0, tap};
			if (y < tap_ext) begin
				reduced_y_tap_valid = 1'b0;
			end else begin
				tap_y               = y - tap_ext;
				reduced_y_tap_valid = (tap_y < height);
			end
		end
	endfunction

	// Each coarse x position stores the previous seven reduced rows.
	(* ramstyle = "M10K, no_rw_check" *)
	logic [ENERGY_HISTORY_W-1:0] blur_history_0 [0:MAX_COARSE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *)
	logic [ENERGY_HISTORY_W-1:0] blur_history_1 [0:MAX_COARSE_WIDTH-1];
	logic                        feed_valid;
	logic [COARSE_W-1:0]         feed_x;
	logic [7:0]                  feed_y;
	logic [7:0]                  feed_height;
	logic                        feed_epoch;
	logic [ENERGY_RGB_W-1:0]     feed_rgb;
	logic                        stage_valid;
	logic [COARSE_W-1:0]         stage_x;
	logic [7:0]                  stage_y;
	logic                        stage_epoch;
	logic [ENERGY_RGB_W-1:0]     stage_rgb;
	logic [ENERGY_HISTORY_W-1:0] stage_history;
	logic [7:0]                  stage_tap_valid;
	wire  [ENERGY_RGB_W-1:0]     blur_row_0 = stage_history[ENERGY_RGB_W-1:0];
	wire  [ENERGY_RGB_W-1:0]     blur_row_1 = stage_history[2*ENERGY_RGB_W-1:ENERGY_RGB_W];
	wire  [ENERGY_RGB_W-1:0]     blur_row_2 = stage_history[3*ENERGY_RGB_W-1:2*ENERGY_RGB_W];
	wire  [ENERGY_RGB_W-1:0]     blur_row_3 = stage_history[4*ENERGY_RGB_W-1:3*ENERGY_RGB_W];
	wire  [ENERGY_RGB_W-1:0]     blur_row_4 = stage_history[5*ENERGY_RGB_W-1:4*ENERGY_RGB_W];
	wire  [ENERGY_RGB_W-1:0]     blur_row_5 = stage_history[6*ENERGY_RGB_W-1:5*ENERGY_RGB_W];
	wire  [ENERGY_RGB_W-1:0]     blur_row_6 = stage_history[7*ENERGY_RGB_W-1:6*ENERGY_RGB_W];

	logic                         mask_valid;
	logic                         mask_safe;
	logic [COARSE_W-1:0]          mask_x;
	logic [7:0]                   mask_y;
	logic                         mask_epoch;
	logic [ENERGY_PAIR_RGB_W-1:0] pair_edge;
	logic [ENERGY_PAIR_RGB_W-1:0] pair_near;
	logic [ENERGY_PAIR_RGB_W-1:0] pair_mid;
	logic [ENERGY_PAIR_RGB_W-1:0] pair_center;
	logic                         part_valid;
	logic                         part_safe;
	logic [COARSE_W-1:0]          part_x;
	logic [7:0]                   part_y;
	logic                         part_epoch;
	logic [SPREAD_SUM_W-1:0]      part_edge [0:2];
	logic [SPREAD_SUM_W-1:0]      part_near [0:2];
	logic [SPREAD_SUM_W-1:0]      part_mid [0:2];
	logic [SPREAD_SUM_W-1:0]      part_center [0:2];
	logic                         sum_valid;
	logic                         sum_safe;
	logic [COARSE_W-1:0]          sum_x;
	logic [7:0]                   sum_y;
	logic                         sum_epoch;
	logic [SPREAD_SUM_W-1:0]      sum_rgb [0:2];

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			feed_valid      <= 1'b0;
			feed_x          <=   '0;
			feed_y          <= 8'd0;
			feed_height     <= 8'd0;
			feed_epoch      <= 1'b0;
			feed_rgb        <=   '0;
			stage_valid     <= 1'b0;
			stage_x         <=   '0;
			stage_y         <= 8'd0;
			stage_epoch     <= 1'b0;
			stage_rgb       <=   '0;
			stage_history   <=   '0;
			stage_tap_valid <= 8'd0;
			mask_valid      <= 1'b0;
			mask_safe       <= 1'b0;
			mask_x          <=   '0;
			mask_y          <= 8'd0;
			mask_epoch      <= 1'b0;
			pair_edge       <=   '0;
			pair_near       <=   '0;
			pair_mid        <=   '0;
			pair_center     <=   '0;
			part_valid      <= 1'b0;
			part_safe       <= 1'b0;
			part_x          <=   '0;
			part_y          <= 8'd0;
			part_epoch      <= 1'b0;
			for (int c = 0; c < 3; c++) begin
				part_edge[c]   <= '0;
				part_near[c]   <= '0;
				part_mid[c]    <= '0;
				part_center[c] <= '0;
				sum_rgb[c]     <= '0;
			end
			sum_valid <= 1'b0;
			sum_safe  <= 1'b0;
			sum_x     <=   '0;
			sum_y     <= 8'd0;
			sum_epoch <= 1'b0;
			out_valid <= 1'b0;
			out_safe  <= 1'b0;
			out_x     <=   '0;
			out_y     <= 8'd0;
			out_bank  <= 3'd0;
			out_epoch <= 1'b0;
			out_rgb   <=   '0;
		end else begin
			feed_valid <= in_valid;
			if (in_valid) begin
				feed_x      <= in_x;
				feed_y      <= in_y;
				feed_height <= in_height;
				feed_epoch  <= in_epoch;
				feed_rgb    <= in_rgb;
			end
			stage_valid <= feed_valid;
			mask_valid  <= stage_valid;
			part_valid  <= mask_valid;
			sum_valid   <= part_valid;
			out_valid   <= sum_valid;
			if (feed_valid) begin
				stage_x     <= feed_x;
				stage_y     <= feed_y;
				stage_epoch <= feed_epoch;
				stage_rgb   <= feed_rgb;
				for (int i = 0; i < 8; i++)
					stage_tap_valid[i] <= reduced_y_tap_valid(feed_y, 3'(i), feed_height);
				if (feed_epoch)
					stage_history <= blur_history_1[feed_x];
				else
					stage_history <= blur_history_0[feed_x];
			end

			mask_safe  <= |stage_tap_valid;
			mask_x     <= stage_x;
			mask_y     <= stage_y;
			mask_epoch <= stage_epoch;
			// Register full-precision pairs before applying the spread weights.
			pair_edge   <= pair_rgb(mask_rgb(stage_rgb, stage_tap_valid[0]),
			                        mask_rgb(blur_row_6, stage_tap_valid[7]));
			pair_near   <= pair_rgb(mask_rgb(blur_row_0, stage_tap_valid[1]),
			                        mask_rgb(blur_row_5, stage_tap_valid[6]));
			pair_mid    <= pair_rgb(mask_rgb(blur_row_1, stage_tap_valid[2]),
			                        mask_rgb(blur_row_4, stage_tap_valid[5]));
			pair_center <= pair_rgb(mask_rgb(blur_row_2, stage_tap_valid[3]),
			                        mask_rgb(blur_row_3, stage_tap_valid[4]));

			if (stage_valid) begin
				if (stage_epoch)
					blur_history_1[stage_x] <= {stage_history[6*ENERGY_RGB_W-1:0], stage_rgb};
				else
					blur_history_0[stage_x] <= {stage_history[6*ENERGY_RGB_W-1:0], stage_rgb};
			end

			part_safe  <= mask_safe;
			part_x     <= mask_x;
			part_y     <= mask_y;
			part_epoch <= mask_epoch;

			sum_safe   <= part_safe;
			sum_x      <= part_x;
			sum_y      <= part_y;
			sum_epoch  <= part_epoch;

			out_safe   <= sum_safe;
			out_x      <= sum_x;
			out_y      <= sum_y;
			out_bank   <= vfb_layout_pkg::vfb_halo_row_bank(sum_y);
			out_epoch  <= sum_epoch;

			for (int c = 0; c < 3; c++) begin
				part_edge[c]   <= spread8_edge(pair_edge[c*ENERGY_PAIR_W +: ENERGY_PAIR_W],
				                               spread_mode);
				part_near[c]   <= spread8_near(pair_near[c*ENERGY_PAIR_W +: ENERGY_PAIR_W],
				                               spread_mode);
				part_mid[c]    <= spread8_mid(pair_mid[c*ENERGY_PAIR_W +: ENERGY_PAIR_W],
				                              spread_mode);
				part_center[c] <= spread8_center(pair_center[c*ENERGY_PAIR_W +: ENERGY_PAIR_W],
				                                 spread_mode);

				sum_rgb[c] <= part_edge[c] + part_near[c] + part_mid[c] +
				              part_center[c] + SPREAD_ROUND;

				out_rgb[c*ENERGY_W +: ENERGY_W] <= sum_rgb[c][SPREAD_SUM_W-1:SPREAD_SHIFT];
			end
		end
	end
endmodule
`default_nettype wire

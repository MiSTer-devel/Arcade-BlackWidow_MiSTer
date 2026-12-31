// ============================================================================
// Horizontal halo filter, right-edge padding and compression.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Supply columns in order from zero through coarse_width - 1. Keep in_valid low
// for the next five clocks (VFB_HALO_RIGHT_PAD) while zeros pad the right edge.
// Column zero latches the row, bank, epoch and in_safe for all five pipeline stages.
// The first two rows (in_y < VFB_RECON_FIRST_ROW) leave out_valid low.
// Count a safe row as complete only when out_valid and out_row_complete are high.
// ============================================================================

`default_nettype none

module vfb_halo_horizontal #(
	parameter integer COARSE_W = 8
) (
	input wire                 clk_sys,
	input wire                 reset,
	input wire  [1:0]          spread_mode,
	input wire  [6:0]          knee,
	input wire  [COARSE_W-1:0] coarse_width,

	input wire                                          in_valid,
	input wire                                          in_safe,
	input wire  [COARSE_W-1:0]                          in_x,
	input wire  [7:0]                                   in_y,
	input wire  [2:0]                                   in_bank,
	input wire                                          in_epoch,
	input wire  [vfb_halo_kernel_pkg::ENERGY_RGB_W-1:0] in_rgb,

	output logic                out_valid,
	output logic                out_row_complete,
	output logic [COARSE_W-1:0] out_x,
	output logic [29:0]         out_rgb,
	output logic [2:0]          out_bank,
	output logic                out_epoch,
	output logic [7:0]          out_y
);
	import vfb_halo_kernel_pkg::*;

	localparam logic [2:0] RIGHT_PAD = 3'(vfb_layout_pkg::VFB_HALO_RIGHT_PAD);

	// The knee keeps faint halo detail while compressing bright concentrations.
	// Above the knee, retain 3/8 of the excess with a rounded shift-add.
	function automatic [9:0] compress_filtered_energy(
		input logic [ENERGY_W-1:0] energy,
		input logic [6:0]          knee_threshold
	);
		logic [15:0] mapped;
		logic [15:0] delta;
		logic [17:0] soft_scaled;
		begin
			// No compression at or below the knee, or when knee_threshold is 0 (disabled).
			if (knee_threshold == 0 || {8'd0, knee_threshold} >= energy) begin
				mapped = {1'b0, energy};
			end else begin
				delta       = {1'b0, energy} - {9'd0, knee_threshold};
				soft_scaled = ({2'd0, delta} << 1) + {2'd0, delta} + 18'd4;
				mapped      = {9'd0, knee_threshold} + {1'b0, soft_scaled[17:3]};
			end
			compress_filtered_energy = (mapped > 16'd255) ? 10'd255 : mapped[9:0];
		end
	endfunction

	logic                         flush_active;
	logic [2:0]                   flush_count;
	logic [COARSE_W-1:0]          step_x;
	logic                         step_valid;
	logic                         row_start;
	logic [ENERGY_RGB_W-1:0]      step_rgb;
	logic [ENERGY_RGB_W-1:0]      h_history [0:6];
	logic [6:0]                   h_valid_history;
	logic                         row_safe;
	logic [2:0]                   row_bank;
	logic                         row_epoch;
	logic [7:0]                   row_y;
	logic                         mask_valid;
	logic                         mask_row_complete;
	logic [COARSE_W-1:0]          mask_x;
	logic [2:0]                   mask_bank;
	logic                         mask_epoch;
	logic [7:0]                   mask_y;
	logic [1:0]                   mask_spread_mode;
	logic [ENERGY_PAIR_RGB_W-1:0] mask_pair_edge;
	logic [ENERGY_PAIR_RGB_W-1:0] mask_pair_near;
	logic [ENERGY_PAIR_RGB_W-1:0] mask_pair_mid;
	logic [ENERGY_PAIR_RGB_W-1:0] mask_pair_center;
	logic                         candidate_valid;
	logic                         candidate_row_complete;
	logic [COARSE_W-1:0]          candidate_x;
	logic [2:0]                   candidate_bank;
	logic                         candidate_epoch;
	logic [7:0]                   candidate_y;
	logic                         candidate_safe;
	logic                         current_tap_valid;
	logic [6:0]                   candidate_history_valid;
	logic [ENERGY_RGB_W-1:0]      tap [0:7];
	logic                         part_valid;
	logic                         part_row_complete;
	logic [COARSE_W-1:0]          part_x;
	logic [2:0]                   part_bank;
	logic                         part_epoch;
	logic [7:0]                   part_y;
	logic [SPREAD_SUM_W-1:0]      part_edge [0:2];
	logic [SPREAD_SUM_W-1:0]      part_near [0:2];
	logic [SPREAD_SUM_W-1:0]      part_mid [0:2];
	logic [SPREAD_SUM_W-1:0]      part_center [0:2];
	logic                         total_valid;
	logic                         total_row_complete;
	logic [COARSE_W-1:0]          total_x;
	logic [2:0]                   total_bank;
	logic                         total_epoch;
	logic [7:0]                   total_y;
	logic [SPREAD_SUM_W-1:0]      outer_pair [0:2];
	logic [SPREAD_SUM_W-1:0]      inner_pair [0:2];

	always_comb begin
		step_valid = in_valid || flush_active;
		step_x     = flush_active ? coarse_width + (COARSE_W'(RIGHT_PAD) - COARSE_W'(flush_count))
		                          : in_x;
		step_rgb   = flush_active ? '0 : in_rgb;

		row_start               = in_valid && !flush_active && (in_x == '0);
		current_tap_valid       = in_valid && !flush_active && (in_x < coarse_width);
		candidate_history_valid = row_start ? 7'd0 : h_valid_history;
		tap[0]                  = step_rgb;
		for (int i = 0; i < 7; i++)
			tap[i+1] = mask_rgb(h_history[i], candidate_history_valid[i]);

		candidate_x            = step_x;
		candidate_bank         = row_start ? in_bank : row_bank;
		candidate_epoch        = row_start ? in_epoch : row_epoch;
		candidate_y            = row_start ? in_y : row_y;
		candidate_safe         = row_start ? in_safe : row_safe;
		candidate_valid        = step_valid &&
		                         (candidate_x < coarse_width + COARSE_W'(RIGHT_PAD)) &&
		                         (candidate_y >= 8'(vfb_layout_pkg::VFB_RECON_FIRST_ROW));
		candidate_row_complete = (candidate_x + 1'b1 >= coarse_width + COARSE_W'(RIGHT_PAD)) &&
		                         candidate_safe;
	end

	logic                blur_valid;
	logic                blur_row_complete;
	logic [COARSE_W-1:0] blur_x;
	logic [2:0]          blur_bank;
	logic                blur_epoch;
	logic [7:0]          blur_y;
	logic [ENERGY_W-1:0] blur_rgb [0:2];

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			flush_active      <= 1'b0;
			flush_count       <= 3'd0;
			blur_valid        <= 1'b0;
			blur_row_complete <= 1'b0;
			blur_x            <=   '0;
			blur_bank         <= 3'd0;
			blur_epoch        <= 1'b0;
			blur_y            <= 8'd0;
			for (int c = 0; c < 3; c++) begin
				part_edge[c]   <= '0;
				part_near[c]   <= '0;
				part_mid[c]    <= '0;
				part_center[c] <= '0;
				outer_pair[c]  <= '0;
				inner_pair[c]  <= '0;
				blur_rgb[c]    <= '0;
			end
			out_valid          <=  1'b0;
			out_row_complete   <=  1'b0;
			out_x              <=    '0;
			out_rgb            <= 30'd0;
			out_bank           <=  3'd0;
			out_epoch          <=  1'b0;
			out_y              <=  8'd0;
			row_safe           <=  1'b0;
			row_bank           <=  3'd0;
			row_epoch          <=  1'b0;
			row_y              <=  8'd0;
			mask_valid         <=  1'b0;
			mask_row_complete  <=  1'b0;
			mask_x             <=    '0;
			mask_bank          <=  3'd0;
			mask_epoch         <=  1'b0;
			mask_y             <=  8'd0;
			mask_spread_mode   <=  2'd0;
			mask_pair_edge     <=    '0;
			mask_pair_near     <=    '0;
			mask_pair_mid      <=    '0;
			mask_pair_center   <=    '0;
			part_valid         <=  1'b0;
			part_row_complete  <=  1'b0;
			part_x             <=    '0;
			part_bank          <=  3'd0;
			part_epoch         <=  1'b0;
			part_y             <=  8'd0;
			total_valid        <=  1'b0;
			total_row_complete <=  1'b0;
			total_x            <=    '0;
			total_bank         <=  3'd0;
			total_epoch        <=  1'b0;
			total_y            <=  8'd0;
			for (int i = 0; i < 7; i++) h_history[i] <= '0;
			h_valid_history <= 7'd0;
		end else begin
			mask_valid        <= candidate_valid;
			mask_row_complete <= candidate_row_complete;
			mask_x            <= candidate_x;
			mask_bank         <= candidate_bank;
			mask_epoch        <= candidate_epoch;
			mask_y            <= candidate_y;
			mask_spread_mode  <= spread_mode;
			mask_pair_edge    <= pair_rgb(tap[0], tap[7]);
			mask_pair_near    <= pair_rgb(tap[1], tap[6]);
			mask_pair_mid     <= pair_rgb(tap[2], tap[5]);
			mask_pair_center  <= pair_rgb(tap[3], tap[4]);
			part_valid        <= mask_valid;
			total_valid       <= part_valid;
			blur_valid        <= total_valid;
			out_valid         <= blur_valid;

			part_row_complete  <= mask_row_complete;
			part_x             <= mask_x;
			part_bank          <= mask_bank;
			part_epoch         <= mask_epoch;
			part_y             <= mask_y;

			total_row_complete <= part_row_complete;
			total_x            <= part_x;
			total_bank         <= part_bank;
			total_epoch        <= part_epoch;
			total_y            <= part_y;

			blur_row_complete <= total_row_complete;
			blur_x            <= total_x;
			blur_bank         <= total_bank;
			blur_epoch        <= total_epoch;
			blur_y            <= total_y;

			out_row_complete  <= blur_row_complete;
			out_x             <= blur_x;
			out_bank          <= blur_bank;
			out_epoch         <= blur_epoch;
			out_y             <= blur_y;

			// Register the inner and outer sums separately before rounding.
			for (int c = 0; c < 3; c++) begin
				logic [SPREAD_SUM_W-1:0] combined;

				part_edge[c]   <= spread8_edge(mask_pair_edge[c*ENERGY_PAIR_W +: ENERGY_PAIR_W],
				                               mask_spread_mode);
				part_near[c]   <= spread8_near(mask_pair_near[c*ENERGY_PAIR_W +: ENERGY_PAIR_W],
				                               mask_spread_mode);
				part_mid[c]    <= spread8_mid(mask_pair_mid[c*ENERGY_PAIR_W +: ENERGY_PAIR_W],
				                              mask_spread_mode);
				part_center[c] <= spread8_center(mask_pair_center[c*ENERGY_PAIR_W +: ENERGY_PAIR_W],
				                                 mask_spread_mode);

				outer_pair[c]  <= part_edge[c] + part_near[c];
				inner_pair[c]  <= part_mid[c] + part_center[c];
				combined = outer_pair[c] + inner_pair[c] + SPREAD_ROUND;
				blur_rgb[c] <= combined[SPREAD_SUM_W-1:SPREAD_SHIFT];

				out_rgb[c*10 +: 10] <= compress_filtered_energy(blur_rgb[c], knee);
			end

			if (in_valid && in_x + 1'b1 >= coarse_width) begin
				flush_active <= 1'b1;
				flush_count  <= RIGHT_PAD;
			end else if (flush_active) begin
				if (flush_count == 3'd1) begin
					flush_active <= 1'b0;
					flush_count  <= 3'd0;
				end else begin
					flush_count <= flush_count - 1'b1;
				end
			end

			if (step_valid) begin
				if (row_start) begin
					row_safe  <= in_safe;
					row_bank  <= in_bank;
					row_epoch <= in_epoch;
					row_y     <= in_y;
				end
				for (int i = 1; i < 7; i++) h_history[i] <= h_history[i-1];
				h_history[0]    <= step_rgb;
				h_valid_history <= {row_start ? 6'd0 : h_valid_history[5:0], current_tap_valid};
			end
		end
	end
endmodule
`default_nettype wire

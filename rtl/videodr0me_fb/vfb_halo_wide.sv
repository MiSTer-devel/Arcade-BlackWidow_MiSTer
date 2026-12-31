// ============================================================================
// Broad, low-resolution halo generator.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Reduces each 16x16, 16x8, 8x8, or 8x4 cell to one sample, applies one of four
// symmetric equal-gain eight-tap filters, soft-limits the result, and reconstructs
// full-resolution RGB.
//
// Reset and changes to the grid or raster size can interrupt a scan.
// The halo rebuilds its row history from subsequent scans. A brief change
// in glow during this transition is acceptable. Game EOF preserves history.
// ============================================================================

`default_nettype none

module vfb_halo_wide #(
	parameter integer MAX_WIDTH        = vfb_layout_pkg::VFB_MAX_ACTIVE_WIDTH,
	parameter integer H_DELAY          = vfb_layout_pkg::VFB_RECON_H_DELAY,
	parameter integer MAX_COARSE_WIDTH = MAX_WIDTH / 8
) (
	input  wire         clk_sys,
	input  wire         reset,
	input  wire         ce_pix,

	input  wire  [9:0]  halo_curve_gain,
	input  wire  [1:0]  halo_spread_mode,
	input  wire  [2:0]  halo_knee_mode,
	input  wire         halo_grid_8,
	input  wire  [1:0]  halo_v_grid,
	input  wire  [11:0] active_height,
	input wire [23:0] rgb_in,
	input  wire         VGA_HBLANK_IN,
	input  wire         VGA_VBLANK_IN,

	output logic [15:0] HALO_R_OUT,
	output logic [15:0] HALO_G_OUT,
	output logic [15:0] HALO_B_OUT,
	output logic        HALO_VALID_OUT
);

	localparam integer COARSE_W =
	    $clog2(MAX_COARSE_WIDTH + vfb_layout_pkg::VFB_HALO_RIGHT_PAD + 1);
	import vfb_layout_pkg::*;
	import vfb_halo_kernel_pkg::*;
	wire [11:0] recon_delay = vfb_halo_delay_lines(halo_v_grid);

	logic [9:0]  halo_curve_gain_q     =  10'd64;
	logic [1:0]  halo_spread_mode_q    =    2'd0;
	logic [6:0]  halo_knee_threshold_q =    7'd0;
	logic [11:0] active_height_q       = 12'd480;

	always_ff @(posedge clk_sys) begin
		halo_curve_gain_q  <= halo_curve_gain;
		halo_spread_mode_q <= halo_spread_mode;
		active_height_q    <= active_height;
		case (halo_knee_mode)
			vfb_control_pkg::KNEE_2:  halo_knee_threshold_q <=  7'd2;
			vfb_control_pkg::KNEE_4:  halo_knee_threshold_q <=  7'd4;
			vfb_control_pkg::KNEE_6:  halo_knee_threshold_q <=  7'd6;
			vfb_control_pkg::KNEE_8:  halo_knee_threshold_q <=  7'd8;
			vfb_control_pkg::KNEE_16: halo_knee_threshold_q <= 7'd16;
			vfb_control_pkg::KNEE_24: halo_knee_threshold_q <= 7'd24;
			vfb_control_pkg::KNEE_32: halo_knee_threshold_q <= 7'd32;
			default:                  halo_knee_threshold_q <=  7'd0;
		endcase
	end

	initial begin
		if ((MAX_WIDTH % 8) != 0 || MAX_COARSE_WIDTH < MAX_WIDTH / 8)
			$error("vfb_halo_wide requires storage for MAX_WIDTH / 8 cells");
		if (MAX_WIDTH > 2040)
			$error("vfb_halo_wide MAX_WIDTH exceeds its coordinate range");
	end

	// Apply square-law excitation (exponent 2) to each DAC channel.
	// The three channel addresses index the same curve in logic.
	(* romstyle = "logic" *) logic [9:0] square10_rom_r [0:255];
	(* romstyle = "logic" *) logic [9:0] square10_rom_g [0:255];
	(* romstyle = "logic" *) logic [9:0] square10_rom_b [0:255];

	initial begin
		for (int i = 0; i < 256; i++) begin
			logic [9:0] val;
			val               = vfb_curve_pkg::gun_curve(i[7:0], vfb_curve_pkg::GUN_EXP_SQUARE);
			square10_rom_r[i] = val;
			square10_rom_g[i] = val;
			square10_rom_b[i] = val;
		end
	end

	// Apply the Halo Curve gain on the next enable before accumulating the cell.
	logic [9:0] sq_r_q;
	logic [9:0] sq_g_q;
	logic [9:0] sq_b_q;
	logic       source_in_hblank_q;
	logic       source_in_vblank_q;

	logic [9:0] source_r_q;
	logic [9:0] source_g_q;
	logic [9:0] source_b_q;
	logic       source_hblank_q;
	logic       source_vblank_q;
	logic       source_hblank_d;
	logic       source_vblank_d;

	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			sq_r_q <= square10_rom_r[rgb_in[23:16]];
			sq_g_q <= square10_rom_g[rgb_in[15:8]];
			sq_b_q <= square10_rom_b[rgb_in[7:0]];
			source_r_q <= vfb_layout_pkg::vfb_apply_curve_gain_10(sq_r_q, halo_curve_gain_q);
			source_g_q <= vfb_layout_pkg::vfb_apply_curve_gain_10(sq_g_q, halo_curve_gain_q);
			source_b_q <= vfb_layout_pkg::vfb_apply_curve_gain_10(sq_b_q, halo_curve_gain_q);
		end
	end

	// All four cell sizes (16x16, 16x8, 8x8, 8x4) share the reducer and row
	// memories; row depth is sized for 8-column cells and accumulators for 16x16.
	logic                hblank_d;
	logic [3:0]          h_phase;
	logic [3:0]          v_phase;
	logic [7:0]          reduce_y;
	logic [7:0]          reduced_height;
	logic                source_epoch;
	wire                 next_source_epoch = ~source_epoch;
	logic [COARSE_W-1:0] coarse_x;
	logic [COARSE_W-1:0] coarse_width;
	logic [13:0]         h_sum_r;
	logic [13:0]         h_sum_g;
	logic [13:0]         h_sum_b;

	// Reconstruction counts lines at stage 1 (source_in_*_q), before the reducer.
	// Leave ce_pix out of the *_raw edge flags whose consumers already gate on ce_pix.
	wire line_start_raw                 = hblank_d && !source_in_hblank_q;
	wire line_start                     = ce_pix && line_start_raw;
	wire reconstruction_frame_start_raw = source_vblank_q && !source_in_vblank_q;
	wire       source_line_end                = ce_pix && !source_hblank_d && source_hblank_q;
	wire       source_frame_active_start      = ce_pix && source_vblank_d && !source_vblank_q;
	wire       source_active                  = ce_pix && !source_hblank_q && !source_vblank_q;
	wire [3:0] h_grid_phase_last              = halo_grid_8 ? 4'd7 : 4'd15;
	wire [3:0] v_grid_phase_last              = (halo_v_grid == GRID_V4) ? 4'd3 :
	                                            (halo_v_grid == GRID_V8) ? 4'd7 : 4'd15;
	wire       normal_group                   = source_active && (h_phase == h_grid_phase_last);

	logic                zero_fill_active;
	logic [COARSE_W-1:0] zero_fill_x;
	logic [3:0]          zero_fill_phase;
	logic [7:0]          zero_fill_y;
	logic                zero_fill_epoch;

	logic                tail_fill_active;
	logic [COARSE_W-1:0] tail_fill_x;
	logic [3:0]          tail_fill_phase;
	logic [7:0]          tail_fill_y;
	logic                tail_fill_epoch;
	logic [14:0]         tail_fill_r;
	logic [14:0]         tail_fill_g;
	logic [14:0]         tail_fill_b;

	wire                next_sample_valid = normal_group || tail_fill_active ||
	                                        (ce_pix && zero_fill_active);
	wire [COARSE_W-1:0] next_sample_x     = tail_fill_active ? tail_fill_x :
	                                        zero_fill_active ? zero_fill_x : coarse_x;
	wire [3:0]          next_sample_phase = tail_fill_active ? tail_fill_phase :
	                                        zero_fill_active ? zero_fill_phase : v_phase;
	wire [7:0]          next_sample_y     = tail_fill_active ? tail_fill_y :
	                                        zero_fill_active ? zero_fill_y : reduce_y;
	wire                next_sample_epoch = tail_fill_active ? tail_fill_epoch :
	                                        zero_fill_active ? zero_fill_epoch : source_epoch;
	wire [14:0]         next_sample_r     = tail_fill_active ? tail_fill_r :
	                                        zero_fill_active ? 15'd0 :
	                                            {1'b0, h_sum_r} + {5'd0, source_r_q};
	wire [14:0]         next_sample_g     = tail_fill_active ? tail_fill_g :
	                                        zero_fill_active ? 15'd0 :
	                                            {1'b0, h_sum_g} + {5'd0, source_g_q};
	wire [14:0]         next_sample_b     = tail_fill_active ? tail_fill_b :
	                                        zero_fill_active ? 15'd0 :
	                                            {1'b0, h_sum_b} + {5'd0, source_b_q};

	logic                sample_valid;
	logic [COARSE_W-1:0] sample_x;
	logic [3:0]          sample_phase;
	logic [7:0]          sample_y;
	logic                sample_epoch;
	logic [14:0]         sample_r;
	logic [14:0]         sample_g;
	logic [14:0]         sample_b;

	(* ramstyle = "M10K, no_rw_check" *) logic [17:0] vertical_acc_r [0:MAX_COARSE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [17:0] vertical_acc_g [0:MAX_COARSE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [17:0] vertical_acc_b [0:MAX_COARSE_WIDTH-1];

	logic                acc_stage_valid;
	logic [COARSE_W-1:0] acc_stage_x;
	logic [3:0]          acc_stage_phase;
	logic [7:0]          acc_stage_y;
	logic                acc_stage_epoch;
	logic [14:0]         acc_stage_r;
	logic [14:0]         acc_stage_g;
	logic [14:0]         acc_stage_b;
	logic [17:0]         acc_stage_sum_r;
	logic [17:0]         acc_stage_sum_g;
	logic [17:0]         acc_stage_sum_b;

	logic                    low_valid;
	logic [COARSE_W-1:0]     low_x;
	logic [7:0]              low_y;
	logic                    low_epoch;
	logic [ENERGY_RGB_W-1:0] low_rgb;

	logic                low_total_valid;
	logic [COARSE_W-1:0] low_total_x;
	logic [7:0]          low_total_y;
	logic                low_total_epoch;
	logic [18:0]         low_total_r;
	logic [18:0]         low_total_g;
	logic [18:0]         low_total_b;

	logic                low_reduce_valid;
	logic [COARSE_W-1:0] low_reduce_x;
	logic [7:0]          low_reduce_y;
	logic                low_reduce_epoch;
	logic [ENERGY_W-1:0] low_reduce_r;
	logic [ENERGY_W-1:0] low_reduce_g;
	logic [ENERGY_W-1:0] low_reduce_b;

	logic                low_pack_valid;
	logic [COARSE_W-1:0] low_pack_x;
	logic [7:0]          low_pack_y;
	logic                low_pack_epoch;
	logic [ENERGY_W-1:0] low_pack_r;
	logic [ENERGY_W-1:0] low_pack_g;
	logic [ENERGY_W-1:0] low_pack_b;

	logic [7:0]          completed_rows [0:1];
	logic [11:0]         source_full_line_y;
	logic [11:0]         previous_frame_total_lines;
	wire  [11:0]         source_full_line_for_line          = reconstruction_frame_start_raw ?
	                                                          12'd0 :
	                                                          source_full_line_y;
	wire                 source_epoch_for_line              = reconstruction_frame_start_raw ?
	                                                          next_source_epoch :
	                                                          source_epoch;
	wire                 reconstruction_uses_previous_epoch =
	    (source_full_line_for_line < recon_delay);
	wire                 reconstruction_epoch               = reconstruction_uses_previous_epoch ?
	                                                          ~source_epoch_for_line :
	                                                          source_epoch_for_line;
	wire  [11:0]         reconstruction_line_for_line       = reconstruction_uses_previous_epoch ?
	                                                          previous_frame_total_lines +
	                                                          source_full_line_for_line -
	                                                          recon_delay :
	                                                          source_full_line_for_line -
	                                                          recon_delay;
	logic                tail_service_active;
	logic [COARSE_W-1:0] tail_service_x;
	logic [7:0]          tail_service_y;
	logic [7:0]          tail_service_limit_y;
	logic [7:0]          tail_service_height;
	logic                tail_service_epoch;
	logic [2:0]          tail_service_gap;
	logic [7:0]          tail_service_safe_limit_y_q;
	wire  [11:0]         tail_service_frame_reconstruction_line = previous_frame_total_lines -
	                                                              recon_delay;
	wire  [11:0]         tail_service_line_reconstruction_line  =
	    (source_full_line_y < recon_delay) ?
	    previous_frame_total_lines + source_full_line_y - recon_delay :
	    source_full_line_y - recon_delay;
	function automatic [7:0] first_reconstruction_row(
		input logic [11:0] line_y,
		input logic [1:0]  v_grid
	);
		logic [12:0] recon_sample_y;
		begin
			recon_sample_y           = vfb_halo_sample_y(line_y, v_grid);
			first_reconstruction_row = vfb_halo_coarse_y(recon_sample_y, v_grid) + 8'd1;
		end
	endfunction
	wire  [7:0]          tail_service_frame_first_live_y =
	    first_reconstruction_row(tail_service_frame_reconstruction_line, halo_v_grid);
	wire  [7:0]          tail_service_line_first_live_y  =
	    first_reconstruction_row(tail_service_line_reconstruction_line, halo_v_grid);
	logic [7:0]          tail_service_frame_first_live_y_q;
	logic [7:0]          tail_service_line_first_live_y_q;

	always_ff @(posedge clk_sys) begin
		tail_service_frame_first_live_y_q <= tail_service_frame_first_live_y;
		tail_service_line_first_live_y_q  <= tail_service_line_first_live_y;
	end

	// Previous-frame padding and live cells share the vertical filter input.
	// Leave VFB_HALO_RIGHT_PAD clocks between tail rows to finish the
	// horizontal filter's right edge.
	// After a partial raster, padding takes priority on a collision. The missing
	// cell affects the halo until later rows replace that history.
	wire                    tail_service_row_safe = tail_service_y < tail_service_safe_limit_y_q;
	wire                    tail_service_valid    = tail_service_active &&
	                                                (tail_service_gap == 3'd0) &&
	                                                tail_service_row_safe;
	wire                    blur_in_valid         = tail_service_valid || low_valid;
	wire [COARSE_W-1:0]     blur_in_x             = tail_service_valid ? tail_service_x : low_x;
	wire [7:0]              blur_in_y             = tail_service_valid ? tail_service_y : low_y;
	wire                    blur_in_epoch         = tail_service_valid ? tail_service_epoch
	                                                                   : low_epoch;
	wire [7:0]              blur_in_height        = tail_service_valid ? tail_service_height
	                                                                   : reduced_height;
	wire [ENERGY_RGB_W-1:0] blur_in_rgb           = tail_service_valid ? '0 : low_rgb;

	// Limit the cell level to 255. For Wide spreads, keep 3/8 of the excess above 96
	// and at least half the cell peak.
	function automatic logic [23:0] peak_rgb(input logic [23:0] a, b);
		for (int i = 0; i < 3; i++)
			peak_rgb[i*8 +: 8] = a[i*8 +: 8] > b[i*8 +: 8] ? a[i*8 +: 8] : b[i*8 +: 8];
	endfunction

	logic [23:0] row_peak, tail_peak, sample_peak, peak_q, previous_peak;
	logic [23:0] total_peak, reduce_peak;
	(* ramstyle = "M10K, no_rw_check" *) logic [23:0] peaks [0:MAX_COARSE_WIDTH-1];
	wire [23:0] row_peak_next = peak_rgb(row_peak, {source_r_q[7:0], source_g_q[7:0], source_b_q[7:0]});
	wire [23:0] cell_peak = acc_stage_phase == 0 ? peak_q : peak_rgb(peak_q, previous_peak);

	always_ff @(posedge clk_sys) begin
		if (reset || source_line_end || normal_group) row_peak <= '0;
		else if (source_active) row_peak <= row_peak_next;
		if (source_line_end) tail_peak <= row_peak;
		if (next_sample_valid)
			sample_peak <= tail_fill_active ? tail_peak : zero_fill_active ? 24'd0 : row_peak_next;
		if (sample_valid) begin
			peak_q <= sample_peak;
			previous_peak <= peaks[sample_x];
		end
		if (acc_stage_valid) begin
			peaks[acc_stage_x] <= cell_peak;
			total_peak <= cell_peak;
		end
		if (low_total_valid) reduce_peak <= total_peak;
	end

	function automatic [7:0] coarse_source_soft_knee(
		input logic [7:0] sum_boost
	);
		logic [7:0] soft_sum;
		logic [8:0] soft_delta;
		logic [10:0] soft_scaled;
		begin
			if (sum_boost <= 8'd96) begin
				soft_sum = sum_boost;
			end else begin
				soft_delta = {1'b0, sum_boost - 8'd96};
				soft_scaled =
					({2'd0, soft_delta} << 1) +
					{2'd0, soft_delta} + 11'd4;
				soft_sum = 8'd96 + soft_scaled[10:3];
			end
			coarse_source_soft_knee = soft_sum;
		end
	endfunction

	function automatic logic [ENERGY_W-1:0] shape_cell(
		input logic [ENERGY_W-1:0] level, input logic [7:0] peak, input logic [1:0] spread
	);
		logic [7:0] limited, soft_sum, lift;
		limited = level > 255 ? 8'hff : level[7:0];
		soft_sum = coarse_source_soft_knee(limited);
		lift = peak >> 1;
		shape_cell = {{(ENERGY_W-8){1'b0}}, spread == 0 ? limited : (lift > soft_sum ? lift : soft_sum)};
	endfunction


	function automatic [ENERGY_W-1:0] coarse_source_linear(
		input logic [18:0] total,
		input logic [1:0]  v_grid
	);
		logic [18:0] rounded_total;
		begin
			// On a 4:3 screen, pixel width to height is 4:9 at 720x240 and 8:9 at 720x480.
			// Halve the cell height in 240p to keep the halo footprint. Divide by half
			// the cell height to preserve the brightness of a uniform field.
			case (v_grid)
				GRID_V4: begin
					rounded_total        = total + 19'd1;
					coarse_source_linear = rounded_total[ENERGY_W:1];
				end
				GRID_V8: begin
					rounded_total        = total + 19'd2;
					coarse_source_linear = rounded_total[ENERGY_W+1:2];
				end
				default: begin
					rounded_total        = total + 19'd4;
					coarse_source_linear = rounded_total[ENERGY_W+2:3];
				end
			endcase
		end
	endfunction

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			hblank_d                    <= 1'b1;
			source_in_hblank_q          <= 1'b1;
			source_in_vblank_q          <= 1'b1;
			source_hblank_q             <= 1'b1;
			source_vblank_q             <= 1'b1;
			source_hblank_d             <= 1'b1;
			source_vblank_d             <= 1'b1;
			h_phase                     <= 4'd0;
			v_phase                     <= 4'd0;
			reduce_y                    <= 8'd0;
			reduced_height              <= 8'd0;
			source_epoch                <= 1'b0;
			coarse_x                    <=   '0;
			coarse_width                <= COARSE_W'(MAX_COARSE_WIDTH);
			h_sum_r                     <= 14'd0;
			h_sum_g                     <= 14'd0;
			h_sum_b                     <= 14'd0;
			zero_fill_active            <=  1'b0;
			zero_fill_x                 <=    '0;
			zero_fill_phase             <=  4'd0;
			zero_fill_y                 <=  8'd0;
			zero_fill_epoch             <=  1'b0;
			tail_fill_active            <=  1'b0;
			tail_fill_x                 <=    '0;
			tail_fill_phase             <=  4'd0;
			tail_fill_y                 <=  8'd0;
			tail_fill_epoch             <=  1'b0;
			tail_fill_r                 <= 15'd0;
			tail_fill_g                 <= 15'd0;
			tail_fill_b                 <= 15'd0;
			sample_valid                <=  1'b0;
			sample_x                    <=    '0;
			sample_phase                <=  4'd0;
			sample_y                    <=  8'd0;
			sample_epoch                <=  1'b0;
			sample_r                    <= 15'd0;
			sample_g                    <= 15'd0;
			sample_b                    <= 15'd0;
			acc_stage_valid             <=  1'b0;
			acc_stage_x                 <=    '0;
			acc_stage_phase             <=  4'd0;
			acc_stage_y                 <=  8'd0;
			acc_stage_epoch             <=  1'b0;
			acc_stage_r                 <= 15'd0;
			acc_stage_g                 <= 15'd0;
			acc_stage_b                 <= 15'd0;
			acc_stage_sum_r             <= 18'd0;
			acc_stage_sum_g             <= 18'd0;
			acc_stage_sum_b             <= 18'd0;
			low_valid                   <=  1'b0;
			low_x                       <=    '0;
			low_y                       <=  8'd0;
			low_epoch                   <=  1'b0;
			low_rgb                     <=    '0;
			low_total_valid             <=  1'b0;
			low_total_x                 <=    '0;
			low_total_y                 <=  8'd0;
			low_total_epoch             <=  1'b0;
			low_total_r                 <= 19'd0;
			low_total_g                 <= 19'd0;
			low_total_b                 <= 19'd0;
			low_reduce_valid            <=  1'b0;
			low_reduce_x                <=    '0;
			low_reduce_y                <=  8'd0;
			low_reduce_epoch            <=  1'b0;
			low_reduce_r                <=    '0;
			low_reduce_g                <=    '0;
			low_reduce_b                <=    '0;
			low_pack_valid              <=  1'b0;
			low_pack_x                  <=    '0;
			low_pack_y                  <=  8'd0;
			low_pack_epoch              <=  1'b0;
			low_pack_r                  <=    '0;
			low_pack_g                  <=    '0;
			low_pack_b                  <=    '0;
			tail_service_active         <=  1'b0;
			tail_service_x              <=    '0;
			tail_service_y              <=  8'd0;
			tail_service_limit_y        <=  8'd0;
			tail_service_height         <=  8'd0;
			tail_service_epoch          <=  1'b0;
			tail_service_gap            <=  3'd0;
			tail_service_safe_limit_y_q <= 8'(VFB_HALO_ROW_BANKS);
		end else begin
			low_total_valid  <= 1'b0;
			low_reduce_valid <= low_total_valid;
			low_pack_valid   <= low_reduce_valid;
			low_valid        <= low_pack_valid;
			sample_valid     <= next_sample_valid;
			acc_stage_valid  <= sample_valid;
			if (low_total_valid) begin
				low_reduce_x     <= low_total_x;
				low_reduce_y     <= low_total_y;
				low_reduce_epoch <= low_total_epoch;
				low_reduce_r     <= coarse_source_linear(low_total_r, halo_v_grid);
				low_reduce_g     <= coarse_source_linear(low_total_g, halo_v_grid);
				low_reduce_b     <= coarse_source_linear(low_total_b, halo_v_grid);
			end
			if (low_reduce_valid) begin
				low_pack_x     <= low_reduce_x;
				low_pack_y     <= low_reduce_y;
				low_pack_epoch <= low_reduce_epoch;
				low_pack_r     <= shape_cell(low_reduce_r, reduce_peak[16 +: 8], halo_spread_mode_q);
				low_pack_g     <= shape_cell(low_reduce_g, reduce_peak[8 +: 8], halo_spread_mode_q);
				low_pack_b     <= shape_cell(low_reduce_b, reduce_peak[0 +: 8], halo_spread_mode_q);
			end
			if (low_pack_valid) begin
				low_x     <= low_pack_x;
				low_y     <= low_pack_y;
				low_epoch <= low_pack_epoch;
				low_rgb   <= {low_pack_r, low_pack_g, low_pack_b};
			end
			if (next_sample_valid) begin
				sample_x     <= next_sample_x;
				sample_phase <= next_sample_phase;
				sample_y     <= next_sample_y;
				sample_epoch <= next_sample_epoch;
				sample_r     <= next_sample_r;
				sample_g     <= next_sample_g;
				sample_b     <= next_sample_b;
			end
			if (sample_valid) begin
				acc_stage_x     <= sample_x;
				acc_stage_phase <= sample_phase;
				acc_stage_y     <= sample_y;
				acc_stage_epoch <= sample_epoch;
				acc_stage_r     <= sample_r;
				acc_stage_g     <= sample_g;
				acc_stage_b     <= sample_b;
				acc_stage_sum_r <= vertical_acc_r[sample_x];
				acc_stage_sum_g <= vertical_acc_g[sample_x];
				acc_stage_sum_b <= vertical_acc_b[sample_x];
			end

			if (ce_pix) begin
				hblank_d           <= source_in_hblank_q;
				source_in_hblank_q <= VGA_HBLANK_IN;
				source_in_vblank_q <= VGA_VBLANK_IN;
				source_hblank_q    <= source_in_hblank_q;
				source_vblank_q    <= source_in_vblank_q;
				source_hblank_d    <= source_hblank_q;
				source_vblank_d    <= source_vblank_q;
			end

			if (tail_fill_active) tail_fill_active <= 1'b0;

			if (tail_service_valid) begin
				if (tail_service_x + 1'b1 >= coarse_width) begin
					tail_service_x <= '0;
					if (tail_service_y + 1'b1 >= tail_service_limit_y) begin
						tail_service_active <= 1'b0;
						tail_service_gap    <= 3'd0;
					end else begin
						tail_service_y   <= tail_service_y + 1'b1;
						tail_service_gap <= 3'(VFB_HALO_RIGHT_PAD);
					end
				end else begin
					tail_service_x <= tail_service_x + 1'b1;
				end
			end else if (tail_service_gap != 3'd0) begin
				tail_service_gap <= tail_service_gap - 1'b1;
			end

			if (source_frame_active_start) begin
				logic [7:0] tail_limit_y;

				tail_limit_y = reduced_height + 8'(VFB_HALO_BOTTOM_PAD);
				tail_service_safe_limit_y_q <= tail_service_frame_first_live_y_q +
				                               8'(VFB_HALO_ROW_BANKS);
				source_epoch                <= next_source_epoch;
				reduce_y                    <= 8'd0;
				zero_fill_active            <= 1'b0;
				tail_fill_active            <= 1'b0;
				tail_service_x              <=   '0;
				tail_service_y              <= completed_rows[source_epoch];
				tail_service_limit_y        <= tail_limit_y;
				tail_service_height         <= reduced_height;
				tail_service_epoch          <= source_epoch;
				tail_service_gap            <= 3'd0;
				tail_service_active         <= (coarse_width != 0) && (reduced_height != 8'd0) &&
				                               (completed_rows[source_epoch] < tail_limit_y);
			end else if (line_start && (v_phase != v_grid_phase_last)) begin
				// Advance the padding limit except on the last line of a cell row,
				// when live cells feed the vertical filter.
				tail_service_safe_limit_y_q <= tail_service_line_first_live_y_q +
				                               8'(VFB_HALO_ROW_BANKS);
			end

			if (source_frame_active_start) v_phase <= 4'd0;

			if (source_active) begin
				if (h_phase == h_grid_phase_last) begin
					h_phase  <= 4'd0;
					coarse_x <= coarse_x + 1'b1;
					h_sum_r  <= 14'd0;
					h_sum_g  <= 14'd0;
					h_sum_b  <= 14'd0;
				end else begin
					h_phase <= h_phase + 1'b1;
					h_sum_r <= h_sum_r + {4'd0, source_r_q};
					h_sum_g <= h_sum_g + {4'd0, source_g_q};
					h_sum_b <= h_sum_b + {4'd0, source_b_q};
				end
			end

			if (source_line_end) begin
				if (!source_vblank_q && (coarse_x != 0 || h_phase != 0)) begin
					coarse_width   <= coarse_x + COARSE_W'(h_phase != 0);
					reduced_height <= reduce_y + 8'd1;
				end
				if (!source_vblank_q && h_phase != 0) begin
					tail_fill_active <= 1'b1;
					tail_fill_x      <= coarse_x;
					tail_fill_phase  <= v_phase;
					tail_fill_y      <= reduce_y;
					tail_fill_epoch  <= source_epoch;
					tail_fill_r      <= {1'b0, h_sum_r};
					tail_fill_g      <= {1'b0, h_sum_g};
					tail_fill_b      <= {1'b0, h_sum_b};
				end
				h_phase  <=  4'd0;
				coarse_x <=    '0;
				h_sum_r  <= 14'd0;
				h_sum_g  <= 14'd0;
				h_sum_b  <= 14'd0;
				if (v_phase == v_grid_phase_last) begin
					v_phase  <= 4'd0;
					reduce_y <= reduce_y + 1'b1;
				end else begin
					v_phase <= v_phase + 1'b1;
				end

				// Add black rows during VBLANK so the halo fades below the
				// final visible line without lapping the 5-row reconstruction ring.
				if (source_vblank_q && coarse_width != 0 && (reduced_height != 8'd0) &&
				    (reduce_y < reduced_height + 8'(VFB_HALO_BOTTOM_PAD))) begin
					zero_fill_active <= 1'b1;
					zero_fill_x      <=   '0;
					zero_fill_phase  <= v_phase;
					zero_fill_y      <= reduce_y;
					zero_fill_epoch  <= source_epoch;
				end
			end

			if (ce_pix && zero_fill_active) begin
				if (zero_fill_x + 1'b1 >= coarse_width) begin
					zero_fill_active <= 1'b0;
					zero_fill_x      <=   '0;
				end else begin
					zero_fill_x <= zero_fill_x + 1'b1;
				end
			end

			if (acc_stage_valid) begin
				logic [18:0] total_r;
				logic [18:0] total_g;
				logic [18:0] total_b;
				total_r = {1'b0, acc_stage_sum_r} + {4'd0, acc_stage_r};
				total_g = {1'b0, acc_stage_sum_g} + {4'd0, acc_stage_g};
				total_b = {1'b0, acc_stage_sum_b} + {4'd0, acc_stage_b};

				if (acc_stage_phase == 4'd0) begin
					vertical_acc_r[acc_stage_x] <= {3'd0, acc_stage_r};
					vertical_acc_g[acc_stage_x] <= {3'd0, acc_stage_g};
					vertical_acc_b[acc_stage_x] <= {3'd0, acc_stage_b};
				end else if (acc_stage_phase == v_grid_phase_last) begin
					vertical_acc_r[acc_stage_x] <= 18'd0;
					vertical_acc_g[acc_stage_x] <= 18'd0;
					vertical_acc_b[acc_stage_x] <= 18'd0;
					low_total_valid             <=  1'b1;
					low_total_x                 <= acc_stage_x;
					low_total_y                 <= acc_stage_y;
					low_total_epoch             <= acc_stage_epoch;
					low_total_r                 <= total_r;
					low_total_g                 <= total_g;
					low_total_b                 <= total_b;
				end else begin
					vertical_acc_r[acc_stage_x] <= total_r[17:0];
					vertical_acc_g[acc_stage_x] <= total_g[17:0];
					vertical_acc_b[acc_stage_x] <= total_b[17:0];
				end
			end
		end
	end

	wire                    vertical_valid;
	wire                    vertical_safe;
	wire [COARSE_W-1:0]     vertical_x;
	wire [7:0]              vertical_y;
	wire [2:0]              vertical_bank;
	wire                    vertical_epoch;
	wire [ENERGY_RGB_W-1:0] vertical_rgb;

	vfb_halo_vertical #(
		.MAX_COARSE_WIDTH(MAX_COARSE_WIDTH),
		.COARSE_W(COARSE_W)
	) vertical (
		.clk_sys(clk_sys), .reset(reset), .spread_mode(halo_spread_mode_q),
		.in_valid(blur_in_valid), .in_x(blur_in_x), .in_y(blur_in_y), .in_height(blur_in_height),
		.in_epoch(blur_in_epoch), .in_rgb(blur_in_rgb),
		.out_valid(vertical_valid), .out_safe(vertical_safe),
		.out_x(vertical_x), .out_y(vertical_y), .out_bank(vertical_bank),
		.out_epoch(vertical_epoch), .out_rgb(vertical_rgb)
	);

	wire                horizontal_write_valid;
	wire                horizontal_write_row_complete;
	wire [COARSE_W-1:0] horizontal_write_x;
	wire [29:0]         horizontal_write_rgb;
	wire [2:0]          horizontal_write_bank;
	wire                horizontal_write_epoch;
	wire [7:0]          horizontal_write_y;

	vfb_halo_horizontal #(.COARSE_W(COARSE_W)) horizontal (
		.clk_sys(clk_sys), .reset(reset), .spread_mode(halo_spread_mode_q),
		.knee(halo_knee_threshold_q), .coarse_width(coarse_width),
		.in_valid(vertical_valid), .in_safe(vertical_safe),
		.in_x(vertical_x), .in_y(vertical_y), .in_bank(vertical_bank),
		.in_epoch(vertical_epoch), .in_rgb(vertical_rgb),
		.out_valid(horizontal_write_valid), .out_row_complete(horizontal_write_row_complete),
		.out_x(horizontal_write_x), .out_y(horizontal_write_y), .out_bank(horizontal_write_bank),
		.out_epoch(horizontal_write_epoch), .out_rgb(horizontal_write_rgb)
	);

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			completed_rows[0] <= 8'd0;
			completed_rows[1] <= 8'd0;
		end else begin
			if (source_frame_active_start)
				completed_rows[next_source_epoch] <= 8'd0;
			if (horizontal_write_valid && horizontal_write_row_complete)
				completed_rows[horizontal_write_epoch] <= horizontal_write_y + 8'd1;
		end
	end

	// Count total lines per frame (active and blanking) at stage 1, matching
	// the primary delay, so the first recon_delay lines wrap into the prior
	// frame. Line 0 uses the previous count. After reset a partial count can
	// suppress one row of halo until a complete frame supplies the line count.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			source_full_line_y         <= 12'd0;
			previous_frame_total_lines <= active_height_q;
		end else if (ce_pix) begin
			if (reconstruction_frame_start_raw) begin
				previous_frame_total_lines <= (source_full_line_y != 12'd0) ? source_full_line_y
				                                                            : active_height_q;
				source_full_line_y         <= 12'd1;
			end else if (line_start_raw) begin
				source_full_line_y <= source_full_line_y + 1'b1;
			end
		end
	end

	wire [47:0] reconstructed_rgb_q6;
	wire        reconstructed_valid;
	vfb_halo_bspline #(
		.MAX_COARSE_WIDTH(MAX_COARSE_WIDTH), .MAX_WIDTH(MAX_WIDTH), .H_DELAY(H_DELAY)
	) reconstruction (
		.clk_sys(clk_sys), .reset(reset), .ce_pix(ce_pix), .grid_8(halo_grid_8),
		.v_grid_mode(halo_v_grid),
		.wr_valid(horizontal_write_valid), .wr_epoch(horizontal_write_epoch),
		.wr_bank(horizontal_write_bank), .wr_x(horizontal_write_x), .wr_rgb(horizontal_write_rgb),
		.line_start(line_start_raw), .line_epoch(reconstruction_epoch),
		.line_y(reconstruction_line_for_line), .active_height(active_height_q),
		.rows_done_a(completed_rows[0]), .rows_done_b(completed_rows[1]),
		.coarse_width(coarse_width), .rgb_q6(reconstructed_rgb_q6), .valid(reconstructed_valid)
	);
	assign {HALO_R_OUT, HALO_G_OUT, HALO_B_OUT} = reconstructed_rgb_q6;
	assign HALO_VALID_OUT                       = reconstructed_valid;

endmodule

`default_nettype wire

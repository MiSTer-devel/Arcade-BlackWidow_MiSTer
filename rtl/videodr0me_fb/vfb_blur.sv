// ============================================================================
// Local 5x5 bloom blur (10-bit RGB101010).
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// RGB and vblank follow the two-line filter center. All outputs have
// VFB_BLUR_CE_DELAY pixel stages. active_x and hblank use only those stages.
// With half_v set, the vertical kernel is [1,6,1]/8 with the same center.
// ============================================================================

`default_nettype none

module vfb_blur (
	input  wire         clk_sys,
	input  wire         ce_pix,
	input  wire         reset,

	input  wire  [10:0] active_x_in,
	input  wire         hblank_in,
	input  wire         vblank_in,
	input  wire         enable,
	input  wire         half_v,
	input  wire  [29:0] rgb_in,

	output logic [10:0] active_x_out,
	output logic        hblank_out,
	output logic        vblank_out,
	output logic [29:0] rgb_out
);

	import vfb_layout_pkg::*;
	localparam int BLUR_LATENCY = VFB_BLUR_CE_DELAY - 1;

	logic [10:0]           active_x_d [1:BLUR_LATENCY+1];
	logic                  hblank_d [1:BLUR_LATENCY+1];
	logic [29:0]           rgb_in_d [1:2];
	logic [BLUR_LATENCY:0] center_blank_pipe;
	logic                  prev_hblank, prev_row_blank, two_rows_blank, center_blank;
	wire                   line_start = !hblank_in && prev_hblank;

	// Delay vblank by two scanlines and VFB_BLUR_CE_DELAY pixel enables to
	// match the filter center so the next pass clips to the visible aperture.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			{prev_hblank, prev_row_blank, two_rows_blank, center_blank} <= '1;
			center_blank_pipe                                           <= '1;
		end else if (ce_pix) begin
			prev_hblank <= hblank_in;
			if (line_start) begin
				prev_row_blank <= vblank_in;
				two_rows_blank <= prev_row_blank;
				center_blank   <= two_rows_blank;
			end
			center_blank_pipe <= {center_blank_pipe[BLUR_LATENCY-1:0],
			                      line_start ? two_rows_blank : center_blank};
		end
	end
	assign vblank_out = center_blank_pipe[BLUR_LATENCY];

	// Clearing the line buffers takes VFB_MAX_ACTIVE_WIDTH pixel enables.
	// This primes the X, blanking and RGB input registers while the filter is idle.
	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			active_x_d[1] <= active_x_in;
			hblank_d[1]   <= hblank_in;
			rgb_in_d[1]   <= (hblank_in || vblank_in) ? 30'd0 : rgb_in;
			rgb_in_d[2]   <= rgb_in_d[1];
			for (int i = 2; i <= BLUR_LATENCY + 1; i++) begin
				active_x_d[i] <= active_x_d[i-1];
				hblank_d[i]   <= hblank_d[i-1];
			end
		end
	end

	// Four RGB101010 line buffers supply the vertical filter taps.
	(* ramstyle = "M10K, no_rw_check" *) logic [29:0] lb_0 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [29:0] lb_1 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [29:0] lb_2 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [29:0] lb_3 [0:VFB_MAX_ACTIVE_WIDTH-1];

	logic        clearing;
	logic [10:0] clear_addr;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			clearing   <= 1;
			clear_addr <= 0;
		end else if (clearing && ce_pix) begin
			if (clear_addr < 11'(VFB_MAX_ACTIVE_WIDTH-1)) clear_addr <= clear_addr + 11'd1;
			else clearing <= 0;
		end
	end

	logic [29:0] lb_0_ram, lb_1_ram, lb_2_ram, lb_3_ram;
	logic [29:0] lb_0_out, lb_1_out, lb_2_out, lb_3_out;
	logic [29:0] v_center_q;
	logic [12:0] v_outer_sum_q [0:2];
	logic [11:0] v_inner_sum_q [0:2];
	logic [12:0] v_narrow_sum_q [0:2];

	// Keep blanked line-buffer samples at zero.
	assign lb_0_out = hblank_d[2] ? 30'd0 : lb_0_ram;
	assign lb_1_out = hblank_d[2] ? 30'd0 : lb_1_ram;
	assign lb_2_out = hblank_d[2] ? 30'd0 : lb_2_ram;
	assign lb_3_out = hblank_d[2] ? 30'd0 : lb_3_ram;

	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			lb_0_ram <= clearing ? 30'd0 : lb_0[active_x_d[1]];
			lb_1_ram <= clearing ? 30'd0 : lb_1[active_x_d[1]];
			lb_2_ram <= clearing ? 30'd0 : lb_2[active_x_d[1]];
			lb_3_ram <= clearing ? 30'd0 : lb_3[active_x_d[1]];

			if (!hblank_d[2] || clearing) begin
				lb_0[clearing ? clear_addr : active_x_d[2]] <= clearing ? 30'd0 : rgb_in_d[2];
				lb_1[clearing ? clear_addr : active_x_d[2]] <= clearing ? 30'd0 : lb_0_out;
				lb_2[clearing ? clear_addr : active_x_d[2]] <= clearing ? 30'd0 : lb_1_out;
				lb_3[clearing ? clear_addr : active_x_d[2]] <= clearing ? 30'd0 : lb_2_out;
			end

			// Both vertical kernels share the inner sum b+c+d and the two-line center c.
			// The 240p kernel halves vertical sigma while preserving unity gain.
			v_center_q <= lb_1_out;
			for (int lane = 0; lane < 3; lane++) begin
				logic [9:0] a, b, c, d, e;

				a = rgb_in_d[2][lane*10 +: 10];
				b = lb_0_out[lane*10 +: 10];
				c = lb_1_out[lane*10 +: 10];
				d = lb_2_out[lane*10 +: 10];
				e = lb_3_out[lane*10 +: 10];

				v_outer_sum_q[lane]  <= 13'(a) + 13'(e) + (13'(c) << 1) + 13'd8;
				v_inner_sum_q[lane]  <= 12'(b) + 12'(c) + 12'(d);
				v_narrow_sum_q[lane] <= (13'(c) << 2) + 13'(c) + 13'd4;
			end
		end
	end

	logic [29:0] v_blur;
	logic [29:0] h_shift [0:3];
	logic [12:0] h_outer_sum_q [0:2];
	logic [11:0] h_inner_sum_q [0:2];
	// The horizontal blur enable is delayed by one pixel to match the registered
	// partial sums of five weighted RGB samples. When the vertical filter changes,
	// the horizontal taps briefly hold samples from both settings.
	logic h_enable_q;

	always_ff @(posedge clk_sys) begin
		if (ce_pix && !clearing) begin
			if (enable) begin
				for (int lane = 0; lane < 3; lane++) begin
					logic [13:0] weighted;
					logic [12:0] narrow;

					// Rounded numerators peak at 16376 for five taps and 8188 for three.
					weighted = {1'b0, v_outer_sum_q[lane]} + {v_inner_sum_q[lane], 2'b00};
					narrow   = v_narrow_sum_q[lane] + {1'b0, v_inner_sum_q[lane]};
					v_blur[lane*10 +: 10] <= half_v ? narrow[12:3] : weighted[13:4];
				end
			end else begin
				v_blur <= v_center_q;
			end

			h_shift[0] <= v_blur;
			h_shift[1] <= h_shift[0];
			h_shift[2] <= h_shift[1];
			h_shift[3] <= h_shift[2];

			h_enable_q <= enable;
			for (int lane = 0; lane < 3; lane++) begin
				logic [9:0]  a, b, c, d, e;
				logic [13:0] weighted;

				a = v_blur[lane*10 +: 10];
				b = h_shift[0][lane*10 +: 10];
				c = h_shift[1][lane*10 +: 10];
				d = h_shift[2][lane*10 +: 10];
				e = h_shift[3][lane*10 +: 10];

				// a + 4b + 6c + 4d + e + 8 = (a + e + 2c + 8) + 4(b + c + d).
				h_outer_sum_q[lane] <= 13'(a) + 13'(e) + (13'(c) << 1) + 13'd8;
				h_inner_sum_q[lane] <= 12'(b) + 12'(c) + 12'(d);

				// The bypass center advances one tap with the registered sums.
				weighted = 14'(h_outer_sum_q[lane]) + {h_inner_sum_q[lane], 2'b00};
				rgb_out[lane*10 +: 10] <= h_enable_q ? weighted[13:4] : h_shift[2][lane*10 +: 10];
			end
		end
	end

	assign active_x_out = active_x_d[BLUR_LATENCY+1];
	assign hblank_out   = hblank_d[BLUR_LATENCY+1];

endmodule
`default_nettype wire

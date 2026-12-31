// ============================================================================
// Bloom excitation from the Atari DAC output.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Three pixel enables cover curve lookup, a delay register and gain.
// ============================================================================

`default_nettype none

module vfb_bloom_source (
	input  wire         clk_sys,
	input  wire         ce_pix,
	input wire [23:0] rgb_in,
	input  wire  [1:0]  bloom_exp,
	input  wire  [9:0]  bloom_curve_gain,
	output logic [29:0] bloom_rgb
);
	import vfb_layout_pkg::*;
	import vfb_curve_pkg::*;

	(* romstyle = "M10K" *) logic [9:0] seed_rom_r [0:1023];
	(* romstyle = "M10K" *) logic [9:0] seed_rom_g [0:1023];
	(* romstyle = "M10K" *) logic [9:0] seed_rom_b [0:1023];

	initial begin
		for (int i = 0; i < 1024; i++) begin
			logic [9:0] val;
			val           = bloom(i);
			seed_rom_r[i] = val;
			seed_rom_g[i] = val;
			seed_rom_b[i] = val;
		end
	end

	logic [9:0] seed_r_q, seed_g_q, seed_b_q;
	logic [9:0] seed_r_d, seed_g_d, seed_b_d;

	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			seed_r_q <= seed_rom_r[{bloom_exp, rgb_in[23:16]}];
			seed_g_q <= seed_rom_g[{bloom_exp, rgb_in[15:8]}];
			seed_b_q <= seed_rom_b[{bloom_exp, rgb_in[7:0]}];

			seed_r_d <= seed_r_q;
			seed_g_d <= seed_g_q;
			seed_b_d <= seed_b_q;

			bloom_rgb[29:20] <= vfb_apply_curve_gain_10(seed_r_d, bloom_curve_gain);
			bloom_rgb[19:10] <= vfb_apply_curve_gain_10(seed_g_d, bloom_curve_gain);
			bloom_rgb[9:0]   <= vfb_apply_curve_gain_10(seed_b_d, bloom_curve_gain);
		end
	end
endmodule

`default_nettype wire

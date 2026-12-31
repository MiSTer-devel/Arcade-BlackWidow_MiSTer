// ============================================================================
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================
`default_nettype none

// Expand the post-decay Atari display word on either side of the line delay.
// Both paths use the same four pixel enables.
module vfb_atari_dac (
	input  wire         clk_sys, ce_pix,
	input  wire [14:0]  pixel,
	output logic [23:0] rgb
);
	logic [11:0] pipe [0:2];
	wire [8:0] final_int = pipe[2][8:0];
	wire [2:0] pixel_rgb = pipe[2][11:9];
	localparam logic [7:0] OVERFLOW_MAIN_CEIL = 8'd232;
	localparam logic [8:0] OVERFLOW_SPILL_BASE = 9'd232;
	localparam logic [8:0] OVERFLOW_SPILL_CAP = 9'd64;

	logic [8:0] overflow_rest;
	logic [8:0] spill_half_raw;
	logic [7:0] spill_full;
	logic [7:0] spill_half;
	logic [7:0] out_r_int;
	logic [7:0] out_g_int;
	logic [7:0] out_b_int;

	assign overflow_rest =
		final_int[8] ? (final_int - OVERFLOW_SPILL_BASE) : 9'd0;
	assign spill_half_raw = overflow_rest >> 1;
	assign spill_full =
		(overflow_rest > OVERFLOW_SPILL_CAP)
			? 8'd64 : overflow_rest[7:0];
	assign spill_half =
		(spill_half_raw > OVERFLOW_SPILL_CAP)
			? 8'd64 : spill_half_raw[7:0];

	always_comb begin
		out_r_int = 8'd0;
		out_g_int = 8'd0;
		out_b_int = 8'd0;

		if (!final_int[8]) begin
			out_r_int = pixel_rgb[2] ? final_int[7:0] : 8'd0;
			out_g_int = pixel_rgb[1] ? final_int[7:0] : 8'd0;
			out_b_int = pixel_rgb[0] ? final_int[7:0] : 8'd0;
		end else begin
			unique case (pixel_rgb)
				3'b001: begin
					out_r_int = spill_half;
					out_g_int = spill_half;
					out_b_int = OVERFLOW_MAIN_CEIL;
				end
				3'b010: begin
					out_r_int = spill_half;
					out_g_int = OVERFLOW_MAIN_CEIL;
					out_b_int = spill_half;
				end
				3'b011: begin
					out_r_int = spill_full;
					out_g_int = OVERFLOW_MAIN_CEIL;
					out_b_int = OVERFLOW_MAIN_CEIL;
				end
				3'b100: begin
					out_r_int = OVERFLOW_MAIN_CEIL;
					out_g_int = spill_half;
					out_b_int = spill_half;
				end
				3'b101: begin
					out_r_int = OVERFLOW_MAIN_CEIL;
					out_g_int = spill_full;
					out_b_int = OVERFLOW_MAIN_CEIL;
				end
				3'b110: begin
					out_r_int = OVERFLOW_MAIN_CEIL;
					out_g_int = OVERFLOW_MAIN_CEIL;
					out_b_int = spill_full;
				end
				3'b111: begin
					out_r_int = 8'd255;
					out_g_int = 8'd255;
					out_b_int = 8'd255;
				end
				default: begin
					out_r_int = 8'd0;
					out_g_int = 8'd0;
					out_b_int = 8'd0;
				end
			endcase
		end
	end
	always_ff @(posedge clk_sys) if (ce_pix) begin
		pipe[0] <= pixel[11:0];
		pipe[1] <= pipe[0];
		pipe[2] <= pipe[1];
		rgb <= {out_r_int, out_g_int, out_b_int};
	end
endmodule

`default_nettype wire

// ============================================================================
// Atari Black Widow and Gravitar POKEY output networks
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

// On Gravitar, C/D3 ($6000) feeds R51, C34, C33 and R49. B3 ($6800)
// feeds R47, C30, D5 and R46. The SP-206 schematic (sheet 5A) specifies
// 1 nF for C28, unlike MAME's 1 pF. With R44 (1 MOhm), C28 adds a second
// low-pass pole near 159 Hz to the B3 path.
// Atari's Black Widow retrofit TM-232 removes C34 and C28, changes C27
// to 100 pF and R46 to 22 kOhm. Lunar Battle uses the Gravitar circuit
// pending confirmation of the prototype component values.

`default_nettype none

module bwidow_audio (
	input  wire        clk,
	input  wire        reset,
	input  wire        enable,
	input  wire        gravitar,
	input  wire        filter_off,
	input  wire  [7:0] pokey_a,
	input  wire  [7:0] pokey_b,
	output wire [15:0] pcm
);
	wire [7:0] raw = {1'b0, pokey_a[7:1]} + {1'b0, pokey_b[7:1]};
	logic [2:0] phase;
	logic signed [31:0] cap [0:4];
	logic signed [17:0] x, y, a_in, b_in, path_a, path_b;
	logic signed [17:0] factor, delta;
	logic signed [35:0] partial;
	logic signed [15:0] filtered;

	// One multiplier handles both paths in eight 12.096 MHz clocks per POKEY sample.
	// Samples have 8 fractional bits and capacitor states have 22. At dt = 1/(1.512 MHz)
	// each pole uses round(2^24 * (1 - exp(-dt/RC))).
	always_comb begin
		x      = '0;
		y      = '0;
		factor = '0;
		case (phase)
			0: begin
				x      = $signed({2'd0, pokey_a, 8'd0});
				y      = 18'((cap[0] + 8192) >>> 14);
				factor = 18'sd50361;
			end
			1: begin x = a_in;   y = 18'((cap[1] + 8192) >>> 14); factor = 18'sd12927; end
			2: begin x = b_in;   y = 18'((cap[2] + 8192) >>> 14); factor = 18'sd504; end
			3: begin
				x      = path_b;
				y      = 18'((cap[3] + 8192) >>> 14);
				factor = gravitar ? 18'sd11092 : 18'sd110594;
			end
			4: begin x = path_b; y = 18'((cap[4] + 8192) >>> 14); factor = 18'sd11092; end
			// R52/R49 = 1. B3 gain is 3.9 on Gravitar and 39/22 on Black Widow.
			// Use 27 and 48 output counts per C/D3 step respectively for mix headroom.
			5: begin x = path_a; factor = gravitar ? 18'sd27648 : 18'sd49152; end
			6: begin x = path_b; factor = gravitar ? 18'sd107827 : 18'sd87133; end
			default: ;
		endcase
		delta = x - y;
	end
	wire signed [35:0] product = delta * factor;
	wire signed [31:0] change  = 32'((product + 36'sd512) >>> 10);
	wire signed [35:0] mix     = partial + product + 36'sd131072;

	always_ff @(posedge clk) begin
		if (reset) begin
			phase <= '0;
			for (int k = 0; k < 5; k++) cap[k] <= '0;
			a_in <= '0;
			b_in <= '0;
			path_a <= '0;
			path_b <= '0;
			partial <= '0;
			filtered <= '0;
		end else if (enable) begin
			phase <= phase + 1'd1;
			case (phase)
				0: begin
					cap[0] <= cap[0] + change;
					a_in   <= gravitar ? y : x;
					b_in   <= $signed({2'd0, pokey_b, 8'd0});
				end
				1: begin cap[1] <= cap[1] + change; path_a <= delta; end
				2: begin cap[2] <= cap[2] + change; path_b <= delta; end
				3: begin cap[3] <= cap[3] + change; path_b <= y; end
				4: begin cap[4] <= cap[4] + change; if (gravitar) path_b <= y; end
				5: partial  <= product;
				6: filtered <= mix[33:18];
				default: ;
			endcase
		end
	end

	// Off selects the original unsigned mix while the filters keep tracking both POKEYs.
	assign pcm = filter_off ? {raw, raw} : {~filtered[15], filtered[14:0]};
endmodule

`default_nettype wire

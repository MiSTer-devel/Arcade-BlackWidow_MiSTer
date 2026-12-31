// ============================================================================
// Constant functions for building display curves at elaboration.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

package vfb_curve_pkg;

	function automatic [255:0] ipow(input integer x, n);
		begin
			ipow = 256'(x) ** n;
		end
	endfunction

	// Round (a/b)*(x/y)^(m/n) to nearest, with ties up. For ROM construction only.
	// The result is at least k when (2*a)^n*x^m >= ((2*k-1)*b)^n*y^m.
	function automatic [15:0] curve(input integer a, b, x, y, m, n, bits);
		logic   [255:0] scale, threshold;
		integer         k, result;
		begin
			threshold = ipow(2 * a, n) * ipow(x, m);
			scale     = ipow(y, m);
			result    = 0;
			for (int bitpos = bits - 1; bitpos >= 0; bitpos = bitpos - 1) begin
				k = result | (1 << bitpos);
				if (ipow((2 * k - 1) * b, n) * scale <= threshold) result = k;
			end
			curve = result[15:0];
		end
	endfunction

	localparam int GUN_EXP_SQUARE = 2 * 4;

	function automatic logic [9:0] gun_curve(
		input logic [7:0] idx,
		input integer     exponent_quarters
	);
		integer level;
		level = int'(idx);
		gun_curve = 10'(curve(255, 1, level, 255, exponent_quarters, 4, 10));
	endfunction

	// round(255 * (level / 255)^exp) indexed by exponent and DAC output.
	//   bloom_exp = 2'd0 -> exp = 2.50 (default)
	//   bloom_exp = 2'd1 -> exp = 2.25
	//   bloom_exp = 2'd2 -> exp = 2.00
	//   bloom_exp = 2'd3 -> exp = 1.50
	function automatic [9:0] bloom(input integer i);
		integer m;
		begin
			case (i >> 8)
				0:       m = 10;
				1:       m =  9;
				2:       m = GUN_EXP_SQUARE;
				default: m = 6;
			endcase
			bloom = gun_curve(i[7:0], m);
		end
	endfunction
endpackage

`default_nettype wire

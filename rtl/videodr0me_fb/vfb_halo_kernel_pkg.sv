// ============================================================================
// Symmetric eight-tap halo kernels. Each half sums to 64 before mirroring.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

package vfb_halo_kernel_pkg;
	localparam integer ENERGY_W          = 15;
	localparam integer ENERGY_RGB_W      = 3 * ENERGY_W;
	localparam integer ENERGY_HISTORY_W  = 7 * ENERGY_RGB_W;
	localparam integer ENERGY_PAIR_W     = ENERGY_W + 1;
	localparam integer ENERGY_PAIR_RGB_W = 3 * ENERGY_PAIR_W;
	// Each symmetric eight-tap kernel sums to 128.
	localparam integer                  SPREAD_SHIFT = 7;
	localparam integer                  SPREAD_SUM_W = ENERGY_W + SPREAD_SHIFT;
	localparam logic [SPREAD_SUM_W-1:0] SPREAD_ROUND = 1 << (SPREAD_SHIFT - 1);

	function automatic [ENERGY_RGB_W-1:0] mask_rgb(
		input logic [ENERGY_RGB_W-1:0] rgb,
		input logic                    valid
	);
		begin
			mask_rgb = valid ? rgb : '0;
		end
	endfunction

	function automatic [ENERGY_PAIR_W-1:0] pair_energy(
		input logic [ENERGY_W-1:0] left,
		input logic [ENERGY_W-1:0] right
	);
		begin
			pair_energy = {1'b0, left} + {1'b0, right};
		end
	endfunction

	function automatic [ENERGY_PAIR_RGB_W-1:0] pair_rgb(
		input logic [ENERGY_RGB_W-1:0] left,
		input logic [ENERGY_RGB_W-1:0] right
	);
		for (int c = 0; c < 3; c++) begin
			pair_rgb[c*ENERGY_PAIR_W +: ENERGY_PAIR_W] = pair_energy(left[c*ENERGY_W +: ENERGY_W],
			                                                         right[c*ENERGY_W +: ENERGY_W]);
		end
	endfunction

	// Pair weights from the outer taps to the center, in mode order.
	// (15, 16, 16, 17), (4, 12, 20, 28), (8, 12, 16, 28), (12, 14, 16, 22).
	function automatic [SPREAD_SUM_W-1:0] spread8_edge(
		input logic [ENERGY_PAIR_W-1:0] pair,
		input logic [1:0]               spread_mode
	);
		logic [SPREAD_SUM_W-1:0] pair_ext;
		begin
			pair_ext = {{(SPREAD_SUM_W-ENERGY_PAIR_W){1'b0}}, pair};
			case (spread_mode)
				2'd0:    spread8_edge = (pair_ext << 4) - pair_ext;
				2'd1:    spread8_edge = pair_ext << 2;
				2'd2:    spread8_edge = pair_ext << 3;
				default: spread8_edge = (pair_ext << 3) + (pair_ext << 2);
			endcase
		end
	endfunction

	function automatic [SPREAD_SUM_W-1:0] spread8_near(
		input logic [ENERGY_PAIR_W-1:0] pair,
		input logic [1:0]               spread_mode
	);
		logic [SPREAD_SUM_W-1:0] pair_ext;
		begin
			pair_ext = {{(SPREAD_SUM_W-ENERGY_PAIR_W){1'b0}}, pair};
			case (spread_mode)
				2'd0:       spread8_near = pair_ext << 4;
				2'd1, 2'd2: spread8_near = (pair_ext << 3) + (pair_ext << 2);
				default:    spread8_near = (pair_ext << 4) - (pair_ext << 1);
			endcase
		end
	endfunction

	function automatic [SPREAD_SUM_W-1:0] spread_sum3(
		input logic [SPREAD_SUM_W-1:0] a, b, c
	);
		// Reduce three shifted terms to one carry-propagating addition.
		spread_sum3 = (a ^ b ^ c) + (((a & b) | (a & c) | (b & c)) << 1);
	endfunction

	function automatic [SPREAD_SUM_W-1:0] spread8_mid(
		input logic [ENERGY_PAIR_W-1:0] pair,
		input logic [1:0]               spread_mode
	);
		logic [SPREAD_SUM_W-1:0] pair_ext;
		begin
			pair_ext = {{(SPREAD_SUM_W-ENERGY_PAIR_W){1'b0}}, pair};
			case (spread_mode)
				2'd0:    spread8_mid = pair_ext << 4;
				2'd1:    spread8_mid = (pair_ext << 4) + (pair_ext << 2);
				2'd2:    spread8_mid = pair_ext << 4;
				default: spread8_mid = pair_ext << 4;
			endcase
		end
	endfunction

	function automatic [SPREAD_SUM_W-1:0] spread8_center(
		input logic [ENERGY_PAIR_W-1:0] pair,
		input logic [1:0]               spread_mode
	);
		logic [SPREAD_SUM_W-1:0] pair_ext;
		begin
			pair_ext = {{(SPREAD_SUM_W-ENERGY_PAIR_W){1'b0}}, pair};
			case (spread_mode)
				2'd0:       spread8_center = (pair_ext << 4) + pair_ext;
				2'd1, 2'd2: spread8_center = (pair_ext << 5) - (pair_ext << 2);
				default:    spread8_center = spread_sum3(pair_ext << 4, pair_ext << 2, pair_ext << 1);
			endcase
		end
	endfunction
endpackage
`default_nettype wire

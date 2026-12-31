// ============================================================================
// Four-tap halo reconstruction with the B=1.50, C=-0.25 Mitchell-Netravali kernel.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Five rows per epoch retain four contributing rows and the row being written.
// The first Q10.6 sample is valid H_DELAY pixel enables after the edge
// that samples line_start.
// ============================================================================

`default_nettype none

module vfb_halo_bspline #(
	parameter integer MAX_COARSE_WIDTH = vfb_layout_pkg::VFB_MAX_COARSE_WIDTH,
	parameter integer MAX_WIDTH        = vfb_layout_pkg::VFB_MAX_ACTIVE_WIDTH,
	parameter integer H_DELAY          = vfb_layout_pkg::VFB_RECON_H_DELAY,
	parameter integer ADDR_W           = $clog2(MAX_COARSE_WIDTH +
	                                            vfb_layout_pkg::VFB_HALO_RIGHT_PAD + 1)
) (
	input  wire               clk_sys, reset, ce_pix, grid_8,
	input  wire  [1:0]        v_grid_mode,
	input  wire               wr_valid, wr_epoch,
	input  wire  [2:0]        wr_bank,
	input  wire  [ADDR_W-1:0] wr_x,
	input  wire  [29:0]       wr_rgb,
	input  wire               line_start, line_epoch,
	input  wire  [11:0]       line_y, active_height,
	input  wire  [7:0]        rows_done_a, rows_done_b,
	input  wire  [ADDR_W-1:0] coarse_width,
	output logic [47:0]       rgb_q6,
	output logic              valid
);
	import vfb_layout_pkg::*;

	// At B=1.50, C=-0.25 the cubic terms cancel, leaving four quadratic weights.
	// Even and odd taps each sum to 2048 in Q12, averaging alternating grid cells
	// equally at every phase. Sample at pixel centers in units of 1/32 of a cell.
	function automatic logic [47:0] fixed_weights(input int pitch, phase);
		int a, b;
		begin
			a             = (2 * phase + 1) * (16 / pitch);
			b             = 32 - a;
			fixed_weights = {12'(a*a), 12'(2048 - b*b), 12'(2048 - a*a), 12'(b*b)};
		end
	endfunction

	function automatic logic [36*48-1:0] make_weights();
		make_weights = '0;
		for (int i = 0; i < 16; i++) make_weights[i*48 +: 48] = fixed_weights(16, i);
		for (int i = 0; i < 8; i++) make_weights[(16+i)*48 +: 48] = fixed_weights(8, i);
		for (int i = 0; i < 4; i++) make_weights[(32+i)*48 +: 48] = fixed_weights(4, i);
	endfunction
	localparam logic [36*48-1:0] WEIGHTS = make_weights();

	function automatic logic [47:0] bspline_weights(input logic [3:0] phase, input logic grid);
		bspline_weights = WEIGHTS[{grid, phase}*48 +: 48];
	endfunction

	// Vertical weights add a 4-line table (t=(phase+0.5)/4) for 240p Grid 8.
	// Evaluated once per scanline; horizontal lookup remains 16/8 only.
	function automatic [47:0] bspline_v_weights(
		input logic [3:0] phase, input logic [1:0] v_grid
	);
		if (v_grid == GRID_V4) bspline_v_weights = WEIGHTS[(32+phase[1:0])*48 +: 48];
		else bspline_v_weights = bspline_weights(phase, v_grid == GRID_V8);
	endfunction

	logic  [ADDR_W-1:0] rd_addr;
	logic  [29:0]       ram_q [0:1][0:VFB_HALO_ROW_BANKS-1];
	genvar              e, b;
	generate
		for (e = 0; e < 2; e = e + 1) begin : epoch
			for (b = 0; b < VFB_HALO_ROW_BANKS; b = b + 1) begin : bank
				vfb_halo_bspline_row #(
					.DEPTH (MAX_COARSE_WIDTH + VFB_HALO_RIGHT_PAD),
					.ADDR_W(ADDR_W)
				) row_memory (
					.clk(clk_sys), .rd_enable(ce_pix), .rd_address(rd_addr), .rd_data(ram_q[e][b]),
					.wr_enable(wr_valid && wr_epoch == 1'(e) && wr_bank == 3'(b)),
					.wr_address(wr_x), .wr_data(wr_rgb)
				);
			end
		end
	endgenerate

	localparam integer H_STAGES    = 5;
	localparam integer READ_STAGES = 8;
	logic [11:0]       age;
	logic              running;
	logic              line_ready_q, tap_rows_ready_q, line_visible_q, epoch_q;
	logic [7:0]        rows_done_q;
	(* dont_retime *)
	logic [7:0]        tap_y_q [0:3];
	logic [2:0]        banks_q [0:3];
	logic [3:0]        rows_valid_q;
	logic [47:0]       vertical_weights_q;
	logic [12:0]       sample_y_q;
	wire  [12:0]       sample_y = vfb_halo_sample_y(line_y, v_grid_mode);
	wire  [7:0]        coarse_y = vfb_halo_coarse_y(sample_y_q, v_grid_mode);
	wire  [3:0]        v_phase  = (v_grid_mode == GRID_V4) ? {2'b00, sample_y_q[1:0]} :
	                              (v_grid_mode == GRID_V8) ? {1'b0, sample_y_q[2:0]} :
	                                  sample_y_q[3:0];
	// Fill the four-column window over three cell intervals before the first output.
	wire [11:0]       fetch_lead  = grid_8 ? 12'(3*8) : 12'(3*16);
	wire [11:0]       first_fetch = 12'(H_DELAY-H_STAGES-READ_STAGES) - fetch_lead;
	wire [11:0]       fetch_delta = age - first_fetch;
	wire              fetch       = running &&
	                                age >= first_fetch &&
	                                (grid_8 ? fetch_delta[2:0] == 3'd0 : fetch_delta[3:0] == 4'd0);
	wire [ADDR_W-1:0] column      = (grid_8 ? ADDR_W'(fetch_delta[11:3])
	                                        : ADDR_W'(fetch_delta[11:4])) +
	                                ADDR_W'(VFB_RECON_FIRST_COL);
	// Prefetch may start the next line before the previous horizontal tail ends.
	wire         horizontal_start = running && age == 12'(H_DELAY-H_STAGES);
	logic [11:0] next_pixel_x;
	logic        horizontal_visible_q;
	wire  [11:0] pixel_x     = horizontal_start ? 12'd0 : next_pixel_x;
	wire  [3:0]  h_phase     = grid_8 ? {1'b0, pixel_x[2:0]} : pixel_x[3:0];
	wire         pixel_valid = (horizontal_start ? (line_visible_q && (|rows_valid_q))
	                                             : horizontal_visible_q) &&
	                           pixel_x < 12'(MAX_WIDTH);
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			next_pixel_x         <= 12'(MAX_WIDTH);
			horizontal_visible_q <= 1'b0;
		end else if (ce_pix) begin
			if (horizontal_start) begin
				next_pixel_x         <= 12'd1;
				horizontal_visible_q <= line_visible_q && (|rows_valid_q);
			end else if (next_pixel_x < 12'(MAX_WIDTH)) begin
				next_pixel_x <= next_pixel_x + 1'b1;
			end
		end
	end

	logic [2:0]  read_phase;
	logic        column_valid_q;
	logic [9:0]  vertical_sample [0:2];
	logic [11:0] vertical_weight;
	logic [21:0] vertical_product [0:2];
	logic [21:0] vertical_acc [0:2];
	logic [15:0] window [0:3][0:2];
	logic [47:0] vertical_result;
	logic [29:0] selected_row [0:3];
	always_comb begin
		for (int k = 0; k < 4; k = k + 1)
			selected_row[k] = (column_valid_q && rows_valid_q[k]) ? ram_q[epoch_q][banks_q[k]]
			                                                      : 30'd0;
		for (int c = 0; c < 3; c = c + 1)
			vertical_result[c*16 +: 16] = 16'((vertical_acc[c] + vertical_product[c] +
			                                   22'd32) >> 6);
	end

	// Three products are reused over four coarse rows. A new column is needed
	// only once per eight or sixteen pixel enables, even at full pixel rate.
	always_ff @(posedge clk_sys) begin
		if (ce_pix)
			for (int c = 0; c < 3; c = c + 1)
				vertical_product[c] <= vertical_sample[c] * vertical_weight;
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			age                <= 0;
			running            <= 0;
			line_ready_q       <= 0;
			tap_rows_ready_q   <= 0;
			line_visible_q     <= 0;
			epoch_q            <= 0;
			rows_done_q        <= 0;
			rows_valid_q       <= 0;
			sample_y_q         <= 0;
			vertical_weights_q <= 0;
			rd_addr            <= 0;
			read_phase         <= 0;
			column_valid_q     <= 0;
			vertical_weight    <= 0;
			for (int k = 0; k < 4; k = k + 1) begin
				banks_q[k] <= 0;
				for (int c = 0; c < 3; c = c + 1) window[k][c] <= 0;
			end
			for (int c = 0; c < 3; c = c + 1) begin
				vertical_sample[c] <= 0;
				vertical_acc[c]    <= 0;
			end
		end else if (ce_pix) begin
			line_ready_q     <= line_start;
			tap_rows_ready_q <= line_ready_q && !line_start;
			if (line_start) begin
				age            <= 0;
				running        <= 1;
				epoch_q        <= line_epoch;
				sample_y_q     <= sample_y;
				rows_done_q    <= line_epoch ? rows_done_b : rows_done_a;
				line_visible_q <= line_y >= 12'(VFB_HALO_LOCAL_LINES) &&
				                  line_y < active_height + 12'(VFB_HALO_LOCAL_LINES);
				rows_valid_q   <= 0;
				read_phase     <= 0;
			end else begin
				if (running) begin
					if (age == 12'(MAX_WIDTH + H_DELAY - 1)) running <= 0;
					else age <= age + 1'b1;
				end
				if (line_ready_q) begin
					vertical_weights_q <= bspline_v_weights(v_phase, v_grid_mode);
					// Capture the four coarse tap row numbers before decoding their banks.
					for (int k = 0; k < 4; k = k + 1) tap_y_q[k] <= coarse_y + 8'(k + 1);
				end
				if (tap_rows_ready_q) begin
					for (int k = 0; k < 4; k = k + 1) begin
						banks_q[k]      <= vfb_layout_pkg::vfb_halo_row_bank(tap_y_q[k]);
						rows_valid_q[k] <= tap_y_q[k] >= 8'(VFB_RECON_FIRST_ROW) &&
						                   tap_y_q[k] < rows_done_q &&
						                   rows_done_q - tap_y_q[k] <= 8'(VFB_HALO_ROW_BANKS);
					end
				end
				if (fetch) begin
					rd_addr        <= (column < coarse_width + ADDR_W'(VFB_HALO_RIGHT_PAD)) ? column
					                                                                        : '0;
					column_valid_q <= column < coarse_width + ADDR_W'(VFB_HALO_RIGHT_PAD);
					read_phase     <= 3'd1;
				end else if (read_phase != 0) begin
					read_phase <= read_phase + 1'b1;
					case (read_phase)
						3'd2:    begin
							for (int c = 0; c < 3; c = c + 1)
								vertical_sample[c] <= selected_row[0][c*10 +: 10];
							vertical_weight <= vertical_weights_q[11:0];
						end
						3'd3:    begin
							for (int c = 0; c < 3; c = c + 1)
								vertical_sample[c] <= selected_row[1][c*10 +: 10];
							vertical_weight <= vertical_weights_q[23:12];
						end
						3'd4:    begin
							for (int c = 0; c < 3; c = c + 1) begin
								vertical_sample[c] <= selected_row[2][c*10 +: 10];
								vertical_acc[c]    <= vertical_product[c];
							end
							vertical_weight <= vertical_weights_q[35:24];
						end
						3'd5:    begin
							for (int c = 0; c < 3; c = c + 1) begin
								vertical_sample[c] <= selected_row[3][c*10 +: 10];
								vertical_acc[c]    <= vertical_acc[c] + vertical_product[c];
							end
							vertical_weight <= vertical_weights_q[47:36];
						end
						3'd6:    begin
							for (int c = 0; c < 3; c = c + 1)
								vertical_acc[c] <= vertical_acc[c] + vertical_product[c];
						end
						3'd7:    begin
							for (int c = 0; c < 3; c = c + 1) begin
								window[0][c] <= window[1][c];
								window[1][c] <= window[2][c];
								window[2][c] <= window[3][c];
								window[3][c] <= vertical_result[c*16 +: 16];
							end
						end
						default: begin end
					endcase
				end
			end
		end
	end

	logic [47:0] horizontal_weights_q;
	logic [15:0] horizontal_sample [0:3][0:2];
	logic [27:0] horizontal_product [0:3][0:2];
	logic [27:0] horizontal_pair [0:1][0:2];
	logic [27:0] horizontal_sum [0:2];
	logic [3:0]  valid_pipe;
	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			horizontal_weights_q <= bspline_weights(h_phase, grid_8);
			for (int c = 0; c < 3; c = c + 1) begin
				for (int k = 0; k < 4; k = k + 1) begin
					horizontal_sample[k][c]  <= window[k][c];
					horizontal_product[k][c] <= horizontal_sample[k][c] *
					                            horizontal_weights_q[k*12 +: 12];
				end
				horizontal_pair[0][c] <= horizontal_product[0][c] + horizontal_product[1][c];
				horizontal_pair[1][c] <= horizontal_product[2][c] + horizontal_product[3][c];
				horizontal_sum[c]     <= horizontal_pair[0][c] + horizontal_pair[1][c];
			end
		end
		if (reset) begin
			valid_pipe <= 0;
			valid      <= 0;
			rgb_q6     <= 0;
		end else if (ce_pix) begin
			valid_pipe <= {valid_pipe[2:0], pixel_valid};
			valid      <= valid_pipe[3];
			// The vertical pass rounds to Q10.6. Truncate the horizontal sum to Q10.6
			// so the mixer can apply halo gain before rounding.
			for (int c = 0; c < 3; c = c + 1)
				rgb_q6[c*16 +: 16] <= valid_pipe[3] ? horizontal_sum[c][27:12] : 16'd0;
		end
	end
endmodule

// Separate module for one row bank so Quartus infers M10K RAM per generated instance.
module vfb_halo_bspline_row #(
	parameter integer DEPTH  = vfb_layout_pkg::VFB_MAX_COARSE_WIDTH +
	                           vfb_layout_pkg::VFB_HALO_RIGHT_PAD,
	parameter integer ADDR_W = $clog2(DEPTH)
) (
	input  wire               clk, rd_enable, wr_enable,
	input  wire  [ADDR_W-1:0] rd_address, wr_address,
	input  wire  [29:0]       wr_data,
	output logic [29:0]       rd_data
);
	(* ramstyle = "M10K, no_rw_check" *) logic [29:0] memory [0:DEPTH-1];
	always_ff @(posedge clk) begin
		if (wr_enable) memory[wr_address] <= wr_data;
		if (rd_enable) rd_data            <= memory[rd_address];
	end
endmodule
`default_nettype wire

// ============================================================================
// Vector pixel FIFO and rasterizer.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Transfers source pixels to the framebuffer clock and applies the selected
// dot scale and diagonal-fill processing.
// ============================================================================

`default_nettype none

module vfb_rasterizer #(
	parameter FIFO_ADDR_W = 10
) (
	input  wire  clk_sys,
	input  wire  clk_source,
	input  wire  reset,

	// Vector input (clk_source)
	input  wire  [10:0] X_VECTOR,
	input  wire  [10:0] Y_VECTOR,
	input  wire   [7:0] Z_VECTOR,
	input  wire   [3:0] COLOR,
	input  wire   [3:0] draw_idx,
	input  wire  [15:0] frame_tick_clks, elapsed_tick_clks,
	input  wire         IS_DOT, BEAM_ON,
	input  wire         FRAME_DONE,
	// Rasterizer configuration (clk_sys)
	input  wire  [2:0]  DOT_MODE,
	input  wire  [11:0] FB_WIDTH,
	input  wire  [11:0] FB_HEIGHT,

	// Tile cache outputs use clk_sys. The source FIFO captures completed_frame_age
	// on the rising edge of FRAME_DONE in clk_source.
	output logic        pixel_valid,
	input  wire         pixel_ready,
	output logic [15:0] pixel_tile_id,
	output logic [5:0]  pixel_offset,
	output logic [15:0] pixel_data,
	input  wire  [3:0]  completed_frame_age,

	output logic        eof_token,
	output logic [3:0]  eof_frame_age,
	output logic        fifo_high_water_led
);

	initial begin
		if (FIFO_ADDR_W < 4) $error("vfb_rasterizer FIFO depth must exceed eight entries");
	end

	localparam FIFO_DEPTH = 1 << FIFO_ADDR_W;
	localparam FIFO_PTR_W = FIFO_ADDR_W + 1;
	import vfb_control_pkg::*;

	logic [2:0] dot_mode_q = DOT_1X;
	always_ff @(posedge clk_sys) begin
		dot_mode_q <= DOT_MODE;
	end

	function automatic [FIFO_PTR_W-1:0] b2g(input [FIFO_PTR_W-1:0] b);
		b2g = b ^ (b >> 1);
	endfunction

	function automatic [FIFO_PTR_W-1:0] g2b(input [FIFO_PTR_W-1:0] g);
		logic [FIFO_PTR_W-1:0] b;
		begin
			b[FIFO_PTR_W-1] = g[FIFO_PTR_W-1];
			for (int i=FIFO_PTR_W-2; i>=0; i=i-1)
				b[i] = b[i+1] ^ g[i];
			g2b = b;
		end
	endfunction

	// The FIFO lets vector drawing continue while the framebuffer is busy.
	(* ramstyle = "M10K" *) logic [39:0] fifo_mem [0:FIFO_DEPTH-1];

	logic [FIFO_PTR_W-1:0] wr_ptr   = 0;
	logic [FIFO_PTR_W-1:0] wr_ptr_g = 0;
	logic [FIFO_PTR_W-1:0] rd_ptr   = 0;
	logic [FIFO_PTR_W-1:0] rd_ptr_g = 0;

	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [FIFO_PTR_W-1:0] wr_ptr_g_sync1     = 0;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [FIFO_PTR_W-1:0] wr_ptr_g_sync2     = 0;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [FIFO_PTR_W-1:0] rd_ptr_g_sync1_src = 0;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [FIFO_PTR_W-1:0] rd_ptr_g_sync2_src = 0;

	// Hold the request until the source acknowledges its pointer reset.
	// The reader resumes when the acknowledgement returns low. The writer
	// resumes after that release crosses back to clk_source.
	// A reset during acknowledgement keeps the reader stopped until release.
	logic reset_req     = 1'b1;
	logic fifo_run      = 1'b0;
	logic reset_ack_src = 1'b0;

	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0] reset_req_sync_src = 2'b11;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0] fifo_run_sync_src  = 2'b00;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0] reset_ack_sync     = 2'b00;

	always_ff @(posedge clk_sys) begin
		reset_ack_sync <= {reset_ack_sync[0], reset_ack_src};
		if (reset) begin
			// Overlapping resets share one handshake. Hold an asserted request high.
			// If it has already fallen, wait for the acknowledgement to fall as well.
			reset_req <= fifo_run || reset_req;
			fifo_run  <= 1'b0;
		end else if (reset_req) begin
			if (reset_ack_sync[1]) reset_req <= 1'b0;
		end else if (!reset_ack_sync[1]) begin
			fifo_run <= 1'b1;
		end
	end

	always_ff @(posedge clk_source) begin
		reset_req_sync_src <= {reset_req_sync_src[0], reset_req};
		fifo_run_sync_src  <= {fifo_run_sync_src[0], fifo_run};
		reset_ack_src      <= reset_req_sync_src[1];
	end

	wire rst_sys = !fifo_run;
	wire rst_src = reset_req_sync_src[1] || !fifo_run_sync_src[1];

	// Source-clock side
	logic [10:0] last_x          =     0;
	logic [10:0] last_y          =     0;
	logic        last_beam_on    =     0;
	logic        last_frame_done =     0;

	wire push_eof = (FRAME_DONE && !last_frame_done);
	// Blank AVG cycles separate strokes. A clipped excursion also breaks the
	// history so re-entry cannot draw a diagonal across the screen edge.
	wire first_pixel = !last_beam_on || last_frame_done;
	// The AVG can hold a lit endpoint through DONE. Store it once per stroke.
	wire push_pix = BEAM_ON && (first_pixel || X_VECTOR != last_x || Y_VECTOR != last_y);
	wire fifo_we = push_eof || push_pix;
	wire [14:0] sample_word = {|COLOR[3:2], COLOR[1:0], draw_idx, Z_VECTOR};

	// EOF reuses the coordinate and energy fields for the completed drawing.
	wire [39:0] fifo_din = push_eof ?
		{1'b1, 3'd0, elapsed_tick_clks, frame_tick_clks, completed_frame_age} :
		{1'b0, first_pixel, IS_DOT, sample_word, Y_VECTOR, X_VECTOR};

	wire [FIFO_PTR_W-1:0] wr_ptr_next   = wr_ptr + 1'b1;
	wire [FIFO_PTR_W-1:0] wr_ptr_g_next = b2g(wr_ptr_next);
	wire                  fifo_full_src = (wr_ptr_g_next ==
	                                       {~rd_ptr_g_sync2_src[FIFO_PTR_W-1:FIFO_PTR_W-2],
	                                        rd_ptr_g_sync2_src[FIFO_PTR_W-3:0]});

	// The renderer never stalls the AVG, preserving the original game timing.
	// The LED warns of sustained FIFO pressure. A full FIFO drops the new pixel or EOF.
	// Synchronize the Gray read pointer into the source domain for the full check.
	always_ff @(posedge clk_source) begin
		if (rst_src) begin
			rd_ptr_g_sync1_src <= 0;
			rd_ptr_g_sync2_src <= 0;
		end else begin
			rd_ptr_g_sync1_src <= rd_ptr_g;
			rd_ptr_g_sync2_src <= rd_ptr_g_sync1_src;
		end
	end

	always_ff @(posedge clk_source) begin
		last_x          <= X_VECTOR;
		last_y          <= Y_VECTOR;
		last_beam_on    <= !rst_src && BEAM_ON;
		last_frame_done <= !rst_src && FRAME_DONE;

		if (rst_src) begin
			wr_ptr   <= 0;
			wr_ptr_g <= 0;
		end else if (fifo_we) begin
			if (!fifo_full_src) begin
				fifo_mem[wr_ptr[FIFO_ADDR_W-1:0]] <= fifo_din;
				wr_ptr                            <= wr_ptr_next;
				wr_ptr_g                          <= wr_ptr_g_next;
			end
		end
	end

	// Framebuffer-clock side
	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			wr_ptr_g_sync1 <= 0;
			wr_ptr_g_sync2 <= 0;
		end else begin
			wr_ptr_g_sync1 <= wr_ptr_g;
			wr_ptr_g_sync2 <= wr_ptr_g_sync1;
		end
	end
	wire fifo_empty = (rd_ptr_g == wr_ptr_g_sync2);

	// Each high-water indication reloads the LED for about 74.8 ms at 125 MHz.
	wire  [FIFO_PTR_W-1:0] wr_ptr_bin      = g2b(wr_ptr_g_sync2);
	wire  [FIFO_PTR_W-1:0] fifo_used       = wr_ptr_bin - rd_ptr;
	logic                  fifo_high_water = 1'b0;
	always_ff @(posedge clk_sys)
		fifo_high_water <= (FIFO_DEPTH > 128) && (fifo_used > FIFO_PTR_W'(128));

	localparam logic [23:0] LED_HOLD_CYCLES = 24'd9_349_794;
	logic [23:0]            led_timer       =             0;
	always_ff @(posedge clk_sys) begin
		if (fifo_high_water) led_timer <= LED_HOLD_CYCLES;
		else if (led_timer != 0) led_timer <= led_timer - 1'b1;
	end
	assign fifo_high_water_led = (led_timer != 0);

	// Flow: FIFO -> input register -> expansion stage -> tile cache.
	// The input register holds one FIFO entry. The expansion stage emits the
	// source pixel, then any diagonal-fill or dot-scale pixels.
	//   B_IDLE      - accept and emit a source pixel
	//   B_CHECK_SUB - choose and emit a diagonal-fill pixel
	//   B_DOT_SUB   - emit dot-scale pixels

	// Input register
	logic [39:0] a_data;
	logic        a_valid = 0;
	wire         a_ready;

	wire a_fifo_read = !fifo_empty && (!a_valid || a_ready);

	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			a_valid  <= 0;
			rd_ptr   <= 0;
			rd_ptr_g <= 0;
		end else begin
			if (a_ready && a_valid) a_valid <= 0;
			if (a_fifo_read) begin
				a_data   <= fifo_mem[rd_ptr[FIFO_ADDR_W-1:0]];
				rd_ptr   <= rd_ptr + 1'b1;
				rd_ptr_g <= b2g(rd_ptr + 1'b1);
				a_valid  <= 1;
			end
		end
	end

	wire [10:0] a_x            = a_data[10:0];
	wire [10:0] a_y            = a_data[21:11];
	wire [14:0] a_energy       = a_data[36:22];
	wire        a_is_dot       = a_data[37];
	wire        a_stroke_start = a_data[38];
	wire        a_eof          = a_data[39];
	wire [2:0]  a_dot          = dot_mode_q;

	// Expansion state
	typedef enum logic [1:0] {
		B_IDLE,
		B_CHECK_SUB,
		B_DOT_SUB
	} b_state_t;

	b_state_t b_state = B_IDLE;

	logic [10:0] s2_out_x;
	logic [10:0] s2_out_y;
	logic [14:0] s2_energy;
	logic        s2_out_valid     = 0;
	logic [31:0] eof_periods;
	logic [3:0]  s2_eof_frame_age = 0;

	wire   b_output_free = pixel_ready || !s2_out_valid;
	assign pixel_valid   = s2_out_valid;

	// Save the approach direction and pixel energy for a diagonal step.
	// B_CHECK_SUB uses the next step to choose the fill position.
	logic [14:0] pending_sub_energy;
	logic        fill_prev_horizontal;
	logic        fill_prev_vertical;

	// Keep the previous two source positions.
	logic [10:0] hist_x [2];
	logic [10:0] hist_y [2];
	logic [1:0]  hist_count = 0;

	logic [10:0] read_last_x = 0;
	logic [10:0] read_last_y = 0;

	// Dot-scale state
	logic        [4:0]  dot_idx;
	logic        [4:0]  dot_last_idx;
	logic        [2:0]  expand_mode_q;
	logic        [14:0] dot_base_energy;
	logic        [10:0] dot_x, dot_y;
	logic signed [2:0]  dot_offset_x;
	logic signed [2:0]  dot_offset_y;

	// Dot Scale repeats the pixel's color, intensity and draw phase at fixed offsets.
	// Clip each extra pixel at the framebuffer boundary.
	function automatic logic [5:0] dot_offset_for(
		input logic [2:0] mode,
		input logic [4:0] index
	);
		logic signed [2:0] dx;
		logic signed [2:0] dy;
		begin
			dx = 3'sd0;
			dy = 3'sd0;
			case (mode)
				DOT_15X: dx = 3'sd1;

				DOT_2X: begin
					case (index)
						5'd0:    dx = 3'sd1;
						5'd1:    dy = 3'sd1;
						default: begin dx = 3'sd1; dy = 3'sd1; end
					endcase
				end

				DOT_25X: begin
					case (index)
						5'd0:    dx = 3'sd1;
						5'd1:    dx = 3'sd2;
						5'd2:    dy = 3'sd1;
						5'd3:    begin dx = 3'sd1; dy = 3'sd1; end
						default: begin dx = 3'sd2; dy = 3'sd1; end
					endcase
				end

				DOT_3X: begin
					case (index)
						5'd0:    begin dx = -3'sd1; dy = -3'sd1; end
						5'd1:    dy = -3'sd1;
						5'd2:    begin dx = 3'sd1; dy = -3'sd1; end
						5'd3:    dx = -3'sd1;
						5'd4:    dx = 3'sd1;
						5'd5:    begin dx = -3'sd1; dy = 3'sd1; end
						5'd6:    dy = 3'sd1;
						default: begin dx = 3'sd1; dy = 3'sd1; end
					endcase
				end

				DOT_4X: begin
					case (index)
						5'd0:    begin dx = -3'sd2; dy = -3'sd1; end
						5'd1:    begin dx = -3'sd1; dy = -3'sd1; end
						5'd2:    dy = -3'sd1;
						5'd3:    begin dx = 3'sd1; dy = -3'sd1; end
						5'd4:    dx = -3'sd2;
						5'd5:    dx = -3'sd1;
						5'd6:    dx = 3'sd1;
						5'd7:    begin dx = -3'sd2; dy = 3'sd1; end
						5'd8:    begin dx = -3'sd1; dy = 3'sd1; end
						5'd9:    dy = 3'sd1;
						5'd10:   begin dx = 3'sd1; dy = 3'sd1; end
						5'd11:   begin dx = -3'sd2; dy = 3'sd2; end
						5'd12:   begin dx = -3'sd1; dy = 3'sd2; end
						5'd13:   dy = 3'sd2;
						default: begin dx = 3'sd1; dy = 3'sd2; end
					endcase
				end

				DOT_5X: begin
					case (index)
						5'd0:    begin dx = -3'sd1; dy = -3'sd2; end
						5'd1:    dy = -3'sd2;
						5'd2:    begin dx = 3'sd1; dy = -3'sd2; end
						5'd3:    begin dx = -3'sd2; dy = -3'sd1; end
						5'd4:    begin dx = -3'sd1; dy = -3'sd1; end
						5'd5:    dy = -3'sd1;
						5'd6:    begin dx = 3'sd1; dy = -3'sd1; end
						5'd7:    begin dx = 3'sd2; dy = -3'sd1; end
						5'd8:    dx = -3'sd2;
						5'd9:    dx = -3'sd1;
						5'd10:   dx = 3'sd1;
						5'd11:   dx = 3'sd2;
						5'd12:   begin dx = -3'sd2; dy = 3'sd1; end
						5'd13:   begin dx = -3'sd1; dy = 3'sd1; end
						5'd14:   dy = 3'sd1;
						5'd15:   begin dx = 3'sd1; dy = 3'sd1; end
						5'd16:   begin dx = 3'sd2; dy = 3'sd1; end
						5'd17:   begin dx = -3'sd1; dy = 3'sd2; end
						5'd18:   dy = 3'sd2;
						default: begin dx = 3'sd1; dy = 3'sd2; end
					endcase
				end

				default: begin end
			endcase
			dot_offset_for = {dx, dy};
		end
	endfunction

	wire [5:0]  dot_first_offset    = dot_offset_for(a_dot, 5'd0);
	wire [5:0]  dot_next_offset     = dot_offset_for(expand_mode_q, dot_idx + 5'd1);
	wire [11:0] dot_candidate_x     = {1'b0, dot_x} + {{9{dot_offset_x[2]}}, dot_offset_x};
	wire [11:0] dot_candidate_y     = {1'b0, dot_y} + {{9{dot_offset_y[2]}}, dot_offset_y};
	wire        dot_candidate_valid = (dot_candidate_x < FB_WIDTH) && (dot_candidate_y < FB_HEIGHT);

	function automatic logic unit_step(input logic [10:0] a, b);
		logic [11:0] difference;
		// Widen before subtracting so zero and 2047 are not adjacent.
		difference = {1'b0, a} - {1'b0, b};
		unit_step  = (difference == 12'h001) || (difference == 12'hfff);
	endfunction

	// Classify the current step without constructing an absolute distance.
	wire step_x_equal = (a_x == read_last_x);
	wire step_y_equal = (a_y == read_last_y);
	wire step_x_unit  = unit_step(a_x, read_last_x);
	wire step_y_unit  = unit_step(a_y, read_last_y);
	wire step_is_diag = !a_is_dot && !a_stroke_start && (hist_count != 0) && step_x_unit &&
	                    step_y_unit;
	wire expand_dot = a_is_dot && (a_dot != DOT_1X) && (a_dot <= DOT_5X);
	wire is_neighbor  = (step_x_equal || step_x_unit) && (step_y_equal || step_y_unit);

	// Score both corners against the incoming and outgoing steps.
	// Equal costs select the greater X in either traversal direction.
	wire       next_in_stroke     = !a_eof && !a_is_dot && !a_stroke_start;
	wire       next_is_horizontal = next_in_stroke && step_x_unit && step_y_equal;
	wire       next_is_vertical   = next_in_stroke && step_y_unit && step_x_equal;
	wire [1:0] x_first_cost       = {1'b0, fill_prev_horizontal} + {1'b0, next_is_vertical};
	wire [1:0] y_first_cost       = {1'b0, fill_prev_vertical} + {1'b0, next_is_horizontal};
	wire       choose_x_first     = (x_first_cost < y_first_cost) ||
	                                ((x_first_cost == y_first_cost) && (hist_x[0] > hist_x[1]));

	assign a_ready = a_valid && b_output_free && (b_state == B_IDLE);

	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			s2_out_valid     <=    0;
			eof_token        <=    0;
			s2_eof_frame_age <= 4'd0;
			b_state          <= B_IDLE;
			hist_count       <= 0;
		end else begin
			if (pixel_ready) begin
				s2_out_valid <= 0;
				eof_token    <= 0;
			end

			case (b_state)
			B_IDLE:      begin
				if (a_valid && b_output_free) begin
					if (a_eof) begin
						hist_count       <= 0;
						eof_token        <= 1;
						s2_out_valid     <= 1;
						s2_eof_frame_age <= a_data[3:0];
								eof_periods <= a_data[35:4];
					end else begin
						s2_out_x     <= a_x;
						s2_out_y     <= a_y;
						s2_energy    <= a_energy;
						s2_out_valid <= 1;

						if (a_is_dot) begin
							hist_count <= 2'd0;
						end else if (a_stroke_start) begin
							hist_x[0]  <= a_x;
							hist_y[0]  <= a_y;
							hist_count <= 2'd1;
						end else if (hist_count == 0 || !step_x_equal || !step_y_equal) begin
							hist_x[1]  <= hist_x[0];
							hist_y[1]  <= hist_y[0];
							hist_x[0]  <= a_x;
							hist_y[0]  <= a_y;
							hist_count <= is_neighbor ?
							              ((hist_count < 2'd2) ? hist_count + 2'd1 : 2'd2) :
							              2'd1;
						end

						if (expand_dot) begin
							b_state                      <= B_DOT_SUB;
							expand_mode_q                <= a_dot;
							dot_idx                      <= 5'd0;
							{dot_offset_x, dot_offset_y} <= dot_first_offset;
							dot_last_idx                 <= (a_dot == DOT_15X) ? 5'd0  :
							                                (a_dot == DOT_2X)  ? 5'd2  :
							                                (a_dot == DOT_25X) ? 5'd4  :
							                                (a_dot == DOT_3X)  ? 5'd7  :
							                                (a_dot == DOT_4X)  ? 5'd14 : 5'd19;
							dot_base_energy              <= a_energy;
							dot_x                        <= a_x;
							dot_y                        <= a_y;
						end else if (step_is_diag) begin
							// Save the approach direction before the diagonal shifts into history.
							fill_prev_horizontal <= hist_count >= 2'd2 &&
							                        hist_y[0] == hist_y[1] &&
							                        unit_step(hist_x[0], hist_x[1]);
							fill_prev_vertical   <= hist_count >= 2'd2 &&
							                        hist_x[0] == hist_x[1] &&
							                        unit_step(hist_y[0], hist_y[1]);
							pending_sub_energy   <= a_energy;
							b_state              <= B_CHECK_SUB;
						end

						read_last_x <= a_x;
						read_last_y <= a_y;
					end
				end
			end

			// Look ahead without consuming the next pixel or boundary.
			B_CHECK_SUB: begin
				if (a_valid && b_output_free) begin
					s2_out_x     <= choose_x_first ? hist_x[0] : hist_x[1];
					s2_out_y     <= choose_x_first ? hist_y[1] : hist_y[0];
					s2_energy    <= pending_sub_energy;
					s2_out_valid <= 1;
					b_state      <= B_IDLE;
				end
			end

			B_DOT_SUB:   begin
				if (b_output_free) begin
					if (dot_candidate_valid) begin
						s2_out_x     <= dot_candidate_x[10:0];
						s2_out_y     <= dot_candidate_y[10:0];
						s2_energy    <= dot_base_energy;
						s2_out_valid <= 1;
					end

					if (dot_idx == dot_last_idx) begin
						b_state <= B_IDLE;
					end else begin
						dot_idx                      <= dot_idx + 5'd1;
						{dot_offset_x, dot_offset_y} <= dot_next_offset;
					end
				end
			end
			endcase
		end
	end

	assign pixel_tile_id = eof_token ? eof_periods[31:16] : {s2_out_y[10:3], s2_out_x[10:3]};
	assign pixel_offset  = {s2_out_y[2:0], s2_out_x[2:0]};
	assign pixel_data    = eof_token ? eof_periods[15:0] : {s2_energy[14:8], 1'b0, s2_energy[7:0]};
	assign eof_frame_age = s2_eof_frame_age;

endmodule

`default_nettype wire

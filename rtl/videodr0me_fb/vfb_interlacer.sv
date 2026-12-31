// ============================================================================
// 720x480p to 720x480i field converter.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Store alternating source lines in two line banks. At half the input pixel
// rate, each progressive frame produces one interlaced field.
// With enable low, pass the progressive input through.
// ============================================================================

`default_nettype none

module vfb_interlacer
(
	input wire               clk_sys,
	input wire               reset,
	input wire               enable,
	// Positive vertical offsets delay the active window.
	// Positive horizontal offsets advance both sync pulses.
	input wire  signed [4:0] vertical_offset,
	input wire  signed [4:0] horizontal_offset,

	input  wire        ce_pix_in,
	input  wire  [7:0] r_in,
	input  wire  [7:0] g_in,
	input  wire  [7:0] b_in,
	input  wire        hsync_in,
	input  wire        vsync_in,
	input  wire        hblank_in,
	input  wire        vblank_in,

	output logic       ce_pix_out,
	output logic [7:0] r_out,
	output logic [7:0] g_out,
	output logic [7:0] b_out,
	output logic       hsync_out,                // Active-low
	output logic       vsync_out,                // Active-low
	output logic       hblank_out,
	output logic       vblank_out,
	output logic       field_out                 // 0 = even field, 1 = odd field
);

	import vfb_video_modes_pkg::*;
	localparam logic [10:0] BANK_STRIDE = {1'b0, H_ACTIVE};

	logic        [9:0]  hs_start            = HS_START_DEFAULT;
	logic        [9:0]  hs_end              = HS_END_DEFAULT;
	logic        [18:0] vs_end              = VS_END_DEFAULT;
	logic        [18:0] active_start_even   = ACTIVE_START_EVEN_DEFAULT;
	logic        [18:0] active_start_odd    = ACTIVE_START_ODD_DEFAULT;
	logic        [18:0] active_end_even     = ACTIVE_END_EVEN_DEFAULT;
	logic        [18:0] active_end_odd      = ACTIVE_END_ODD_DEFAULT;
	logic        [18:0] field_phase_init    = FIELD_PHASE_INIT_DEFAULT;
	logic signed [19:0] vertical_shift;
	(* preserve *)
	logic signed [4:0]  vertical_offset_q   = 5'sd0;
	logic signed [4:0]  horizontal_offset_q = 5'sd0;

	logic       input_hblank_q    =  1'b1;
	logic       input_vblank_q    =  1'b1;
	logic [9:0] source_x          = 10'd0;
	logic [8:0] source_y          =  9'd0;
	logic       input_vblank_seen =  1'b0;
	logic       stream_locked     =  1'b0;

	logic [18:0] field_phase      = FIELD_PHASE_INIT_DEFAULT;
	logic  [9:0] output_x         = HALF_LINE;
	logic        output_field     = 1'b0;
	logic        active_line_bank = 1'b0;
	logic        output_primed    = 1'b0;
	logic        output_step;
	logic        output_divider   = 1'b0;

	logic [18:0] active_start;
	logic [18:0] active_end;
	logic        current_hblank;
	logic        current_vblank;
	logic        current_hsync;
	logic        current_vsync;
	logic [10:0] read_address;
	logic [10:0] write_address;
	logic        write_line;
	logic [10:0] read_address_q  = 11'd0;
	logic [10:0] write_address_q = 11'd0;
	logic [23:0] write_data_q    = 24'd0;
	logic        write_line_q    =  1'b0;

	(* ramstyle = "M10K, no_rw_check" *)
	logic [23:0] line_memory [0:2*int'(H_ACTIVE)-1];
	logic [23:0] line_read_q = 24'd0;

	typedef struct packed {
		logic valid;
		logic ready;
		logic hblank;
		logic vblank;
		logic hsync;
		logic vsync;
		logic field;
	} sample_meta_t;

	localparam sample_meta_t META_IDLE = '{
		valid:  1'b0,
		ready:  1'b0,
		hblank: 1'b1,
		vblank: 1'b1,
		hsync:  1'b1,
		vsync:  1'b1,
		field:  1'b0
	};

	sample_meta_t sample_0_q        = META_IDLE;
	sample_meta_t sample_1_q        = META_IDLE;
	logic         interlaced_ce_q   =  1'b0;
	logic [23:0]  interlaced_rgb_q  = 24'd0;
	sample_meta_t interlaced_meta_q = META_IDLE;

	wire input_frame_start = ce_pix_in && input_vblank_seen && input_vblank_q && !vblank_in;

	always_ff @(posedge clk_sys) begin
		vertical_offset_q   <= vertical_offset;
		horizontal_offset_q <= horizontal_offset;
		hs_start            <= 10'($signed({1'b0, HS_START_DEFAULT}) - horizontal_offset_q);
		hs_end              <= 10'($signed({1'b0, HS_END_DEFAULT}) - horizontal_offset_q);
		vs_end              <= shift_phase(VS_END_DEFAULT,
		                                   -$signed({{15{horizontal_offset_q[4]}},
		                                             horizontal_offset_q}));
		active_start_even   <= shift_phase(ACTIVE_START_EVEN_DEFAULT, vertical_shift);
		active_start_odd    <= shift_phase(ACTIVE_START_ODD_DEFAULT,  vertical_shift);
		active_end_even     <= shift_phase(ACTIVE_END_EVEN_DEFAULT,   vertical_shift);
		active_end_odd      <= shift_phase(ACTIVE_END_ODD_DEFAULT,    vertical_shift);
		field_phase_init    <= shift_phase(FIELD_PHASE_INIT_DEFAULT,  vertical_shift);
	end

	assign vertical_shift = decode_crt_vertical_shift(vertical_offset_q);

	assign output_step = enable && ce_pix_in && output_divider;

	always_comb begin
		active_start   = output_field ? active_start_odd : active_start_even;
		active_end     = output_field ? active_end_odd : active_end_even;
		current_hblank = (output_x >= H_ACTIVE);
		current_vblank = (field_phase < active_start) || (field_phase >= active_end);
		current_hsync  = !((output_x >= hs_start) && (output_x < hs_end));
		// One field aligns VSYNC with HSYNC; field phase shifts the other by half a line.
		current_vsync = !((field_phase >= hs_start) && (field_phase < vs_end));

		read_address  = active_line_bank ? (BANK_STRIDE + {1'b0, output_x}) : {1'b0, output_x};
		if (output_x >= H_ACTIVE) read_address = 11'd0;

		write_address = source_y[1] ? (BANK_STRIDE + {1'b0, source_x}) : {1'b0, source_x};
		write_line    = ce_pix_in && !hblank_in && !vblank_in && (source_x < H_ACTIVE) &&
		                (source_y[0] == output_field);
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			input_hblank_q    <=  1'b1;
			input_vblank_q    <=  1'b1;
			source_x          <= 10'd0;
			source_y          <=  9'd0;
			input_vblank_seen <=  1'b0;
			stream_locked     <=  1'b0;
		end else if (ce_pix_in) begin
			input_hblank_q <= hblank_in;
			input_vblank_q <= vblank_in;

			if (vblank_in) input_vblank_seen <= 1'b1;

			if (input_frame_start) stream_locked <= 1'b1;

			if (vblank_in) begin
				source_x <= 10'd0;
				source_y <=  9'd0;
			end else if (hblank_in) begin
				source_x <= 10'd0;
				if (!input_hblank_q && !input_vblank_q && (source_y < 9'(SD_ACTIVE_LINES - 1)))
					source_y <= source_y + 1'd1;
			end else if (source_x < H_ACTIVE) begin
				source_x <= source_x + 1'd1;
			end
		end
	end

	always_ff @(posedge clk_sys) begin
		if (reset)
			output_divider <= 1'b0;
		else if (input_frame_start)
			output_divider <= 1'b0;
		else if (enable && ce_pix_in)
			output_divider <= !output_divider;
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			write_line_q        <=  1'b0;
			read_address_q      <= 11'd0;
			field_phase         <= field_phase_init;
			output_x            <= HALF_LINE;
			output_field        <=  1'b0;
			active_line_bank    <=  1'b0;
			output_primed       <=  1'b0;
			line_read_q         <= 24'd0;
			sample_0_q          <= META_IDLE;
			sample_1_q          <= META_IDLE;
			interlaced_ce_q     <=  1'b0;
			interlaced_rgb_q    <= 24'd0;
			interlaced_meta_q   <= META_IDLE;
		end else begin
			if (write_line_q) line_memory[write_address_q] <= write_data_q;
			write_line_q <= write_line;
			if (write_line) begin
				write_address_q <= write_address;
				write_data_q    <= {r_in, g_in, b_in};
			end

			interlaced_ce_q <= 1'b0;

			if (input_frame_start && !stream_locked) begin
				field_phase      <= field_phase_init;
				output_x         <= HALF_LINE;
				output_field     <=  1'b0;
				active_line_bank <=  1'b0;
				output_primed    <=  1'b0;
				read_address_q   <= 11'd0;
				line_read_q      <= 24'd0;
				sample_0_q.valid <= 1'b0;
				sample_0_q.ready <= 1'b0;
				sample_1_q.valid <= 1'b0;
				sample_1_q.ready <= 1'b0;
			end else begin
				if (output_step && stream_locked) begin
					// The first field primes the line banks. Withhold CE until the next field,
					// but pass valid first-field RGB to outputs that sample independently of CE.
					interlaced_ce_q   <= sample_1_q.valid && sample_1_q.ready;
					interlaced_rgb_q  <= (sample_1_q.valid && !sample_1_q.hblank &&
					                      !sample_1_q.vblank) ? line_read_q : 24'd0;
					interlaced_meta_q <= sample_1_q;

					line_read_q    <= line_memory[read_address_q];
					read_address_q <= read_address;
					sample_1_q     <= sample_0_q;
					sample_0_q     <= '{
						valid:  1'b1,
						ready:  output_primed,
						hblank: current_hblank,
						vblank: current_vblank,
						hsync:  current_hsync,
						vsync:  current_vsync,
						field:  output_field
					};

					if (field_phase == active_start - 1'd1)
						active_line_bank <= 1'b0;
					else if (!current_vblank && (output_x == LINE_SAMPLES - 1'd1))
						active_line_bank <= !active_line_bank;

					output_x <= (output_x == LINE_SAMPLES - 1'd1) ? 10'd0 : output_x + 1'd1;
					if (field_phase == FIELD_SAMPLES - 1'd1) begin
						field_phase   <= 19'd0;
						output_field  <= !output_field;
						output_primed <= 1'b1;
					end else begin
						field_phase <= field_phase + 1'd1;
					end
				end

				// At half the input pixel rate, one progressive frame is one field.
				// Re-anchor every frame while retaining field parity.
				if (input_frame_start) begin
					field_phase <= field_phase_init;
					if (output_step && (field_phase == FIELD_SAMPLES - 1'd1))
						output_x <= !output_field ? 10'd0 : HALF_LINE;
					else
						output_x <= output_field ? 10'd0 : HALF_LINE;
				end
			end
		end
	end

	always_comb begin
		if (enable) begin
			ce_pix_out = interlaced_ce_q;
			r_out      = interlaced_rgb_q[23:16];
			g_out      = interlaced_rgb_q[15:8];
			b_out      = interlaced_rgb_q[7:0];
			hsync_out  = interlaced_meta_q.hsync;
			vsync_out  = interlaced_meta_q.vsync;
			hblank_out = interlaced_meta_q.hblank;
			vblank_out = interlaced_meta_q.vblank;
			field_out  = interlaced_meta_q.field;
		end else begin
			ce_pix_out = ce_pix_in;
			r_out      = r_in;
			g_out      = g_in;
			b_out      = b_in;
			hsync_out  = hsync_in;
			vsync_out  = vsync_in;
			hblank_out = hblank_in;
			vblank_out = vblank_in;
			field_out  = 1'b0;
		end
	end

endmodule
`default_nettype wire

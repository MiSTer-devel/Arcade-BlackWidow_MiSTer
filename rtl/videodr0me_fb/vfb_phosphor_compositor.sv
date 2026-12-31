// ============================================================================
// Sparse inter-frame phosphor compositor.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Inter-frame phosphor decay keeps the brighter of the new and faded pixels.
// A nonzero tie selects the new pixel. Mark each selected new pixel as fresh
// so its first decay step uses a separate factor.
// ============================================================================

`default_nettype none

module vfb_phosphor_compositor #(
	parameter integer BUFFER_COUNT   = vfb_layout_pkg::VFB_BUFFER_COUNT,
	parameter integer BUF_IDX_W      = $clog2(BUFFER_COUNT),
	parameter integer TILEMAP_ADDR_W = vfb_layout_pkg::VFB_TILEMAP_ADDR_W
) (
	input  wire  clk_sys,
	input  wire  reset,

	input  wire  [11:0] render_width,
	input  wire  [11:0] render_height,
	input wire [1:0] intra_frame_mode,
	input wire [3:0] raw_reference_draw_idx,
	input wire [63:0] raw_age_map,
	input wire raw_metadata_ready,
	input  wire  [1:0]  inter_frame_mode,

	input  wire                  compose_req,
	input  wire  [BUF_IDX_W-1:0] compose_source_buf,
	input  wire  [BUF_IDX_W-1:0] compose_target_buf,
	input  wire                  compose_has_source,
	input  wire                  compose_source_is_composed,
	output logic                 compose_done,

	// On compose_req, vfb_phosphor_timing captures the age of skipped drawings.
	// COMP_SETUP uses the resulting raw_frame_age to select decay factors one clock later.
	input wire [3:0] raw_frame_age,

	output logic [TILEMAP_ADDR_W-1:0] tilemap_addr,
	output logic [BUFFER_COUNT-1:0]   tilemap_write_hot,
	output logic                      tilemap_write_din,
	input  wire  [BUFFER_COUNT-1:0]   tilemap_dout,

	output logic        read_ready,
	input  wire         read_grant,
	output logic [28:0] read_addr,
	output logic [7:0]  read_burstcnt,
	input  wire  [63:0] read_data,
	input  wire         read_data_valid,

	output logic        write_ready,
	input  wire         write_grant,
	input  wire         write_done,
	output logic [28:0] write_addr,
	output logic [7:0]  write_burstcnt,
	output logic [63:0] write_data,
	output logic [7:0]  write_be,
	input  wire         write_advance
);

	import vfb_layout_pkg::*;

	logic [1:0]              inter_frame_mode_control_q = 2'd0;
	logic [1:0]              request_mode_q             = 2'd0;
	logic [BUFFER_COUNT-1:0] target_buf_hot_q           =   '0;

	always_ff @(posedge clk_sys) begin
		// Match the controller's registered enable and subsequent compose request.
		inter_frame_mode_control_q <= inter_frame_mode;
		request_mode_q             <= inter_frame_mode_control_q;
	end

	// The first decay step scales fresh strokes by 154/256 and older trails
	// by r/256. Each later step uses r/256 for both. Keep full precision
	// until the final shift. Age zero uses 255/256.
	function automatic [15:0] decay_pair(input integer mode, age);
		logic   [119:0] fresh, tail;
		integer         r,     j;
		begin
			r     = mode == 1 ? 243 : mode == 2 ? 248 : 252;
			fresh = 154;
			tail  = 120'(r);
			for (j=1; j<age; j=j+1) begin
				fresh = fresh * r;
				tail  = tail * r;
			end
			if (age == 0 || mode == 0) decay_pair = 16'hffff;
			else decay_pair = {fresh[(age-1)*8 +: 8], tail[(age-1)*8 +: 8]};
		end
	endfunction

	function automatic logic [1023:0] make_decay();
		for (int i = 0; i < 64; i++)
			make_decay[i*16 +: 16] = decay_pair(i / 16, i % 16);
	endfunction
	localparam logic [1023:0] DECAY = make_decay();

	function automatic logic [15:0] inter_decay_factors(
		input logic [1:0] mode,
		input logic [3:0] age
	);
		inter_decay_factors = DECAY[{mode, age}*16 +: 16];
	endfunction

	typedef enum logic [3:0] {
		COMP_IDLE,
		COMP_SETUP,
		COMP_MAP_ISSUE,
		COMP_MAP_WAIT,
		COMP_MAP_DECIDE,
		COMP_OLD_REQUEST,
		COMP_OLD_RECEIVE,
		COMP_RAW_REQUEST,
		COMP_RAW_RECEIVE,
		COMP_PIXEL_LOAD,
		COMP_PIXEL_DRAIN,
		COMP_WRITE_REQUEST,
		COMP_WRITE_WAIT,
		COMP_MAP_COMMIT,
		COMP_NEXT_TILE,
		COMP_WAIT_REQUEST_LOW
	} comp_state_t;

	comp_state_t          state;
	logic [BUF_IDX_W-1:0] source_buf_q;
	logic [BUF_IDX_W-1:0] target_buf_q;
	logic                 has_source_q;
	logic                 source_is_composed_q;
	logic [1:0]           inter_mode_q;
	logic [7:0]           fresh_decay_factor_q;
	logic [7:0]           tail_decay_factor_q;

	logic [7:0] tile_x;
	logic [7:0] tile_y;
	logic [7:0] tile_columns;
	logic [7:0] tile_rows;
	logic       source_tile_dirty;
	logic       raw_tile_dirty;
	logic       tile_nonzero;

	logic [63:0] source_tile [0:15];
	logic [63:0] raw_tile [0:15];
	logic [63:0] composed_tile [0:15];
	logic [3:0]  read_beat;
	logic [3:0]  write_beat;
	logic [63:0] write_data_q;
	logic [5:0]  pixel_index;

	// One pixel per clock. Carry its address through the read, phase lookup,
	// decay and brighter-pixel selection.
	logic [5:0] pixel_addr_q [0:5];
	logic [5:0] pixel_valid_q;
	logic [1:0] intra_mode_q;
	logic [3:0] reference_q;
	logic [63:0] age_map_q;
	logic [15:0] raw_q, old_q, raw_d1, old_d1, raw_d2, old_d2;
	logic [3:0] age_q;
	logic [7:0] raw_factor_q, old_factor_q;
	logic [16:0] raw_product_q, old_product_q;
	logic [8:0] raw_intensity_q, high_q;
	logic [2:0] raw_mask_q, old_mask_q, color_q;
	logic fresh_q;
	logic [15:0] blend_pixel_q;
	logic [15:0] pending_pixel_q;
	logic [5:0]  pending_addr_q;
	logic        pending_nonzero_q, pending_write_q;

	wire [15:0] current_tile_id  = {tile_y, tile_x};
	wire [28:0] source_tile_addr = vfb_tile_word_addr(vfb_buffer_base(source_buf_q),
	                                                  current_tile_id);
	wire [28:0] target_tile_addr = vfb_tile_word_addr(vfb_buffer_base(target_buf_q),
	                                                  current_tile_id);

	wire [5:0]  pixel_bit_offset       = {pixel_index[1:0], 4'b0000};
	wire [15:0] raw_pixel              = raw_tile[pixel_index[5:2]][pixel_bit_offset +: 16];
	wire [15:0] old_pixel              = source_tile[pixel_index[5:2]][pixel_bit_offset +: 16];
	wire [15:0] selected_inter_factors = inter_decay_factors(inter_mode_q, raw_frame_age);

	wire [3:0] delta = reference_q - raw_q[12:9];
	wire [8:0] incoming = intra_mode_q == 0 ? raw_intensity_q : raw_product_q[16:8];
	wire [8:0] previous = old_product_q[16:8];
	wire take_raw = incoming != 0 && incoming >= previous;
	wire [8:0] intensity = high_q;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			pixel_valid_q   <=   '0;
			pending_write_q <= 1'b0;
		end else begin
			pixel_valid_q   <= {pixel_valid_q[4:0], state == COMP_PIXEL_LOAD};
			pending_write_q <= pixel_valid_q[5];
		end

		pixel_addr_q[0] <= pixel_index;
		for (int i = 1; i < 6; i++) pixel_addr_q[i] <= pixel_addr_q[i-1];
		pending_addr_q <= pixel_addr_q[5];

		raw_q <= raw_tile_dirty ? raw_pixel : 16'd0;
		old_q <= source_tile_dirty ? old_pixel : 16'd0;

		age_q  <= age_map_q[{delta, 2'b00} +: 4];
		raw_d1 <= raw_q;
		old_d1 <= old_q;

		raw_factor_q <= vfb_decay_factor(intra_mode_q, age_q);
		old_factor_q <= (!source_is_composed_q || old_d1[12]) ?
		                fresh_decay_factor_q : tail_decay_factor_q;
		raw_d2 <= raw_d1;
		old_d2 <= old_d1;

		raw_product_q   <= raw_d2[8:0] * raw_factor_q;
		old_product_q   <= old_d2[8:0] * old_factor_q;
		raw_intensity_q <= raw_d2[8:0];
		raw_mask_q      <= raw_d2[15:13];
		old_mask_q      <= old_d2[15:13];

		high_q  <= incoming >= previous ? incoming : previous;
		color_q <= take_raw ? raw_mask_q : old_mask_q;
		fresh_q <= take_raw;
		blend_pixel_q <= intensity == 0 ? 16'd0 : {color_q, fresh_q, 3'd0, intensity};

		pending_pixel_q   <= blend_pixel_q;
		pending_nonzero_q <= |blend_pixel_q[8:0];
	end

	assign read_burstcnt  = 8'd16;
	assign write_burstcnt = 8'd16;
	assign write_data     = write_data_q;
	assign write_be       = 8'hff;

	always_ff @(posedge clk_sys) begin
		if (pending_write_q)
			composed_tile[pending_addr_q[5:2]][{pending_addr_q[1:0], 4'b0000} +: 16] <=
			    pending_pixel_q;
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			state                <= COMP_IDLE;
			compose_done         <=   1'b0;
			read_ready           <=   1'b0;
			read_addr            <=  29'd0;
			write_ready          <=   1'b0;
			write_addr           <=  29'd0;
			tilemap_addr         <=     '0;
			tilemap_write_hot    <=     '0;
			tilemap_write_din    <=   1'b0;
			source_buf_q         <=     '0;
			target_buf_q         <=     '0;
			target_buf_hot_q     <=     '0;
			has_source_q         <=   1'b0;
			source_is_composed_q <=   1'b0;
			inter_mode_q         <=   2'd0;
			fresh_decay_factor_q <= 8'd255;
			tail_decay_factor_q  <= 8'd255;
			tile_x               <=   8'd0;
			tile_y               <=   8'd0;
			tile_columns         <=   8'd0;
			tile_rows            <=   8'd0;
			source_tile_dirty    <=   1'b0;
			raw_tile_dirty       <=   1'b0;
			tile_nonzero         <=   1'b0;
			read_beat            <=   4'd0;
			write_beat           <=   4'd0;
			write_data_q         <=  64'd0;
		end else begin
			compose_done      <= 1'b0;
			tilemap_write_hot <=   '0;

			if (pending_write_q) tile_nonzero <= tile_nonzero | pending_nonzero_q;
			if (write_advance && write_beat != 4'd15) begin
				write_beat   <= write_beat + 4'd1;
				write_data_q <= composed_tile[write_beat + 4'd1];
			end

			case (state)
				COMP_IDLE: begin
					if (compose_req) begin
						source_buf_q         <= compose_source_buf;
						target_buf_q         <= compose_target_buf;
						target_buf_hot_q     <= {{(BUFFER_COUNT-1){1'b0}}, 1'b1} <<
						                        compose_target_buf;
						has_source_q         <= compose_has_source;
						source_is_composed_q <= compose_source_is_composed;
						inter_mode_q         <= request_mode_q;
						tile_columns         <= 8'(vfb_tile_columns(render_width));
						tile_rows            <= 8'(vfb_tile_rows(render_height));
						tile_x               <= 8'd0;
						tile_y               <= 8'd0;
						tilemap_addr         <=   '0;
						state                <= COMP_SETUP;
					end
				end

				COMP_SETUP: begin
					if (raw_metadata_ready) begin
						intra_mode_q <= intra_frame_mode;
						reference_q  <= raw_reference_draw_idx;
						age_map_q    <= raw_age_map;
						fresh_decay_factor_q <= selected_inter_factors[15:8];
						tail_decay_factor_q  <= selected_inter_factors[7:0];
						state                <= COMP_MAP_ISSUE;
						end
				end

				COMP_MAP_ISSUE: begin
					state <= COMP_MAP_WAIT;
				end

				COMP_MAP_WAIT: begin
					source_tile_dirty <= has_source_q && tilemap_dout[source_buf_q];
					raw_tile_dirty    <= tilemap_dout[target_buf_q];
					state             <= COMP_MAP_DECIDE;
				end

				COMP_MAP_DECIDE: begin
					if (source_tile_dirty) begin
						read_addr  <= source_tile_addr;
						read_ready <= 1'b1;
						state      <= COMP_OLD_REQUEST;
					end else if (raw_tile_dirty) begin
						read_addr  <= target_tile_addr;
						read_ready <= 1'b1;
						state      <= COMP_RAW_REQUEST;
					end else begin
						state <= COMP_NEXT_TILE;
					end
				end

				COMP_OLD_REQUEST: begin
					if (read_grant) begin
						read_ready <= 1'b0;
						read_beat  <= 4'd0;
						state      <= COMP_OLD_RECEIVE;
					end
				end

				COMP_OLD_RECEIVE: begin
					if (read_data_valid) begin
						source_tile[read_beat] <= read_data;
						if (read_beat == 4'd15) begin
							if (raw_tile_dirty) begin
								read_addr  <= target_tile_addr;
								read_ready <= 1'b1;
								state      <= COMP_RAW_REQUEST;
							end else begin
								pixel_index  <= 6'd0;
								tile_nonzero <= 1'b0;
								state        <= COMP_PIXEL_LOAD;
							end
						end else begin
							read_beat <= read_beat + 4'd1;
						end
					end
				end

				COMP_RAW_REQUEST: begin
					if (read_grant) begin
						read_ready <= 1'b0;
						read_beat  <= 4'd0;
						state      <= COMP_RAW_RECEIVE;
					end
				end

				COMP_RAW_RECEIVE: begin
					if (read_data_valid) begin
						raw_tile[read_beat] <= read_data;
						if (read_beat == 4'd15) begin
							pixel_index  <= 6'd0;
							tile_nonzero <= 1'b0;
							state        <= COMP_PIXEL_LOAD;
						end else begin
							read_beat <= read_beat + 4'd1;
						end
					end
				end

				COMP_PIXEL_LOAD: begin
					if (pixel_index == 6'd63) state <= COMP_PIXEL_DRAIN;
					else pixel_index <= pixel_index + 6'd1;
				end

				COMP_PIXEL_DRAIN: begin
					// Word zero is stable when the last lane of word 15 is written.
					if (pending_write_q && pending_addr_q == 6'd63) begin
						write_addr   <= target_tile_addr;
						write_ready  <= 1'b1;
						write_beat   <= 4'd0;
						write_data_q <= composed_tile[0];
						state        <= COMP_WRITE_REQUEST;
					end
				end

				COMP_WRITE_REQUEST: begin
					if (write_grant) begin
						write_ready <= 1'b0;
						state       <= COMP_WRITE_WAIT;
					end
				end

				COMP_WRITE_WAIT: begin
					if (write_done) begin
						tilemap_write_hot <= target_buf_hot_q;
						tilemap_write_din <= tile_nonzero;
						state             <= COMP_MAP_COMMIT;
					end
				end

				COMP_MAP_COMMIT: begin
					state <= COMP_NEXT_TILE;
				end

				COMP_NEXT_TILE: begin
					if ((tile_x + 8'd1 >= tile_columns) && (tile_y + 8'd1 >= tile_rows)) begin
						compose_done <= 1'b1;
						state        <= COMP_WAIT_REQUEST_LOW;
					end else if (tile_x + 8'd1 >= tile_columns) begin
						tile_x       <= 8'd0;
						tile_y       <= tile_y + 8'd1;
						tilemap_addr <= vfb_tile_row_addr(tile_y + 8'd1);
						state        <= COMP_MAP_ISSUE;
					end else begin
						tile_x       <= tile_x + 8'd1;
						tilemap_addr <= tilemap_addr + 1'd1;
						state        <= COMP_MAP_ISSUE;
					end
				end

				COMP_WAIT_REQUEST_LOW: begin
					if (!compose_req) state <= COMP_IDLE;
				end

				default: state <= COMP_IDLE;
			endcase
		end
	end

endmodule
`default_nettype wire

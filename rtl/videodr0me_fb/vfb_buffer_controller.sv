// ============================================================================
// Sparse framebuffer buffer controller.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// A clean buffer enters ST_DRAWING. After the cache flush, inter-frame decay
// queues the frame in ST_DRAWN for composition. Under pressure the oldest
// queued drawing can be dropped.
// With decay off, EOF+VBL promotes the newest ST_DRAWN frame at VBL.
// EOF-only and VBL-only promote the flushed drawing directly to ST_DISPLAY.
// ============================================================================

`default_nettype none

module vfb_buffer_controller #(
	parameter integer BUFFER_COUNT = vfb_layout_pkg::VFB_BUFFER_COUNT,
	parameter integer BUF_IDX_W    = $clog2(BUFFER_COUNT)
) (
	input  wire  clk_sys,
	input  wire  reset,

	// 0 = EOF + VBL, 1 = VBL only, 2 = EOF only
	input  wire  [1:0] BUFFER_MODE,
	input  wire  [1:0] inter_frame_mode,

	input  wire  eof_token_popped,
	input  wire  vbl_swap_req,
	input  wire  presentation_paused,
	input  wire  readout_hold,

	output logic flush_req,
	input  wire  flush_done,

	output logic                 clear_req,
	output logic [BUF_IDX_W-1:0] clear_buf_idx,
	input  wire                  clear_done,

	output logic                 compose_req,
	output logic [BUF_IDX_W-1:0] compose_source_buf,
	output logic [BUF_IDX_W-1:0] compose_target_buf,
	output logic                 compose_has_source,
	output logic                 compose_source_is_composed,
	input  wire                  compose_done,

	output logic [BUF_IDX_W-1:0]    buf_draw,
	output logic [BUF_IDX_W-1:0]    buf_display_out,
	output logic                    display_valid,
	output wire                     display_is_composed,
	output wire                     draw_ready,
	output wire                     draw_frame_end,
	output logic [BUFFER_COUNT-1:0] buf_draw_hot,
	output logic                    raw_frame_dropped,
	output logic [BUF_IDX_W-1:0]    raw_frame_dropped_buf,
	output logic                    readout_frame_start
);

	import vfb_layout_pkg::*;

	initial begin
		if (BUFFER_COUNT != VFB_BUFFER_COUNT)
			$error("vfb_buffer_controller BUFFER_COUNT must be 5");
	end

	typedef enum logic [3:0] {
		ST_DISPLAY,
		ST_DRAWING,
		ST_DRAWN,
		ST_COMPOSING,
		ST_COMPOSED,
		ST_DIRTY,
		ST_CLEARING,
		ST_CLEAN
	} buf_state_t;

	buf_state_t              buf_state [0:BUFFER_COUNT-1];
	logic [BUFFER_COUNT-1:0] completion_order [0:BUFFER_COUNT-1];
	logic                    buffer_is_composed [0:BUFFER_COUNT-1];

	logic                 accumulator_valid;
	logic [BUF_IDX_W-1:0] accumulator_buf;
	logic                 compose_active;
	logic                 inter_enabled = 1'b0;
	logic                 inter_enabled_q;
	logic [1:0]           buffer_mode_q = EOF_VBL;

	always_ff @(posedge clk_sys) begin
		buffer_mode_q <= BUFFER_MODE;
		inter_enabled <= (inter_frame_mode != 2'd0);
	end

	logic                    has_display;
	logic                    has_drawing;
	logic                    has_drawn;
	logic                    has_dirty;
	logic                    has_clean;
	logic [BUFFER_COUNT-1:0] drawing_mask;
	logic [BUFFER_COUNT-1:0] drawn_mask;
	logic [BUFFER_COUNT-1:0] compose_busy;
	logic [BUFFER_COUNT-1:0] drawn_by_age;
	logic [BUFFER_COUNT-1:0] drawn_at_age [0:BUFFER_COUNT-1];
	logic [BUFFER_COUNT-1:0] oldest_drawn_onehot;
	logic [BUFFER_COUNT-1:0] newest_drawn_onehot;
	logic [BUF_IDX_W-1:0]    display_idx;
	logic [BUF_IDX_W-1:0]    oldest_drawn_idx;
	logic [BUF_IDX_W-1:0]    dirty_idx;
	logic [BUF_IDX_W-1:0]    clean_idx;
	logic                    dirty_found;
	logic                    clean_found;

	function automatic logic [BUFFER_COUNT-1:0] index_to_onehot(
		input logic [BUF_IDX_W-1:0] index
	);
		begin
			index_to_onehot        =   '0;
			index_to_onehot[index] = 1'b1;
		end
	endfunction

	function automatic logic [BUF_IDX_W-1:0] onehot_to_index(
		input logic [BUFFER_COUNT-1:0] onehot
	);
		begin
			onehot_to_index = '0;
			for (int i = 0; i < BUFFER_COUNT; i++) begin
				if (onehot[i]) onehot_to_index = BUF_IDX_W'(i);
			end
		end
	endfunction

	always_comb begin
		has_display  = 1'b0;
		has_drawing  = 1'b0;
		has_drawn    = 1'b0;
		has_dirty    = 1'b0;
		has_clean    = 1'b0;
		drawing_mask =   '0;
		drawn_mask   =   '0;
		display_idx  =   '0;
		dirty_idx    =   '0;
		clean_idx    =   '0;
		dirty_found  = 1'b0;
		clean_found  = 1'b0;

		for (int i = 0; i < BUFFER_COUNT; i++) begin
			// A retired source remains reserved until its last reader finishes.
			compose_busy[i] = compose_active &&
			                  ((compose_target_buf == BUF_IDX_W'(i)) ||
			                   (compose_has_source && (compose_source_buf == BUF_IDX_W'(i))));
			if (buf_state[i] == ST_DISPLAY) begin
				has_display = 1'b1;
				display_idx = BUF_IDX_W'(i);
			end

			if (buf_state[i] == ST_DRAWING) begin
				has_drawing     = 1'b1;
				drawing_mask[i] = 1'b1;
			end

			if (buf_state[i] == ST_DRAWN) begin
				has_drawn     = 1'b1;
				drawn_mask[i] = 1'b1;
			end

			if ((buf_state[i] == ST_DIRTY) && !compose_busy[i]) begin
				// Count a retired display as pending until readout releases its tilemap.
				has_dirty = 1'b1;
				if (!dirty_found && !(readout_hold && display_valid &&
				                      buf_display_out == BUF_IDX_W'(i))) begin
					dirty_found = 1'b1;
					dirty_idx   = BUF_IDX_W'(i);
				end
			end

			if ((buf_state[i] == ST_CLEAN) && !compose_busy[i]) begin
				has_clean = 1'b1;
				if (!clean_found) begin
					clean_found = 1'b1;
					clean_idx   = BUF_IDX_W'(i);
				end
			end
		end
	end

	always_comb begin
		for (int age = 0; age < BUFFER_COUNT; age++) begin
			drawn_at_age[age] = completion_order[age] & drawn_mask;
			drawn_by_age[age] = |drawn_at_age[age];
		end

		oldest_drawn_onehot =
			drawn_at_age[0] |
			({BUFFER_COUNT{~drawn_by_age[0]}}      & drawn_at_age[1]) |
			({BUFFER_COUNT{~(|drawn_by_age[1:0])}} & drawn_at_age[2]) |
			({BUFFER_COUNT{~(|drawn_by_age[2:0])}} & drawn_at_age[3]) |
			({BUFFER_COUNT{~(|drawn_by_age[3:0])}} & drawn_at_age[4]);

		newest_drawn_onehot =
			drawn_at_age[4] |
			({BUFFER_COUNT{~drawn_by_age[4]}}      & drawn_at_age[3]) |
			({BUFFER_COUNT{~(|drawn_by_age[4:3])}} & drawn_at_age[2]) |
			({BUFFER_COUNT{~(|drawn_by_age[4:2])}} & drawn_at_age[1]) |
			({BUFFER_COUNT{~(|drawn_by_age[4:1])}} & drawn_at_age[0]);

		oldest_drawn_idx = onehot_to_index(oldest_drawn_onehot);
	end

	logic [BUF_IDX_W-1:0]    internal_buf_draw;
	logic [BUF_IDX_W-1:0]    buf_display_reg;
	logic                    has_draw_buf_reg;
	logic                    display_valid_reg;
	(* preserve, dont_merge *)
	logic [BUFFER_COUNT-1:0] buf_draw_hot_reg;

	assign buf_draw        = internal_buf_draw;
	assign display_is_composed = display_valid_reg && buffer_is_composed[buf_display_reg];
	assign buf_display_out = buf_display_reg;
	assign buf_draw_hot    = buf_draw_hot_reg;
	assign display_valid   = display_valid_reg;
	assign compose_req     = compose_active;
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			buf_display_reg   <=   '0;
			has_draw_buf_reg  <= 1'b0;
			buf_draw_hot_reg  <=   '0;
			display_valid_reg <= 1'b0;
		end else begin
			if (!readout_hold) begin
				buf_display_reg   <= display_idx;
				display_valid_reg <= has_display;
			end
			has_draw_buf_reg <= has_drawing;
			buf_draw_hot_reg <= drawing_mask;
		end
	end

	logic                  flush_in_progress;
	logic                  flush_pending;
	logic                  wait_vbl_flush;
	logic [1:0]            display_settle_count;
	localparam logic [1:0] DISPLAY_SETTLE_CYCLES = 2'd3;

	// Keep queued pixels behind an EOF that closes the current draw buffer.
	wire publish_vbl = vbl_swap_req && !presentation_paused;
	wire   eof_flush  = eof_token_popped && (buffer_mode_q != VBL_ONLY);
	assign draw_ready = has_draw_buf_reg && !eof_flush && !flush_pending;

	// Keep one end event per drawing through the flush completion edge.
	assign draw_frame_end = has_drawing &&
	                        !flush_pending &&
	                        !flush_in_progress &&
	                        ((buffer_mode_q == VBL_ONLY) ? publish_vbl : eof_token_popped);

	wire inter_enable_rise  = inter_enabled && !inter_enabled_q;
	wire inter_enable_fall  = !inter_enabled && inter_enabled_q;
	wire evt_flush_complete = flush_in_progress && flush_done;

	// Let older compositions return to ST_DRAWN before selecting the newest drawing.
	wire select_vbl_promote_raw = publish_vbl && (buffer_mode_q == EOF_VBL) && !inter_enabled &&
	                                !inter_enable_fall && !compose_active;
	wire accumulator_idx_valid    = (accumulator_buf < BUF_IDX_W'(BUFFER_COUNT));
	wire evt_vbl_promote_raw      = select_vbl_promote_raw && has_drawn;
	wire evt_vbl_promote_composed =
	    publish_vbl
	    && (buffer_mode_q != EOF_ONLY)
	    && inter_enabled
	    && accumulator_valid
	    && accumulator_idx_valid
	    && (buf_state[accumulator_buf] == ST_COMPOSED);
	wire select_compose_start     = inter_enabled && !inter_enable_rise && !compose_active;
	wire evt_compose_start        = select_compose_start && has_drawn;
	wire evt_compose_complete     = compose_active && compose_done;
	wire evt_assign_draw          = !has_drawing && has_clean && !flush_in_progress;
	wire evt_clear_complete       = clear_req && clear_done;
	wire evt_clear_start          = !clear_req && dirty_found;
	wire select_drop_raw          = inter_enabled && compose_active && !has_drawing && !has_clean &&
	                                !has_dirty && !clear_req;
	wire evt_drop_raw             = select_drop_raw && has_drawn;

	logic [BUFFER_COUNT-1:0] completed_buffer_onehot;
	logic [BUFFER_COUNT-1:0] completed_order_position;
	always_comb begin
		completed_buffer_onehot = index_to_onehot(internal_buf_draw);
		for (int age = 0; age < BUFFER_COUNT; age++)
			completed_order_position[age] = |(completion_order[age] & completed_buffer_onehot);
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			buf_state[0] <= ST_DISPLAY;
			buf_state[1] <= ST_DRAWING;
			for (int i = 2; i < BUFFER_COUNT; i++)
				buf_state[i] <= ST_DIRTY;

			for (int i = 0; i < BUFFER_COUNT; i++) begin
				completion_order[i]   <= index_to_onehot(BUF_IDX_W'(i));
				buffer_is_composed[i] <= 1'b0;
			end

			internal_buf_draw          <= BUF_IDX_W'(1);
			flush_req                  <= 1'b0;
			flush_in_progress          <= 1'b0;
			flush_pending              <= 1'b0;
			wait_vbl_flush             <= 1'b0;
			// Prefetch the first two tile rows after reset, including a missed VBLANK.
			display_settle_count       <= DISPLAY_SETTLE_CYCLES;
			readout_frame_start        <= 1'b0;
			clear_req                  <= 1'b0;
			clear_buf_idx              <=   '0;
			compose_active             <= 1'b0;
			compose_source_buf         <=   '0;
			compose_target_buf         <=   '0;
			compose_has_source         <= 1'b0;
			compose_source_is_composed <= 1'b0;
			accumulator_valid          <= 1'b0;
			accumulator_buf            <=   '0;
			inter_enabled_q            <= inter_enabled;
			raw_frame_dropped          <= 1'b0;
			raw_frame_dropped_buf      <=   '0;
		end else begin
			inter_enabled_q     <= inter_enabled;
			raw_frame_dropped   <= evt_drop_raw;
			readout_frame_start <= 1'b0;

			// Restart row-zero prefetch on every scan, including repeats during pause.
			if (vbl_swap_req) begin
				if (!presentation_paused && (buffer_mode_q == VBL_ONLY) && !inter_enabled &&
				    has_drawing && !evt_flush_complete) begin
					wait_vbl_flush       <= 1'b1;
					display_settle_count <= 2'd0;
				end else begin
					wait_vbl_flush       <= 1'b0;
					display_settle_count <= DISPLAY_SETTLE_CYCLES;
				end
			end else if (wait_vbl_flush && evt_flush_complete) begin
				wait_vbl_flush       <= 1'b0;
				display_settle_count <= DISPLAY_SETTLE_CYCLES;
			end else if (display_settle_count != 2'd0) begin
				display_settle_count <= display_settle_count - 1'b1;
				if (display_settle_count == 2'd1) readout_frame_start <= 1'b1;
			end

			if (evt_drop_raw) raw_frame_dropped_buf <= oldest_drawn_idx;

			// VBL-only mode records the drawing's age at this boundary.
			// EOF modes record it when the cache accepts the EOF token.
			if (draw_frame_end) flush_pending <= 1'b1;

			if (evt_flush_complete) begin
				flush_req         <= 1'b0;
				flush_in_progress <= 1'b0;
			end else if (!flush_in_progress && flush_pending) begin
				flush_req         <= 1'b1;
				flush_in_progress <= 1'b1;
				flush_pending     <= 1'b0;
			end

			for (int i = 0; i < BUFFER_COUNT; i++) begin
				if (evt_compose_complete && (BUF_IDX_W'(i) == compose_target_buf)) begin
					if (!inter_enabled)
						buf_state[i] <= ST_DRAWN;
					else
						buf_state[i] <= (buffer_mode_q == EOF_ONLY) ? ST_DISPLAY : ST_COMPOSED;
				end else if (evt_compose_complete &&
				             inter_enabled &&
				             (buffer_mode_q == EOF_ONLY) &&
				             (buf_state[i] == ST_DISPLAY)) begin
					buf_state[i] <= ST_DIRTY;
				end else if (evt_compose_complete && compose_has_source &&
				             (BUF_IDX_W'(i) == compose_source_buf) &&
				             (buf_state[i] == ST_COMPOSED) &&
				             !evt_vbl_promote_composed) begin
					buf_state[i] <= ST_DIRTY;
				end else if (inter_enable_fall && (buf_state[i] == ST_COMPOSED) &&
				             !compose_busy[i]) begin
					// Only idle frames rejoin the queue. An active source retires with its target.
					buf_state[i] <= ST_DRAWN;
				end else if (evt_vbl_promote_composed && (BUF_IDX_W'(i) == accumulator_buf)) begin
					buf_state[i] <= ST_DISPLAY;
				end else if (evt_vbl_promote_composed && (buf_state[i] == ST_DISPLAY)) begin
					buf_state[i] <= ST_DIRTY;
				end else if (select_vbl_promote_raw && newest_drawn_onehot[i]) begin
					buf_state[i] <= ST_DISPLAY;
				end else if (evt_vbl_promote_raw && (buf_state[i] == ST_DISPLAY)) begin
					buf_state[i] <= ST_DIRTY;
				end else if (evt_flush_complete && (BUF_IDX_W'(i) == internal_buf_draw)) begin
					buf_state[i] <= inter_enabled ?
					                ST_DRAWN :
					                ((buffer_mode_q == EOF_VBL) ? ST_DRAWN : ST_DISPLAY);
				end else if (evt_flush_complete && !inter_enabled &&
				             (buffer_mode_q != EOF_VBL) &&
				             (buf_state[i] == ST_DISPLAY)) begin
					buf_state[i] <= ST_DIRTY;
				end else if (select_compose_start && oldest_drawn_onehot[i]) begin
					buf_state[i] <= ST_COMPOSING;
				end else if (!inter_enabled && (buf_state[i] == ST_DRAWN) &&
				             ((buffer_mode_q != EOF_VBL) || evt_flush_complete ||
				              evt_vbl_promote_raw)) begin
					buf_state[i] <= ST_DIRTY;
				end else if (select_drop_raw && oldest_drawn_onehot[i]) begin
					buf_state[i] <= ST_DIRTY;
				end else if (evt_assign_draw && (BUF_IDX_W'(i) == clean_idx)) begin
					buf_state[i] <= ST_DRAWING;
				end else if (evt_clear_complete && (BUF_IDX_W'(i) == clear_buf_idx)) begin
					buf_state[i] <= ST_CLEAN;
				end else if (evt_clear_start && (BUF_IDX_W'(i) == dirty_idx)) begin
					buf_state[i] <= ST_CLEARING;
				end
			end

			if (evt_flush_complete) begin
				case (completed_order_position)
					5'b00001: begin
						completion_order[0] <= completion_order[1];
						completion_order[1] <= completion_order[2];
						completion_order[2] <= completion_order[3];
						completion_order[3] <= completion_order[4];
						completion_order[4] <= completed_buffer_onehot;
					end
					5'b00010: begin
						completion_order[1] <= completion_order[2];
						completion_order[2] <= completion_order[3];
						completion_order[3] <= completion_order[4];
						completion_order[4] <= completed_buffer_onehot;
					end
					5'b00100: begin
						completion_order[2] <= completion_order[3];
						completion_order[3] <= completion_order[4];
						completion_order[4] <= completed_buffer_onehot;
					end
					5'b01000: begin
						completion_order[3] <= completion_order[4];
						completion_order[4] <= completed_buffer_onehot;
					end
					default:  begin
					end
				endcase
			end

			if (evt_compose_start) begin
				compose_active             <= 1'b1;
				compose_target_buf         <= oldest_drawn_idx;
				compose_source_buf         <= accumulator_buf;
				compose_has_source         <= accumulator_valid;
				compose_source_is_composed <= accumulator_valid && accumulator_idx_valid &&
				                              buffer_is_composed[accumulator_buf];
			end else if (evt_compose_complete) begin
				compose_active <= 1'b0;
			end

			if (evt_compose_complete) begin
				accumulator_valid <= inter_enabled;
				if (inter_enabled) accumulator_buf <= compose_target_buf;
			end else if (inter_enable_rise) begin
				accumulator_valid <= has_display;
				accumulator_buf   <= display_idx;
			end else if (inter_enable_fall) begin
				accumulator_valid <= 1'b0;
			end

			if (evt_compose_complete) buffer_is_composed[compose_target_buf] <= 1'b1;
			if (evt_assign_draw)      buffer_is_composed[clean_idx]          <= 1'b0;
			if (evt_clear_complete)   buffer_is_composed[clear_buf_idx]      <= 1'b0;

			if (evt_assign_draw) internal_buf_draw <= clean_idx;

			if (evt_clear_complete) begin
				clear_req <= 1'b0;
			end else if (evt_clear_start) begin
				clear_req     <= 1'b1;
				clear_buf_idx <= dirty_idx;
			end
		end
	end

endmodule
`default_nettype wire

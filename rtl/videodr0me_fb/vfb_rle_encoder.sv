// ============================================================================
// Line-local RLE encoder for post-decay display words.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// {1'b1, pixel[14:0]} emits one literal pixel.
// {3'd0, op[1:0], count_m1[10:0]} emits 1..2048 black pixels (00)
// or repeats the previous pixel (01). The repeat reference starts at black.
// token_eol marks the final token separately.
// line_end marks the first pixel enable of horizontal blanking, with pixel_valid low.
// ============================================================================

`default_nettype none

module vfb_rle_encoder (
	input  wire         clk_sys,
	input  wire         reset,
	input  wire         frame_restart,

	input  wire         pixel_valid,
	input  wire  [15:0] canonical_in,
	input  wire         line_end,

	output logic        token_valid,
	input  wire         token_ready,
	output logic [15:0] token_data,
	output logic        token_eol,

	// Sticky until reset. A black_gap or blocked run close sets overflow,
	// even when the final run is accepted on retry.
	output logic        overflow
);

	localparam integer RUN_FIFO_DEPTH = 16;
	localparam integer RUN_FIFO_AW    = $clog2(RUN_FIFO_DEPTH);

	typedef struct packed {
		logic        eol;
		logic [12:0] count;
		logic [15:0] sample;
	} run_entry_t;

	typedef enum logic [1:0] {
		EMIT_IDLE,
		EMIT_BLACK,
		EMIT_COLOR,
		EMIT_REPEAT
	} emit_state_t;

	function automatic logic [15:0] canonicalize(input logic [15:0] sample);
		canonicalize = {1'b0, sample[14:0]};
	endfunction

	function automatic logic [10:0] count_m1_2048(input logic [12:0] count);
		count_m1_2048 = (count >= 13'd2048) ? 11'h7ff : count[10:0] - 11'd1;
	endfunction

	logic        input_valid;
	logic [15:0] input_sample;
	logic        input_line_end;
	logic        run_valid;
	logic [15:0] run_sample;
	logic [12:0] run_count;
	logic [6:0]  deferred_eols;

	(* ramstyle = "logic" *) run_entry_t run_fifo [0:RUN_FIFO_DEPTH-1];
	logic [RUN_FIFO_AW:0]   run_fifo_used;
	logic [RUN_FIFO_AW-1:0] run_fifo_rd_ptr;
	logic [RUN_FIFO_AW-1:0] run_fifo_wr_ptr;
	logic                   pending_valid;
	run_entry_t             pending_entry;
	logic                   prefetch_valid;
	run_entry_t             prefetch_entry;

	emit_state_t emit_state;
	logic [15:0] emit_sample;
	logic [12:0] emit_remaining;
	logic        emit_eol;

	run_entry_t run_fifo_head;
	run_entry_t start_entry;
	run_entry_t completed_run;

	wire run_fifo_empty    = (run_fifo_used == 0);
	wire run_fifo_full     = (run_fifo_used == RUN_FIFO_DEPTH);
	wire emit_can_write    = !token_valid || token_ready;
	wire emit_busy         = (emit_state != EMIT_IDLE);
	wire emit_finishes     = emit_can_write && emit_busy &&
	                         (((emit_state == EMIT_COLOR) && (emit_remaining == 13'd1)) ||
	                          ((emit_state != EMIT_COLOR) && (emit_remaining <= 13'd2048)));
	wire emit_available    = !emit_busy || emit_finishes;
	wire run_fifo_pop      = !prefetch_valid && !run_fifo_empty;
	wire start_prefetch    = emit_available && prefetch_valid;
	wire start_fifo_head   = emit_available && !prefetch_valid && run_fifo_pop;
	wire start_emit        = start_prefetch || start_fifo_head;
	wire run_fifo_can_push = !run_fifo_full || run_fifo_pop;
	wire run_fifo_push     = pending_valid && run_fifo_can_push;
	wire pending_ready     = !pending_valid || run_fifo_can_push;
	wire emit_deferred_eol = pending_ready && (deferred_eols != 0);
	wire run_ready         = pending_ready && (deferred_eols == 0);

	// If a color change extends a blocked run, the entire open run becomes black.
	// Counting the new pixel keeps later pixels at their original X positions.
	wire black_gap          = input_valid && run_valid &&
	                          (input_sample != run_sample) && !run_ready;
	wire pixel_extends_run  = input_valid && run_valid &&
	                          ((input_sample == run_sample) || !run_ready) &&
	                          (run_count < 13'd4096);
	wire pixel_finishes_run = input_valid && run_valid && !pixel_extends_run;
	wire line_finishes_run  = input_line_end && run_valid;
	wire run_close_request  = pixel_finishes_run || line_finishes_run;

	// Retry the final run during horizontal blanking. At the first pixel of the
	// next line, count any EOL still pending. Up to 127 EOLs can wait.
	// Emitting one frees a slot for another on the same clock.
	wire retry_eol        = line_finishes_run && !run_ready;
	wire defer_eol        = retry_eol && pixel_valid &&
	                        (deferred_eols != 7'd127 || emit_deferred_eol);
	wire run_close_accept = run_close_request && (run_ready || defer_eol);

	assign run_fifo_head = run_fifo[run_fifo_rd_ptr];
	assign start_entry   = prefetch_valid ? prefetch_entry : run_fifo_head;
	assign completed_run = '{eol: line_finishes_run, count: run_count, sample: run_sample};

	always_ff @(posedge clk_sys) begin
		if (reset || frame_restart) begin
			token_valid <=  1'b0;
			token_data  <= 16'd0;
			token_eol   <=  1'b0;
			// Capture pixel zero while discarding outstanding work from the previous frame.
			input_valid     <= !reset && pixel_valid;
			input_sample    <= reset ? 16'd0 : canonicalize(canonical_in);
			input_line_end  <=  1'b0;
			run_valid       <=  1'b0;
			run_sample      <= 16'd0;
			run_count       <= 13'd0;
			deferred_eols   <=  7'd0;
			run_fifo_used   <=    '0;
			run_fifo_rd_ptr <=    '0;
			run_fifo_wr_ptr <=    '0;
			pending_valid   <=  1'b0;
			pending_entry   <=    '0;
			prefetch_valid  <=  1'b0;
			prefetch_entry  <=    '0;
			emit_state      <= EMIT_IDLE;
			emit_sample     <= 16'd0;
			emit_remaining  <= 13'd0;
			emit_eol        <=  1'b0;
			if (reset) overflow <= 1'b0;
		end else begin
			input_valid    <= pixel_valid;
			input_sample   <= canonicalize(canonical_in);
			input_line_end <= line_end || (retry_eol && !pixel_valid);

			if (token_valid && token_ready) token_valid <= 1'b0;

			if (emit_busy && emit_can_write) begin
				token_valid <= 1'b1;
				case (emit_state)
					EMIT_BLACK:  begin
						token_data <= {3'd0, 2'b00, count_m1_2048(emit_remaining)};
						if (emit_remaining > 13'd2048) begin
							emit_remaining <= emit_remaining - 13'd2048;
							token_eol      <= 1'b0;
						end else begin
							emit_state <= EMIT_IDLE;
							token_eol  <= emit_eol;
						end
					end

					EMIT_COLOR:  begin
						token_data <= {1'b1, emit_sample[14:0]};
						if (emit_remaining > 13'd1) begin
							emit_remaining <= emit_remaining - 13'd1;
							emit_state     <= EMIT_REPEAT;
							token_eol      <= 1'b0;
						end else begin
							emit_state <= EMIT_IDLE;
							token_eol  <= emit_eol;
						end
					end

					EMIT_REPEAT: begin
						token_data <= {3'd0, 2'b01, count_m1_2048(emit_remaining)};
						if (emit_remaining > 13'd2048) begin
							emit_remaining <= emit_remaining - 13'd2048;
							token_eol      <= 1'b0;
						end else begin
							emit_state <= EMIT_IDLE;
							token_eol  <= emit_eol;
						end
					end

					default:     begin
						token_valid <=  1'b0;
						token_data  <= 16'd0;
						token_eol   <=  1'b0;
						emit_state  <= EMIT_IDLE;
					end
				endcase
			end

			if (start_emit) begin
				emit_sample    <= start_entry.sample;
				emit_remaining <= start_entry.count;
				emit_eol       <= start_entry.eol;
				emit_state     <= (start_entry.sample == 0) ? EMIT_BLACK : EMIT_COLOR;
			end

			if (start_prefetch) prefetch_valid <= 1'b0;
			if (run_fifo_pop) begin
				if (!start_fifo_head) begin
					prefetch_entry <= run_fifo_head;
					prefetch_valid <= 1'b1;
				end
				run_fifo_rd_ptr <= run_fifo_rd_ptr + 1'b1;
			end
			if (run_fifo_push) begin
				run_fifo[run_fifo_wr_ptr] <= pending_entry;
				run_fifo_wr_ptr           <= run_fifo_wr_ptr + 1'b1;
			end
			case ({run_fifo_push, run_fifo_pop})
				2'b10:   run_fifo_used <= run_fifo_used + 1'b1;
				2'b01:   run_fifo_used <= run_fifo_used - 1'b1;
				default: run_fifo_used <= run_fifo_used;
			endcase

			case ({defer_eol, emit_deferred_eol})
				2'b10:   deferred_eols <= deferred_eols + 1'b1;
				2'b01:   deferred_eols <= deferred_eols - 1'b1;
				default: ;
			endcase

			// Emit deferred EOLs before the current run. One black pixel carries each EOL.
			// After line_done, vfb_sdram_delay blanks the rest of that line.
			// The next line_start takes priority over a late completion pulse.
			if (pending_ready) begin
				pending_valid <= emit_deferred_eol || run_close_request;
				if (emit_deferred_eol)
					pending_entry <= '{eol: 1'b1, count: 13'd1, sample: 16'd0};
				else if (run_close_request)
					pending_entry <= completed_run;
			end
			if (black_gap || (run_close_request && !run_ready)) overflow <= 1'b1;

			if (line_finishes_run && run_close_accept) begin
				run_valid <=  1'b0;
				run_count <= 13'd0;
			end

			if (input_valid) begin
				if (!run_valid) begin
					run_valid  <= 1'b1;
					run_sample <= input_sample;
					run_count  <= 13'd1;
				end else if (pixel_extends_run) begin
					run_count <= run_count + 1'b1;
					if (black_gap) run_sample <= 16'd0;
				end else begin
					run_valid  <= 1'b1;
					run_sample <= input_sample;
					run_count  <= 13'd1;
				end
			end
		end
	end

endmodule

`default_nettype wire

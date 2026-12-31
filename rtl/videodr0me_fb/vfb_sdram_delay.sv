// ============================================================================
// RLE-compressed scanline delay in the MiSTer SDRAM.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Post-decay display words are encoded into independent 8 KiB line slots.
// Readout passes through current horizontal timing and restores vertical sync
// and blanking from the delayed line.
// ============================================================================

`default_nettype none

module vfb_sdram_delay #(
	parameter integer SDRAM_MHZ       = 125,
	parameter integer SLOT_COUNT      = 128,
	parameter integer FIFO_DEPTH      = 512, // Write FIFO depth in 32-bit SDRAM pairs
	parameter integer READ_FIFO_DEPTH = 512  // Read FIFO capacity in 16-bit codec words
) (
	input  wire         clk_sys,
	input  wire         reset,
	input  wire         controller_reset, // Separate SDRAM reset register aligned with reset.
	input  wire         ce_pix,
	input  wire  [11:0] line_delay,

	input  wire  [15:0] CANONICAL_IN,
	input  wire         VGA_HS_IN,
	input  wire         VGA_VS_IN,
	input  wire         VGA_HBLANK_IN,
	input  wire         VGA_VBLANK_IN,

	output logic [15:0] CANONICAL_OUT,
	output logic        VGA_HS_OUT,
	output logic        VGA_VS_OUT,
	output logic        VGA_HBLANK_OUT,
	output logic        VGA_VBLANK_OUT,

	input  wire  [15:0] sdram_data_in,
	output logic [15:0] sdram_data_out,
	output logic        sdram_data_oe,
	output logic        sdram_cke,
	output logic        sdram_cs,
	output logic        sdram_ras,
	output logic        sdram_cas,
	output logic        sdram_we,
	output logic [1:0]  sdram_dqm,
	output logic [12:0] sdram_addr,
	output logic [1:0]  sdram_ba,

	output logic        overflow,
	output logic        underflow,
	output logic        init_done
);

	localparam integer SLOT_BYTES   = 8192;
	localparam integer SLOT_W       = $clog2(SLOT_COUNT);
	localparam integer FIFO_AW      = $clog2(FIFO_DEPTH);
	localparam integer READ_FIFO_AW = $clog2(READ_FIFO_DEPTH);
	localparam integer MAX_WORDS    = SLOT_BYTES / 2;
	localparam integer MAX_PAIRS    = SLOT_BYTES / 4;
	localparam integer WORD_W       = $clog2(MAX_WORDS);
	localparam integer PAIR_W       = $clog2(MAX_PAIRS);
	localparam integer WRITE_FIFO_W = 1 + SLOT_W + PAIR_W + 32;
	// READ_FIFO_DEPTH counts 16-bit codec words; storage holds half as many
	// 32-bit SDRAM response entries.
	localparam integer READ_PAIR_FIFO_DEPTH = READ_FIFO_DEPTH / 2;
	localparam integer READ_PAIR_FIFO_AW    = $clog2(READ_PAIR_FIFO_DEPTH);
	localparam integer READ_FIFO_W          = 34;
	localparam integer READ_DESC_DEPTH      =  4;
	localparam integer READ_DESC_AW         = $clog2(READ_DESC_DEPTH);
	localparam [5:0]   ARB_QUOTA            = 6'd32;
	localparam integer WRITE_URGENT_LEVEL   = (FIFO_DEPTH > 128) ? (FIFO_DEPTH - 64)
	                                                             : (FIFO_DEPTH - 8);
	localparam integer READ_URGENT_LEVEL    = (READ_PAIR_FIFO_DEPTH > 128) ?
	                                          64 :
	                                          (READ_PAIR_FIFO_DEPTH / 4);
	localparam integer WRITE_READY_MARGIN   = (FIFO_DEPTH > 16) ? 8 : (FIFO_DEPTH > 8) ? 4 : 1;

	initial begin
		if (SLOT_COUNT < 4 || (SLOT_COUNT & (SLOT_COUNT - 1)) != 0)
			$error("vfb_sdram_delay SLOT_COUNT must be a power of two and at least four");
		if ((FIFO_DEPTH & (FIFO_DEPTH - 1)) != 0)
			$error("vfb_sdram_delay FIFO_DEPTH must be a power of two");
		if ((READ_FIFO_DEPTH & (READ_FIFO_DEPTH - 1)) != 0)
			$error("vfb_sdram_delay READ_FIFO_DEPTH must be a power of two");
		if (FIFO_DEPTH < 16) $error("vfb_sdram_delay write FIFO must have at least 16 entries");
		if (READ_FIFO_DEPTH < 8)
			$error("vfb_sdram_delay READ_FIFO_DEPTH must be at least eight");
		if ((READ_DESC_DEPTH & (READ_DESC_DEPTH - 1)) != 0)
			$error("vfb_sdram_delay READ_DESC_DEPTH must be a power of two");
	end

	// Detect lines and encode display words.
	logic              hblank_d;
	logic              line_had_pixels;
	logic              line_vsync;
	logic              line_vblank;
	logic [15:0]       line_sequence;
	logic [SLOT_W-1:0] encode_slot;
	logic [WORD_W-1:0] encode_word_index;

	wire active_pixel = ce_pix && !VGA_HBLANK_IN && !VGA_VBLANK_IN;
	wire line_start   = ce_pix && hblank_d && !VGA_HBLANK_IN;
	wire line_end     = ce_pix && !hblank_d && VGA_HBLANK_IN;

	always_ff @(posedge clk_sys) begin
		if (reset)
			hblank_d <= 1'b1;
		else if (ce_pix)
			hblank_d <= VGA_HBLANK_IN;
	end

	// synthesis translate_off
	always @(posedge clk_sys) begin
		// Lookup leads display by two lines. The writer needs the preceding line to finish.
		if (!reset && line_start &&
		    ((line_delay < 12'd3) || ({4'd0, line_delay} >= 16'(SLOT_COUNT)))) begin
			$error("vfb_sdram_delay line_delay (%0d) out of range [3, %0d]",
			       line_delay, SLOT_COUNT - 1);
		end
	end
	// synthesis translate_on

	logic blank_finalize_pending;
	// line_vblank still describes the preceding line at the first active pixel.
	wire resume_active = line_start && active_pixel && line_vblank;

	logic        enc_token_valid;
	logic        enc_token_ready;
	logic [15:0] enc_token_data;
	logic        enc_token_eol;
	logic        enc_overflow;

	vfb_rle_encoder encoder (
		.clk_sys(clk_sys),
		.reset(reset),
		.frame_restart(resume_active),
		.pixel_valid(active_pixel),
		.canonical_in(CANONICAL_IN),
		.line_end(line_end),
		.token_valid(enc_token_valid),
		.token_ready(enc_token_ready),
		.token_data(enc_token_data),
		.token_eol(enc_token_eol),
		.overflow(enc_overflow)
	);

	// Queue each 32-bit pair with its slot, pair index and EOL flag so writes
	// can start before line end. Only the pair is stored in SDRAM.
	// The reader derives EOL from the word count in the line descriptor.
	logic                    write_fifo_empty;
	logic [WRITE_FIFO_W-1:0] write_fifo_data;
	logic [FIFO_AW:0]        write_fifo_used;
	logic                    pack_pending_valid;
	logic [15:0]             pack_pending_word;
	logic [PAIR_W-1:0]       pack_pending_pair_index;
	logic [SLOT_W-1:0]       pack_pending_slot;
	logic                    write_fifo_room_q;
	logic                    encoder_fifo_room_q;
	logic                    write_pair_valid_q;
	logic [WRITE_FIFO_W-1:0] write_pair_data_q;
	wire                     enc_packet_accept = enc_token_valid && enc_token_ready;
	wire                     write_pair_accept = enc_packet_accept &&
	                                             (pack_pending_valid || enc_token_eol);
	wire                     write_fifo_push   = write_pair_valid_q;
	logic [31:0]             write_fifo_pair_data;
	logic [PAIR_W-1:0]       write_fifo_pair_index;
	logic [SLOT_W-1:0]       write_fifo_pair_slot;
	logic                    write_fifo_pair_eol;
	wire  [WRITE_FIFO_W-1:0] write_pair_data            = {write_fifo_pair_eol,
	                                                       write_fifo_pair_slot,
	                                                       write_fifo_pair_index,
	                                                       write_fifo_pair_data};
	wire  [WORD_W:0]         encoded_words_after_packet = {1'b0, encode_word_index} +
	                                                      {{WORD_W{1'b0}}, 1'b1};
	wire                     write_fifo_pop;
	logic                    write_head_valid;
	logic                    write_head_eol;
	logic [SLOT_W-1:0]       write_head_slot;
	logic [PAIR_W-1:0]       write_head_index;
	logic [31:0]             write_head_data;
	wire                     write_head_consume;

	always_comb begin
		write_fifo_pair_data  = 32'd0;
		write_fifo_pair_index = encode_word_index[WORD_W-1:1];
		write_fifo_pair_slot  = encode_slot;
		write_fifo_pair_eol   = 1'b0;

		if (pack_pending_valid) begin
			write_fifo_pair_data  = {enc_token_data, pack_pending_word};
			write_fifo_pair_index = pack_pending_pair_index;
			write_fifo_pair_slot  = pack_pending_slot;
			write_fifo_pair_eol   = enc_token_eol;
		end else begin
			write_fifo_pair_data = {16'd0, enc_token_data};
			write_fifo_pair_eol  = enc_token_eol;
		end
	end

	// Reserve the blank descriptor and frame restart clocks. Previously accepted pairs
	// still reach the write FIFO through write_pair_valid_q.
	assign enc_token_ready = !blank_finalize_pending && !resume_active &&
	                         (!(pack_pending_valid || enc_token_eol) || encoder_fifo_room_q);

	vfb_sync_fifo #(
		.WIDTH(WRITE_FIFO_W),
		.DEPTH(FIFO_DEPTH)
	) write_fifo (
		.clk_sys(clk_sys),
		.reset(reset),
		.wr_en(write_fifo_push),
		.wr_data(write_pair_data_q),
		.full(),
		.rd_en(write_fifo_pop),
		.rd_data(write_fifo_data),
		.empty(write_fifo_empty),
		.used(write_fifo_used)
	);

	// Register available-space checks and reserve room for accepted encoder
	// data that has not reached the FIFO yet.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			write_fifo_room_q   <= 1'b0;
			encoder_fifo_room_q <= 1'b0;
			write_pair_valid_q  <= 1'b0;
		end else begin
			write_fifo_room_q   <= (write_fifo_used < (FIFO_DEPTH - WRITE_READY_MARGIN));
			encoder_fifo_room_q <= write_fifo_room_q;
			write_pair_valid_q  <= write_pair_accept;
			if (write_pair_accept) write_pair_data_q <= write_pair_data;
		end
	end

	assign write_fifo_pop = !write_fifo_empty && (!write_head_valid || write_head_consume);

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			write_head_valid <=  1'b0;
			write_head_eol   <=  1'b0;
			write_head_slot  <=    '0;
			write_head_index <=    '0;
			write_head_data  <= 32'd0;
		end else begin
			if (write_fifo_pop) begin
				write_head_valid <= 1'b1;
				write_head_eol   <= write_fifo_data[WRITE_FIFO_W-1];
				write_head_slot  <= write_fifo_data[WRITE_FIFO_W-2 -: SLOT_W];
				write_head_index <= write_fifo_data[31+PAIR_W:32];
				write_head_data  <= write_fifo_data[31:0];
			end else if (write_head_consume) begin
				write_head_valid <= 1'b0;
			end
		end
	end

	// Line descriptors
	logic [WORD_W:0] descriptor_words [0:SLOT_COUNT-1];
	logic            descriptor_vsync [0:SLOT_COUNT-1];
	logic            descriptor_vblank [0:SLOT_COUNT-1];
	logic            descriptor_valid [0:SLOT_COUNT-1];
	logic            descriptor_written [0:SLOT_COUNT-1];

	logic              finalize_pending;
	logic [SLOT_W-1:0] blank_finalize_slot;
	logic              blank_finalize_vsync;
	logic              blank_finalize_vblank;
	logic              descriptor_lookup_pending;
	logic              descriptor_lookup_warmed;
	(* maxfan = 32 *)
	logic [SLOT_W-1:0] descriptor_lookup_slot;
	logic              descriptor_apply_pending;
	logic              descriptor_apply_warmed;
	logic [SLOT_W-1:0] descriptor_apply_slot;
	logic [WORD_W:0]   descriptor_apply_words;
	logic              descriptor_apply_vsync;
	logic              descriptor_apply_vblank;
	logic              descriptor_apply_valid;
	logic              descriptor_apply_written;

	// Look up the descriptor after line N. At the start of N+1 it moves
	// from prefetch_line to pending_line, leaving one full line to fetch
	// the data for N+2.
	typedef struct packed {
		logic valid;
		logic vsync;
		logic vblank;
	} line_timing_t;

	localparam line_timing_t LINE_TIMING_IDLE = '{
		valid:  1'b0,
		vsync:  1'b1,
		vblank: 1'b1
	};

	line_timing_t prefetch_line;
	line_timing_t pending_line;
	line_timing_t output_line;

	// Keep history valid across the 16-bit sequence wrap. Grid changes take effect
	// at the end of line 191, after the longest delay (87 lines) has filled.
	// An unwritten descriptor blanks its line and flags underflow once warm.
	logic [15:0] delayed_sequence;
	always_comb
		delayed_sequence = line_sequence + 16'd2 - {4'd0, line_delay};
	wire  [SLOT_W-1:0] delayed_slot = delayed_sequence[SLOT_W-1:0];
	logic              delay_warmed_r;
	wire               delay_warmed_now = (line_sequence + 16'd2 >= {4'd0, line_delay});
	wire               delay_warmed     = delay_warmed_r || delay_warmed_now;

	// Release queued data from a damaged frame only while the displayed,
	// pending and prefetched lines all belong to vertical blanking.
	logic discard_read_data;
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			discard_read_data <= 1'b0;
		end else begin
			discard_read_data <= output_line.valid && output_line.vblank &&
			                     pending_line.valid && pending_line.vblank &&
			                     prefetch_line.valid && prefetch_line.vblank;
		end
	end
	wire read_path_reset = reset || discard_read_data;

	// Read compressed data and decode it.
	logic                       read_fifo_full;
	logic                       read_fifo_empty;
	logic [READ_FIFO_W-1:0]     read_fifo_data;
	logic [READ_PAIR_FIFO_AW:0] read_fifo_used;
	logic                       read_fifo_push;
	logic                       read_fifo_pop;
	logic [READ_FIFO_W-1:0]     read_fifo_write_data;

	vfb_sync_fifo #(
		.WIDTH(READ_FIFO_W),
		.DEPTH(READ_PAIR_FIFO_DEPTH)
	) read_fifo (
		.clk_sys(clk_sys),
		.reset(read_path_reset),
		.wr_en(read_fifo_push),
		.wr_data(read_fifo_write_data),
		.full(read_fifo_full),
		.rd_en(read_fifo_pop),
		.rd_data(read_fifo_data),
		.empty(read_fifo_empty),
		.used(read_fifo_used)
	);

	logic                  read_active;
	logic [SLOT_W-1:0]     read_slot;
	logic [WORD_W:0]       read_word_count;
	logic [PAIR_W:0]       read_pair_count;
	logic [PAIR_W:0]       read_issue_index;
	logic [PAIR_W:0]       read_response_index;
	logic [READ_FIFO_AW:0] read_outstanding;

	logic [SLOT_W-1:0]       read_desc_slot [0:READ_DESC_DEPTH-1];
	logic [WORD_W:0]         read_desc_words [0:READ_DESC_DEPTH-1];
	logic [READ_DESC_AW-1:0] read_desc_wr_ptr;
	logic [READ_DESC_AW-1:0] read_desc_rd_ptr;
	logic [READ_DESC_AW:0]   read_desc_used;

	logic              issue_valid;
	logic              issue_read;
	logic              issue_write;
	logic [31:0]       issue_addr;
	logic [31:0]       issue_wdata;
	logic              issue_write_eol;
	logic [SLOT_W-1:0] issue_write_slot;
	logic              issue_load;

	wire read_engine_idle             = !read_active && (read_outstanding == 0) &&
	                                    !(issue_valid && issue_read);
	wire descriptor_apply_ok          = descriptor_apply_pending && descriptor_apply_warmed &&
	                                    descriptor_apply_valid && descriptor_apply_written;
	wire descriptor_apply_read_needed = descriptor_apply_ok && (descriptor_apply_words != 0);

	wire                  read_desc_pop            = read_engine_idle && (read_desc_used != 0);
	wire [READ_DESC_AW:0] read_desc_used_after_pop = read_desc_used -
	                                                 {{READ_DESC_AW{1'b0}}, read_desc_pop};
	wire                  read_desc_can_push       = (read_desc_used_after_pop < READ_DESC_DEPTH);
	wire                  read_desc_push           = descriptor_apply_read_needed &&
	                                                 !(read_engine_idle &&
	                                                   (read_desc_used == 0)) &&
	                                                 read_desc_can_push;
	wire                  read_desc_overflow       = descriptor_apply_read_needed &&
	                                                 !(read_engine_idle &&
	                                                   (read_desc_used == 0)) &&
	                                                 !read_desc_can_push;
	wire                  read_start_direct        = descriptor_apply_read_needed &&
	                                                 read_engine_idle && (read_desc_used == 0);
	wire                  read_start_queued        = read_desc_pop;
	wire                  read_start               = read_start_direct || read_start_queued;
	wire [SLOT_W-1:0]     read_start_slot          = read_start_queued ?
	                                                 read_desc_slot[read_desc_rd_ptr] :
	                                                 descriptor_apply_slot;
	wire [WORD_W:0]       read_start_words         = read_start_queued ?
	                                                 read_desc_words[read_desc_rd_ptr] :
	                                                 descriptor_apply_words;

	logic [15:0] decoded_canonical;
	logic        decoded_line_done;
	logic        decoder_underflow;
	logic        decoder_token_ready;
	// Four words cover two SDRAM responses and absorb response/token phasing.
	logic [63:0] decoder_words;
	logic [3:0]  decoder_word_eol;
	logic [2:0]  decoder_word_count;
	logic [63:0] decoder_words_next;
	logic [3:0]  decoder_word_eol_next;
	logic [2:0]  decoder_word_count_next;

	wire decoder_token_valid  = (decoder_word_count != 0);
	wire decoder_token_accept = decoder_token_valid && decoder_token_ready;
	wire decoder_token_eol    = decoder_word_eol[0];

	wire       read_pair_high_valid       = read_fifo_data[32];
	wire       read_pair_eol              = read_fifo_data[33];
	wire [2:0] read_pair_words            = read_pair_high_valid ? 3'd2 : 3'd1;
	wire [2:0] decoder_words_after_accept = decoder_word_count -
	                                        (decoder_token_accept ? 3'd1 : 3'd0);

	assign read_fifo_pop = !read_fifo_empty &&
	                       (decoder_words_after_accept + read_pair_words <= 3'd4);

	always_comb begin
		decoder_words_next      = decoder_words;
		decoder_word_eol_next   = decoder_word_eol;
		decoder_word_count_next = decoder_word_count;

		if (decoder_token_accept) begin
			decoder_words_next      = {16'd0, decoder_words[63:16]};
			decoder_word_eol_next   = {1'b0, decoder_word_eol[3:1]};
			decoder_word_count_next = decoder_word_count - 1'b1;
		end

		if (read_fifo_pop) begin
			case (decoder_word_count_next)
				3'd0:    begin
					decoder_words_next[15:0] = read_fifo_data[15:0];
					decoder_word_eol_next[0] = read_pair_eol && !read_pair_high_valid;
					if (read_pair_high_valid) begin
						decoder_words_next[31:16] = read_fifo_data[31:16];
						decoder_word_eol_next[1]  = read_pair_eol;
					end
				end

				3'd1:    begin
					decoder_words_next[31:16] = read_fifo_data[15:0];
					decoder_word_eol_next[1]  = read_pair_eol && !read_pair_high_valid;
					if (read_pair_high_valid) begin
						decoder_words_next[47:32] = read_fifo_data[31:16];
						decoder_word_eol_next[2]  = read_pair_eol;
					end
				end

				3'd2:    begin
					decoder_words_next[47:32] = read_fifo_data[15:0];
					decoder_word_eol_next[2]  = read_pair_eol && !read_pair_high_valid;
					if (read_pair_high_valid) begin
						decoder_words_next[63:48] = read_fifo_data[31:16];
						decoder_word_eol_next[3]  = read_pair_eol;
					end
				end

				default: begin
					decoder_words_next[63:48] = read_fifo_data[15:0];
					decoder_word_eol_next[3]  = read_pair_eol;
				end
			endcase
			decoder_word_count_next = decoder_word_count_next + read_pair_words;
		end
	end

	always_ff @(posedge clk_sys) begin
		if (read_path_reset) begin
			decoder_words      <= 64'd0;
			decoder_word_eol   <=  4'd0;
			decoder_word_count <=  3'd0;
		end else begin
			decoder_words      <= decoder_words_next;
			decoder_word_eol   <= decoder_word_eol_next;
			decoder_word_count <= decoder_word_count_next;
		end
	end

	// Select the pending line at line start and hold its timing through the line.
	line_timing_t current_line;
	assign        current_line = line_start ? pending_line : output_line;
	// Drain one late run per system clock during horizontal blanking up to the encoded line end.
	// A completion pulse at the first active pixel belongs to the previous line.
	logic decoder_line_complete;
	wire  decoder_line_open      = line_start || !(decoder_line_complete || decoded_line_done);
	wire  decoder_active_advance = ce_pix && current_line.valid && !VGA_HBLANK_IN &&
	                               !current_line.vblank && decoder_line_open;
	wire  decoder_drain_advance  = (ce_pix || hblank_d) && VGA_HBLANK_IN && output_line.valid &&
	                               !output_line.vblank && decoder_line_open;
	wire  decoder_advance        = decoder_active_advance || decoder_drain_advance;

	always_ff @(posedge clk_sys) begin
		if (reset || line_start)
			decoder_line_complete <= 1'b0;
		else if (decoded_line_done)
			decoder_line_complete <= 1'b1;
	end

	vfb_rle_decoder decoder (
		.clk_sys(clk_sys),
		.reset(read_path_reset),
		.token_valid(decoder_token_valid),
		.token_ready(decoder_token_ready),
		.token_data(decoder_words[15:0]),
		.token_eol(decoder_token_eol),
		.advance(decoder_advance),
		.skip_run(VGA_HBLANK_IN),
		.canonical_out(decoded_canonical),
		.pixel_valid(),
		.line_done(decoded_line_done),
		.underflow(decoder_underflow)
	);

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			CANONICAL_OUT  <= 16'd0;
			VGA_HS_OUT     <=  1'b1;
			VGA_VS_OUT     <=  1'b1;
			VGA_HBLANK_OUT <=  1'b1;
			VGA_VBLANK_OUT <=  1'b1;
		end else if (ce_pix) begin
			// Present the current decoded pixel before advancing the decoder.
			if (current_line.valid && !VGA_HBLANK_IN &&
			    !current_line.vblank && decoder_line_open) begin
				CANONICAL_OUT <= decoded_canonical;
			end else begin
				CANONICAL_OUT <= 16'd0;
			end
			VGA_HS_OUT     <= VGA_HS_IN;
			VGA_HBLANK_OUT <= VGA_HBLANK_IN;
			VGA_VS_OUT     <= current_line.vsync;
			VGA_VBLANK_OUT <= current_line.vblank;
		end
	end

	// Open-row SDRAM controller and read/write scheduler
	logic        mem_req_valid;
	logic        mem_req_write;
	logic [31:0] mem_req_addr;
	logic [31:0] mem_req_wdata;
	logic        mem_req_ready;
	logic        mem_rsp_valid;
	logic [31:0] mem_rsp_rdata;

	vfb_sdram_core #(
		.SDRAM_MHZ(SDRAM_MHZ)
	) sdram_controller (
		.clk_sys(clk_sys),
		.reset(controller_reset),
		.req_valid(mem_req_valid),
		.req_write(mem_req_write),
		.req_addr(mem_req_addr),
		.req_wdata(mem_req_wdata),
		.req_be(4'hf),
		.req_ready(mem_req_ready),
		.rsp_valid(mem_rsp_valid),
		.rsp_rdata(mem_rsp_rdata),
		.init_done(init_done),
		.sdram_data_in(sdram_data_in),
		.sdram_data_out(sdram_data_out),
		.sdram_data_oe(sdram_data_oe),
		.sdram_cke(sdram_cke),
		.sdram_cs(sdram_cs),
		.sdram_ras(sdram_ras),
		.sdram_cas(sdram_cas),
		.sdram_we(sdram_we),
		.sdram_dqm(sdram_dqm),
		.sdram_addr(sdram_addr),
		.sdram_ba(sdram_ba)
	);

	wire [READ_FIFO_AW+1:0] read_reserved    = (READ_FIFO_AW + 2)'(read_fifo_used) +
	                                           (READ_FIFO_AW + 2)'(read_outstanding);
	wire                    read_available   = read_active &&
	                                           (read_issue_index < read_pair_count) &&
	                                           (read_reserved < READ_PAIR_FIFO_DEPTH - 2);
	wire                    write_available  = write_head_valid;
	wire                    read_more_after  = (read_issue_index + 1'b1 < read_pair_count) &&
	                                           (read_reserved + 1'b1 < READ_PAIR_FIFO_DEPTH - 2);
	wire                    write_more_after = write_head_valid || !write_fifo_empty;
	wire                    write_urgent     = (write_fifo_used >= WRITE_URGENT_LEVEL);
	wire                    read_urgent      = read_active && (read_reserved <= READ_URGENT_LEVEL);
	wire                    read_preferred   = read_available &&
	                                           (!write_available || read_urgent || !write_urgent);

	logic       arb_locked;
	logic       arb_read;
	logic [5:0] arb_remaining;
	logic       read_available_q;
	logic       write_available_q;
	logic       read_preferred_q;
	logic       read_more_after_q;
	logic       write_more_after_q;

	wire   arb_read_effective = (arb_locked && read_preferred_q) ? 1'b1 : arb_read;
	wire   selected_available = arb_read_effective ? read_available_q : write_available_q;
	assign mem_req_valid      = issue_valid;
	assign mem_req_write      = issue_write;
	assign mem_req_addr       = issue_addr;
	assign mem_req_wdata      = issue_wdata;

	assign issue_load = !issue_valid && init_done && arb_locked && selected_available;

	wire issue_accepted         = mem_req_ready && issue_valid;
	wire read_request_accepted  = issue_accepted && issue_read;
	wire write_request_accepted = issue_accepted && issue_write;
	// Queue another request of the same type while its quota remains, avoiding
	// an idle clock between accesses to the same row.
	// BL2 leaves a clock between read grants for read_more_after_q to track read_issue_index.
	wire            issue_chain_read   = read_request_accepted && (arb_remaining > 1) &&
	                                     read_more_after_q;
	wire            issue_chain_write  = write_request_accepted && (arb_remaining > 1) &&
	                                     write_head_valid;
	wire [PAIR_W:0] chained_read_index = read_issue_index + {{PAIR_W{1'b0}}, 1'b1};

	// Withdraw both registered read offers when the last pair is accepted.
	wire final_read_accepted = read_request_accepted && (chained_read_index == read_pair_count);

	assign write_head_consume = (!issue_valid &&
	                             init_done &&
	                             arb_locked &&
	                             !read_preferred_q &&
	                             !arb_read &&
	                             write_available_q) ||
	                            issue_chain_write;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			read_available_q   <= 1'b0;
			write_available_q  <= 1'b0;
			read_preferred_q   <= 1'b0;
			read_more_after_q  <= 1'b0;
			write_more_after_q <= 1'b0;
		end else begin
			read_available_q   <= read_available && !final_read_accepted;
			write_available_q  <= write_available;
			read_preferred_q   <= read_preferred && !final_read_accepted;
			read_more_after_q  <= read_more_after;
			write_more_after_q <= write_more_after;
		end
	end

	function automatic logic [31:0] line_addr(input logic [SLOT_W-1:0] slot,
	                                          input logic [PAIR_W-1:0] pair_index);
		logic [31:0] addr;
		logic  [1:0] slot_low;
		slot_low = 2'(slot);
		addr     = ({{(32-SLOT_W){1'b0}}, slot} << $clog2(SLOT_BYTES)) +
		           ({{(32-PAIR_W){1'b0}}, pair_index} << 2);
		// Start lines in banks 0, 2, 1, 3 so adjacent lines use disjoint
		// bank pairs ({0, 1} vs {2, 3}) for the first 2 KiB.
		addr[11:10] = addr[11:10] ^ {slot_low[0], slot_low[1]};
		return addr;
	endfunction

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			issue_valid      <=  1'b0;
			issue_read       <=  1'b0;
			issue_write      <=  1'b0;
			issue_addr       <= 32'd0;
			issue_wdata      <= 32'd0;
			issue_write_eol  <=  1'b0;
			issue_write_slot <=    '0;
		end else if (issue_chain_read) begin
			issue_valid <= 1'b1;
			issue_read  <= 1'b1;
			issue_write <= 1'b0;
			issue_addr  <= line_addr(read_slot, chained_read_index[PAIR_W-1:0]);
		end else if (issue_chain_write) begin
			issue_valid      <= 1'b1;
			issue_read       <= 1'b0;
			issue_write      <= 1'b1;
			issue_write_eol  <= write_head_eol;
			issue_write_slot <= write_head_slot;
			issue_wdata      <= write_head_data;
			issue_addr       <= line_addr(write_head_slot, write_head_index);
		end else if (issue_accepted) begin
			issue_valid <= 1'b0;
		end else if (!issue_valid) begin
			issue_valid <= issue_load;
			issue_read  <= issue_load && arb_read_effective;
			issue_write <= issue_load && !arb_read_effective;
			if (issue_load) begin
				issue_write_eol  <= !arb_read_effective && write_head_eol;
				issue_write_slot <= write_head_slot;
				issue_wdata      <= write_head_data;
				if (arb_read_effective)
					issue_addr <= line_addr(read_slot, read_issue_index[PAIR_W-1:0]);
				else
					issue_addr <= line_addr(write_head_slot, write_head_index);
			end
		end
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			arb_locked    <= 1'b0;
			arb_read      <= 1'b0;
			arb_remaining <= ARB_QUOTA;
		end else if (!arb_locked) begin
			if (read_available_q || write_available_q) begin
				arb_locked    <= 1'b1;
				arb_read      <= read_preferred_q;
				arb_remaining <= ARB_QUOTA;
			end
		end else if (!selected_available) begin
			arb_locked <= 1'b0;
		end else if (issue_accepted) begin
			// Charge the quota to the accepted transfer. Read preference can change during a stall.
			if (arb_remaining > 1 && (issue_read ? read_more_after_q : write_more_after_q)) begin
				arb_remaining <= arb_remaining - 1'b1;
				arb_read      <= issue_read;
			end else if (issue_read && write_available_q && !read_preferred_q) begin
				arb_read      <= 1'b0;
				arb_remaining <= ARB_QUOTA;
			end else if (!issue_read && read_available_q && read_preferred_q) begin
				arb_read      <= 1'b1;
				arb_remaining <= ARB_QUOTA;
			end else if (issue_read ? read_more_after_q : write_more_after_q) begin
				arb_read      <= issue_read;
				arb_remaining <= ARB_QUOTA;
			end else begin
				arb_locked <= 1'b0;
			end
		end
	end

	// Read responses remain 32 bits through the FIFO. The line word count
	// suppresses the unused high halfword on odd-length lines.
	wire [WORD_W:0] read_response_word_base = {read_response_index, 1'b0};
	wire            read_low_real           = mem_rsp_valid &&
	                                          (read_response_word_base < read_word_count);
	wire            read_high_real          = mem_rsp_valid &&
	                                          (read_response_word_base + 1'b1 < read_word_count);
	wire            read_low_eol            = (read_response_word_base + 1'b1 == read_word_count);
	wire            read_high_real_eol      = (read_response_word_base + 2'd2 == read_word_count);
	wire            read_response_eol       = read_low_eol || read_high_real_eol;

	assign read_fifo_push       = read_low_real && !read_fifo_full;
	assign read_fifo_write_data = {read_response_eol, read_high_real, mem_rsp_rdata};

	// Separate slot enables allow blank, encoded EOL and write completion on one clock.
	// For the same slot, the last assignment to each field wins.
	genvar slot;
	generate for (slot = 0; slot < SLOT_COUNT; slot = slot + 1) begin : gen_descriptor
		always_ff @(posedge clk_sys) begin
			if (reset) begin
				descriptor_words[slot]   <=   '0;
				descriptor_vsync[slot]   <= 1'b1;
				descriptor_vblank[slot]  <= 1'b1;
				descriptor_valid[slot]   <= 1'b0;
				descriptor_written[slot] <= 1'b0;
			end else begin
				// Capture raster timing on first use. A slot can only publish new pixels
				// after its encoded EOL and final SDRAM write have both been accepted.
				if (line_start && active_pixel && line_sequence[SLOT_W-1:0] == SLOT_W'(slot)) begin
					descriptor_vsync[slot]   <= VGA_VS_IN;
					descriptor_vblank[slot]  <= VGA_VBLANK_IN;
					descriptor_valid[slot]   <= 1'b0;
					descriptor_written[slot] <= 1'b0;
				end
				// Register an empty-line descriptor one cycle after detection.
				if (blank_finalize_pending && blank_finalize_slot == SLOT_W'(slot)) begin
					descriptor_words[slot]   <= '0;
					descriptor_vsync[slot]   <= blank_finalize_vsync;
					descriptor_vblank[slot]  <= blank_finalize_vblank;
					descriptor_valid[slot]   <= 1'b1;
					descriptor_written[slot] <= 1'b1;
				end
				// Deferred endings can drain several slots within one raster line.
				// Finalize the slot that received this token pair.
				if (enc_packet_accept && enc_token_eol && encode_slot == SLOT_W'(slot)) begin
					descriptor_words[slot]   <= encoded_words_after_packet;
					descriptor_valid[slot]   <= 1'b1;
					descriptor_written[slot] <= 1'b0;
				end
				if (write_request_accepted && issue_write_eol && issue_write_slot == SLOT_W'(slot))
					descriptor_written[slot] <= 1'b1;
			end
		end
	end endgenerate

	// Input line tracking and blank-line descriptor scheduling.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			line_had_pixels        <=  1'b0;
			line_vsync             <=  1'b1;
			line_vblank            <=  1'b1;
			line_sequence          <= 16'd0;
			delay_warmed_r         <=  1'b0;
			blank_finalize_pending <=  1'b0;
			blank_finalize_slot    <=    '0;
			blank_finalize_vsync   <=  1'b1;
			blank_finalize_vblank  <=  1'b1;
		end else begin
			// Publish blank timing on schedule while the encoder drains the last active lines.
			if (blank_finalize_pending) blank_finalize_pending <= 1'b0;

			if (line_start) begin
				line_had_pixels <= 1'b0;
				line_vsync      <= VGA_VS_IN;
				line_vblank     <= VGA_VBLANK_IN;
			end
			if (active_pixel) line_had_pixels <= 1'b1;

			if (line_end) begin
				line_sequence  <= line_sequence + 1'b1;
				delay_warmed_r <= delay_warmed;
				if (!line_had_pixels) begin
					blank_finalize_pending <= 1'b1;
					blank_finalize_slot    <= line_sequence[SLOT_W-1:0];
					blank_finalize_vsync   <= line_vsync;
					blank_finalize_vblank  <= line_vblank;
				end
			end
		end
	end

	// 16-to-32-bit RLE word packer and active encoder slot tracking.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			finalize_pending        <=  1'b0;
			encode_slot             <=    '0;
			encode_word_index       <=    '0;
			pack_pending_valid      <=  1'b0;
			pack_pending_word       <= 16'd0;
			pack_pending_pair_index <=    '0;
			pack_pending_slot       <=    '0;
		end else begin
			// Discard unfinished runs and the half pair when the next frame starts.
			if (resume_active) begin
				finalize_pending   <= 1'b0;
				encode_slot        <= line_sequence[SLOT_W-1:0];
				encode_word_index  <=   '0;
				pack_pending_valid <= 1'b0;
			end

			if (enc_packet_accept) begin
				if (pack_pending_valid || enc_token_eol) begin
					pack_pending_valid <= 1'b0;
				end else begin
					pack_pending_valid      <= 1'b1;
					pack_pending_word       <= enc_token_data;
					pack_pending_pair_index <= encode_word_index[WORD_W-1:1];
					pack_pending_slot       <= encode_slot;
				end

				if (enc_token_eol) begin
					finalize_pending  <= 1'b0;
					encode_slot       <= encode_slot + 1'b1;
					encode_word_index <=   '0;
				end else begin
					encode_word_index <= encoded_words_after_packet[WORD_W-1:0];
				end
			end

			if (line_end && line_had_pixels) finalize_pending <= 1'b1;
		end
	end

	// Two-stage descriptor lookup and apply pipeline.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			descriptor_lookup_pending <= 1'b0;
			descriptor_lookup_warmed  <= 1'b0;
			descriptor_lookup_slot    <=   '0;
			descriptor_apply_pending  <= 1'b0;
			descriptor_apply_warmed   <= 1'b0;
			descriptor_apply_slot     <=   '0;
			descriptor_apply_words    <=   '0;
			descriptor_apply_vsync    <= 1'b1;
			descriptor_apply_vblank   <= 1'b1;
			descriptor_apply_valid    <= 1'b0;
			descriptor_apply_written  <= 1'b0;
		end else begin
			if (descriptor_lookup_pending) begin
				descriptor_lookup_pending <= 1'b0;
				descriptor_apply_pending  <= 1'b1;
				descriptor_apply_warmed   <= descriptor_lookup_warmed;
				descriptor_apply_slot     <= descriptor_lookup_slot;
				descriptor_apply_words    <= descriptor_words[descriptor_lookup_slot];
				descriptor_apply_vsync    <= descriptor_vsync[descriptor_lookup_slot];
				descriptor_apply_vblank   <= descriptor_vblank[descriptor_lookup_slot];
				descriptor_apply_valid    <= descriptor_valid[descriptor_lookup_slot];
				descriptor_apply_written  <= descriptor_written[descriptor_lookup_slot];
			end

			if (descriptor_apply_pending) descriptor_apply_pending <= 1'b0;

			if (line_end) begin
				descriptor_lookup_pending <= 1'b1;
				descriptor_lookup_warmed  <= delay_warmed;
				descriptor_lookup_slot    <= delayed_slot;
			end
		end
	end

	// Three-line display timing pipeline (prefetch -> pending -> output).
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			prefetch_line <= LINE_TIMING_IDLE;
			pending_line  <= LINE_TIMING_IDLE;
			output_line   <= LINE_TIMING_IDLE;
		end else begin
			if (line_start) begin
				output_line   <= pending_line;
				pending_line  <= prefetch_line;
				prefetch_line <= LINE_TIMING_IDLE;
			end

			if (descriptor_apply_pending && descriptor_apply_warmed) begin
				// Keep raster timing and display black until the next available line.
				prefetch_line.valid  <= descriptor_apply_valid && descriptor_apply_written;
				prefetch_line.vsync  <= descriptor_apply_vsync;
				prefetch_line.vblank <= descriptor_apply_vblank;
			end
		end
	end

	// Read-descriptor queue between descriptor apply and the SDRAM read engine.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			read_desc_wr_ptr <= '0;
			read_desc_rd_ptr <= '0;
			read_desc_used   <= '0;
		end else begin
			if (read_desc_push) begin
				read_desc_slot[read_desc_wr_ptr]  <= descriptor_apply_slot;
				read_desc_words[read_desc_wr_ptr] <= descriptor_apply_words;
				read_desc_wr_ptr                  <= read_desc_wr_ptr + 1'b1;
			end
			if (read_desc_pop) read_desc_rd_ptr <= read_desc_rd_ptr + 1'b1;
			case ({read_desc_push, read_desc_pop})
				2'b10:   read_desc_used <= read_desc_used + 1'b1;
				2'b01:   read_desc_used <= read_desc_used - 1'b1;
				default: read_desc_used <= read_desc_used;
			endcase
		end
	end

	// SDRAM read-engine burst counters.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			read_active         <= 1'b0;
			read_slot           <=   '0;
			read_word_count     <=   '0;
			read_pair_count     <=   '0;
			read_issue_index    <=   '0;
			read_response_index <=   '0;
			read_outstanding    <=   '0;
		end else begin
			if (read_start) begin
				read_slot       <= read_start_slot;
				read_word_count <= read_start_words;
				// Number of 32-bit SDR reads needed for the 16-bit RLE words:
				// ceil(words / 2), explicitly sized to avoid implicit truncation.
				read_pair_count     <= read_start_words[WORD_W:1] +
				                       {{PAIR_W{1'b0}}, read_start_words[0]};
				read_issue_index    <=   '0;
				read_response_index <=   '0;
				read_active         <= 1'b1;
			end

			if (read_request_accepted) read_issue_index <= read_issue_index + 1'b1;

			case ({read_request_accepted, mem_rsp_valid})
				2'b10:   read_outstanding <= read_outstanding + 1'b1;
				2'b01:   read_outstanding <= read_outstanding - 1'b1;
				default: read_outstanding <= read_outstanding;
			endcase

			if (mem_rsp_valid) begin
				read_response_index <= read_response_index + 1'b1;
				if (read_response_index + 1'b1 == read_pair_count) read_active <= 1'b0;
			end
		end
	end

	// Sticky diagnostic flags.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			overflow  <= 1'b0;
			underflow <= 1'b0;
		end else begin
			if ((enc_packet_accept &&
			     ((encoded_words_after_packet > MAX_WORDS) ||
			      ((encoded_words_after_packet == MAX_WORDS) && !enc_token_eol))) ||
			    (mem_rsp_valid && read_fifo_full && read_low_real) ||
			    enc_overflow ||
			    (finalize_pending && line_start) ||
			    (blank_finalize_pending && line_end))
				overflow <= 1'b1;

			if ((descriptor_apply_pending && descriptor_apply_warmed &&
			     !(descriptor_apply_valid && descriptor_apply_written)) ||
			    read_desc_overflow ||
			    (decoder_underflow && output_line.valid))
				underflow <= 1'b1;
		end
	end

endmodule

`default_nettype wire

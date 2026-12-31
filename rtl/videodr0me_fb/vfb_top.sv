// ============================================================================
// Tile-based sparse vector framebuffer and CRT effect pipeline.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module vfb_top (
	input  wire        clk_sys,
	input  wire        clk_source,
	input  wire        reset,              // clk_sys framebuffer reset
	input  wire        source_reset,       // clk_source vector-domain reset
	input  wire        ddr_reset,          // Async to clk_sys; synchronized internally
	input  wire        video_timing_reset, // clk_sys; resync presentation only

	// Vector input
	input  wire [10:0] X_VECTOR,
	input  wire [10:0] Y_VECTOR,
	input  wire  [7:0] Z_VECTOR,
	input  wire  [3:0] COLOR,
	input  wire        IS_DOT, source_tick,
	input  wire        BEAM_ON,

	// Framebuffer DDRAM
	output wire        DDRAM_CLK,
	input  wire        DDRAM_BUSY,
	output wire  [7:0] DDRAM_BURSTCNT,
	output wire [28:0] DDRAM_ADDR,
	input  wire [63:0] DDRAM_DOUT,
	input  wire        DDRAM_DOUT_READY,
	output wire        DDRAM_RD,
	output wire [63:0] DDRAM_DIN,
	output wire  [7:0] DDRAM_BE,
	output wire        DDRAM_WE,

	// Compressed primary delay
	input  wire [15:0] SDRAM_DQ_IN,
	output wire [15:0] SDRAM_DQ_OUT,
	output wire        SDRAM_DQ_OE,
	output wire        SDRAM_CKE,
	output wire        SDRAM_nCS,
	output wire        SDRAM_nRAS,
	output wire        SDRAM_nCAS,
	output wire        SDRAM_nWE,
	output wire  [1:0] SDRAM_DQM,
	output wire [12:0] SDRAM_A,
	output wire  [1:0] SDRAM_BA,

	// Raster dimensions
	input  wire [11:0] RENDER_WIDTH,
	input  wire [11:0] RENDER_HEIGHT,

	// Video output
	output logic [7:0] VGA_R,
	output logic [7:0] VGA_G,
	output logic [7:0] VGA_B,
	output logic       VGA_HS,
	output logic       VGA_VS,
	output logic       VGA_HBLANK,
	output logic       VGA_VBLANK,

	input  wire [10:0] h_cnt,
	input  wire [10:0] v_cnt,
	input  wire        ce_pix,
	input  wire        hsync,
	input  wire        vsync,
	input  wire        hblank,
	input  wire        vblank,

	// Frame, buffer, and CRT controls
	input  wire        FRAME_DONE,
	input  wire  [1:0] BUFFER_MODE,
	input  wire  [2:0] DOT_MODE,
	output wire        FIFO_HIGH_WATER_LED,
	input  wire [1:0]  osd_intra_frame_phosphor_mode,
	input  wire        expand_highlights,
	input  wire [7:0]  flash_level,
	input  wire [1:0] osd_bloom_exp,
	input  wire [2:0] osd_bloom_width,
	input  wire [2:0] osd_bloom_curve,
	input  wire [2:0] osd_halo_filter,
	input  wire [2:0] osd_halo_curve,
	input  wire [2:0] osd_halo_knee,
	input  wire [1:0] osd_inter_frame_phosphor_mode,
	input  wire [1:0] osd_halo_spread,
	input  wire       osd_color_space,
	input  wire [2:0] osd_presentation_color,
	input  wire [1:0] osd_slot_mask,
	input  wire       osd_slot_mask_rows,
	input  wire       halo_grid_8,
	input  wire       output_120hz,
	input  wire       full_bypass_active,
	output wire       raw_path_vblank,
	output wire       processed_path_vblank
);
	import vfb_layout_pkg::*;
	import vfb_control_pkg::*;

	localparam BUFFER_COUNT = VFB_BUFFER_COUNT;
	localparam BUF_IDX_W    = $clog2(BUFFER_COUNT);

	// Rasterizer and tile cache
	logic        pixel_valid;
	logic        pixel_ready;
	logic [15:0] pixel_tile_id;
	logic [5:0]  pixel_offset;
	logic [15:0] pixel_data;
	wire         rasterizer_fifo_high_water_led;

	// Readout and DDRAM arbiter
	wire        readout_ready;
	wire        readout_grant;
	wire [15:0] readout_tile_id;
	wire [63:0] readout_data;
	wire        readout_data_valid;
	wire        flush_done_arbiter;

	// End-of-frame timing
	wire        eof_token;
	wire        eof_token_popped;
	wire        draw_frame_end;
	wire [3:0]  eof_frame_age_popped;
	wire [3:0]  eof_frame_age;

	// VBLANK display request
	wire        vbl_swap_req;
	// The AVG master enable stays low throughout a machine pause.
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0] pause_sync = 2'b00;
	always_ff @(posedge clk_sys)
		pause_sync <= {pause_sync[0], !source_tick};
	wire presentation_paused = pause_sync[1];
	wire        readout_frame_start;
	wire        readout_hold;

	wire [BUF_IDX_W-1:0] buf_display;
	wire [BUF_IDX_W-1:0] buf_draw;
	wire                 arbiter_reset_busy;
	wire                 arbiter_idle;
	wire                 cache_reset_active;

	assign DDRAM_CLK = clk_sys;

	logic [1:0] intra_mode_vid = 0;
	logic expand_vid = 0;
	logic [1:0] osd_bloom_exp_vid          = 2'd0;
	logic [2:0] osd_bloom_width_vid        = 3'd0;
	logic [1:0] osd_halo_spread_vid        = 2'd0;
	logic [2:0] osd_halo_knee_vid          = KNEE_16;
	logic       osd_color_space_vid        =   1'b0;
	logic [2:0] osd_presentation_color_vid =   3'd0;
	logic [1:0] osd_slot_mask_vid          =   2'd0;
	logic       osd_slot_mask_rows_vid     =   1'b0;
	logic       full_bypass_active_q       =   1'b1;
	logic       halo_grid_8_q              =   1'b0;
	logic       output_120hz_q             =   1'b0;
	logic [9:0] bloom_curve_gain           = 10'd64;
	logic [9:0] halo_curve_gain            = 10'd64;
	logic [5:0] halo_filter                =   6'd0;
	logic [1:0] inter_frame_mode_vid       = INTER_OFF;
	logic [2:0] dot_mode_vid               = 3'd0;
	logic [1:0] buffer_mode_vid            = EOF_VBL;

	// Align the committed clk_sys controls for bypass, grid size and output rate locally.
	always_ff @(posedge clk_sys) begin
		full_bypass_active_q <= full_bypass_active;
		halo_grid_8_q        <= halo_grid_8;
		output_120hz_q       <= output_120hz;
	end

	wire fb_reset_request = reset;
	// Preserve client payloads until the active DDR transaction has drained.
	(* keep *) wire fb_client_reset = arbiter_reset_busy && arbiter_idle;
	(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *)
	logic [1:0] ddr_reset_sync = 2'b11;
	always_ff @(posedge clk_sys) ddr_reset_sync <= {ddr_reset_sync[0], ddr_reset};

	// The filter samples a framebuffer reset immediately. Readout waits for the DDR
	// burst to drain and samples fb_client_reset, which also covers a DDR-only reset.
	// A video timing reset reaches both registers on the same clock.
	logic filter_reset_q  = 1'b1;
	logic readout_reset_q = 1'b1;
	always_ff @(posedge clk_sys) begin
		filter_reset_q  <= fb_reset_request | video_timing_reset;
		readout_reset_q <= fb_client_reset | video_timing_reset;
	end

	// Phosphor timing and inter-frame compositor handshake
	wire [3:0]           completed_frame_age;
	wire                 compose_req;
	wire                 compose_done;
	wire [BUF_IDX_W-1:0] compose_source_buf;
	wire [BUF_IDX_W-1:0] compose_target_buf;
	wire                 compose_has_source;
	wire                 compose_source_is_composed;
	wire                 raw_frame_dropped;
	wire [BUF_IDX_W-1:0] raw_frame_dropped_buf;
	wire [3:0]           compose_frame_age;


	wire [3:0] draw_idx, compose_draw_idx, readout_draw_idx;
	wire [63:0] compose_age_map, readout_age_map;
	wire [15:0] active_tick, elapsed_tick, eof_tick, eof_elapsed;
	wire display_is_composed;
	wire metadata_ready;
	assign elapsed_tick = 16'd0;
	assign metadata_ready = 1'b1;
	// At EOF the source sends the draw-phase duration and four-bit frame age.
	// Skipped frames add to the age used for the next composition.
	vfb_phosphor_timing #(
		.BUFFER_COUNT(BUFFER_COUNT),
		.BUF_IDX_W(BUF_IDX_W)
	) phosphor_timing_inst (
		.clk_source(clk_source),
		.clk_sys(clk_sys),
		.reset_source(source_reset),
		.reset_sys(fb_client_reset),
		.frame_done(FRAME_DONE),
		.source_tick(source_tick),

		.eof_token_popped(eof_token_popped),
		.eof_frame_tick_clks_popped(eof_tick),
		.draw_idx(draw_idx),
		.active_frame_tick_clks(active_tick),
		.buf_display(buf_display),
		.readout_draw_idx(readout_draw_idx),
		.readout_age_map(readout_age_map),
		.compose_draw_idx(compose_draw_idx),
		.compose_age_map(compose_age_map),
		.presentation_120hz(output_120hz_q),
		.eof_frame_age_popped(eof_frame_age_popped),
		.completed_frame_age(completed_frame_age),
		.draw_frame_end(draw_frame_end),
		.buf_draw(buf_draw),

		.vbl_swap_req(vbl_swap_req && !presentation_paused),
		.presentation_paused(presentation_paused),
		.BUFFER_MODE(buffer_mode_vid),
		.compose_req(compose_req),
		.compose_buf(compose_target_buf),
		.clear_skipped_age(inter_frame_mode_vid == INTER_OFF),
		.raw_frame_dropped(raw_frame_dropped),
		.raw_frame_dropped_buf(raw_frame_dropped_buf),
		.compose_frame_age(compose_frame_age)
	);

	vfb_rasterizer rasterizer_inst (
		.clk_sys(clk_sys),
		.clk_source(clk_source),
		.reset(fb_client_reset),

		// Vector input
		.X_VECTOR(X_VECTOR),
		.Y_VECTOR(Y_VECTOR),
		.Z_VECTOR(Z_VECTOR),
		.draw_idx(draw_idx),
		.frame_tick_clks(active_tick),
		.elapsed_tick_clks(elapsed_tick),
		.COLOR(COLOR),
		.IS_DOT(IS_DOT),
		.BEAM_ON(BEAM_ON),
		.FRAME_DONE(FRAME_DONE),
		.DOT_MODE(dot_mode_vid),
		.FB_WIDTH(RENDER_WIDTH),
		.FB_HEIGHT(RENDER_HEIGHT),

		// Tile cache output
		.pixel_valid(pixel_valid),
		.pixel_ready(pixel_ready),
		.pixel_tile_id(pixel_tile_id),
		.pixel_offset(pixel_offset),
		.pixel_data(pixel_data),
		.completed_frame_age(completed_frame_age),

		.eof_token(eof_token),
		.eof_frame_age(eof_frame_age),
		.fifo_high_water_led(rasterizer_fifo_high_water_led)
	);

	// Cache fill/flush DDRAM channels and buffer-controller/tilemap signals
	wire        fill_ready, fill_grant;
	wire [28:0] fill_addr;
	wire [7:0]  fill_burstcnt;
	wire [63:0] fill_data;
	wire        fill_data_valid;

	wire        flush_ready, flush_grant, flush_done, flush_advance;
	wire [28:0] flush_addr;
	wire [7:0]  flush_burstcnt;
	wire [63:0] flush_din;
	wire [7:0]  flush_be;

	wire [VFB_TILEMAP_ADDR_W-1:0] display_tile_addr;
	wire                          display_tile_dirty;

	wire                          flush_req;
	wire                          clear_req;
	wire [BUF_IDX_W-1:0]          clear_buf_idx;
	wire                          clear_done;
	wire                          draw_ready;
	wire [BUFFER_COUNT-1:0]       buf_draw_hot;
	wire                          display_valid;
	wire [VFB_TILEMAP_ADDR_W-1:0] compose_tilemap_addr;
	wire [BUFFER_COUNT-1:0]       compose_tilemap_write_hot;
	wire                          compose_tilemap_write_din;
	wire [BUFFER_COUNT-1:0]       compose_tilemap_dout;

	wire [28:0] display_buf_base = vfb_buffer_base(buf_display);

	vfb_buffer_controller #(
		.BUFFER_COUNT(BUFFER_COUNT),
		.BUF_IDX_W(BUF_IDX_W)
	) buffer_controller_inst (
		.clk_sys(clk_sys),
		.reset(fb_client_reset),

		.BUFFER_MODE(buffer_mode_vid),
		.inter_frame_mode(inter_frame_mode_vid),

		.eof_token_popped(eof_token_popped),
		.vbl_swap_req(vbl_swap_req),
		.readout_hold(readout_hold || presentation_paused),
		.presentation_paused(presentation_paused),

		.flush_req(flush_req),
		.flush_done(flush_done),

		.clear_req(clear_req),
		.clear_buf_idx(clear_buf_idx),
		.clear_done(clear_done),
		.compose_req(compose_req),
		.compose_source_buf(compose_source_buf),
		.compose_target_buf(compose_target_buf),
		.compose_has_source(compose_has_source),
		.compose_source_is_composed(compose_source_is_composed),
		.compose_done(compose_done),

		.buf_draw(buf_draw),
		.buf_display_out(buf_display),
		.display_valid(display_valid),
		.display_is_composed(display_is_composed),
		.draw_ready(draw_ready),
		.draw_frame_end(draw_frame_end),
		.buf_draw_hot(buf_draw_hot),
		.raw_frame_dropped(raw_frame_dropped),
		.raw_frame_dropped_buf(raw_frame_dropped_buf),
		.readout_frame_start(readout_frame_start)
	);

	assign FIFO_HIGH_WATER_LED = rasterizer_fifo_high_water_led;

	vfb_tile_cache_manager #(
		.BUFFER_COUNT(BUFFER_COUNT),
		.BUF_IDX_W(BUF_IDX_W)
	) cache_manager_inst (
		.clk_sys(clk_sys),
		.reset(fb_client_reset),
		.reset_active(cache_reset_active),

		.FB_HEIGHT(RENDER_HEIGHT),

		// Rasterizer
		.pixel_valid(pixel_valid),
		.pixel_ready(pixel_ready),
		.pixel_tile_id(pixel_tile_id),
		.pixel_offset(pixel_offset),
		.pixel_data(pixel_data),

		.eof_token(eof_token),
		.eof_frame_age(eof_frame_age),

		// Buffer controller
		.eof_token_popped(eof_token_popped),
		.eof_frame_age_popped(eof_frame_age_popped),
		.eof_tick_popped(eof_tick),
		.eof_elapsed_popped(eof_elapsed),
		.flush_req(flush_req),
		.flush_done(flush_done),
		.clear_req(clear_req),
		.clear_buf_idx(clear_buf_idx),
		.clear_done(clear_done),
		.buf_draw(buf_draw),
		.buf_display(buf_display),
		.display_valid(display_valid),
		.draw_ready(draw_ready),
		.buf_draw_hot(buf_draw_hot),

		// DDRAM arbiter
		.fill_ready(fill_ready),
		.fill_grant(fill_grant),
		.fill_addr(fill_addr),
		.fill_burstcnt(fill_burstcnt),
		.fill_data(fill_data),
		.fill_data_valid(fill_data_valid),

		.flush_ready(flush_ready),
		.flush_grant(flush_grant),
		.flush_done_in(flush_done_arbiter),
		.flush_addr(flush_addr),
		.flush_burstcnt(flush_burstcnt),
		.flush_din(flush_din),
		.flush_be(flush_be),
		.flush_advance(flush_advance),

		.display_tile_addr(display_tile_addr),
		.display_tile_dirty(display_tile_dirty),
		.compose_tilemap_addr(compose_tilemap_addr),
		.compose_tilemap_write_hot(compose_tilemap_write_hot),
		.compose_tilemap_write_din(compose_tilemap_write_din),
		.compose_tilemap_dout(compose_tilemap_dout)
	);

	wire [28:0] readout_addr = vfb_tile_word_addr(display_buf_base, readout_tile_id);
	wire [7:0]  readout_burstcnt;

	wire        compose_read_ready;
	wire        compose_read_grant;
	wire [28:0] compose_read_addr;
	wire [7:0]  compose_read_burstcnt;
	wire [63:0] compose_read_data;
	wire        compose_read_data_valid;
	wire        compose_write_ready;
	wire        compose_write_grant;
	wire        compose_write_done;
	wire [28:0] compose_write_addr;
	wire [7:0]  compose_write_burstcnt;
	wire [63:0] compose_write_data;
	wire [7:0]  compose_write_be;
	wire        compose_write_advance;

	vfb_phosphor_compositor #(
		.BUFFER_COUNT(BUFFER_COUNT),
		.BUF_IDX_W(BUF_IDX_W)
	) phosphor_compositor_inst (
		.clk_sys(clk_sys),
		.reset(fb_client_reset),
		.render_width(RENDER_WIDTH),
		.render_height(RENDER_HEIGHT),
		.inter_frame_mode(inter_frame_mode_vid),
		.intra_frame_mode(intra_mode_vid),
		.raw_reference_draw_idx(compose_draw_idx),
		.raw_age_map(compose_age_map),
		.raw_metadata_ready(metadata_ready),
		.compose_req(compose_req),
		.compose_source_buf(compose_source_buf),
		.compose_target_buf(compose_target_buf),
		.compose_has_source(compose_has_source),
		.compose_source_is_composed(compose_source_is_composed),
		.compose_done(compose_done),
		.raw_frame_age(compose_frame_age),
		.tilemap_addr(compose_tilemap_addr),
		.tilemap_write_hot(compose_tilemap_write_hot),
		.tilemap_write_din(compose_tilemap_write_din),
		.tilemap_dout(compose_tilemap_dout),
		.read_ready(compose_read_ready),
		.read_grant(compose_read_grant),
		.read_addr(compose_read_addr),
		.read_burstcnt(compose_read_burstcnt),
		.read_data(compose_read_data),
		.read_data_valid(compose_read_data_valid),
		.write_ready(compose_write_ready),
		.write_grant(compose_write_grant),
		.write_done(compose_write_done),
		.write_addr(compose_write_addr),
		.write_burstcnt(compose_write_burstcnt),
		.write_data(compose_write_data),
		.write_be(compose_write_be),
		.write_advance(compose_write_advance)
	);

	vfb_ddr_arbiter ddr_arbiter_inst (
		.clk_sys(clk_sys),
		.rst_sys(fb_reset_request || ddr_reset_sync[1]),
		.cache_reset_active(cache_reset_active),

		// DDRAM Avalon-MM
		.DDRAM_BUSY(DDRAM_BUSY),
		.DDRAM_BURSTCNT(DDRAM_BURSTCNT),
		.DDRAM_ADDR(DDRAM_ADDR),
		.DDRAM_RD(DDRAM_RD),
		.DDRAM_WE(DDRAM_WE),
		.DDRAM_DIN(DDRAM_DIN),
		.DDRAM_BE(DDRAM_BE),
		.DDRAM_DOUT(DDRAM_DOUT),
		.DDRAM_DOUT_READY(DDRAM_DOUT_READY),

		// Readout
		.readout_ready(readout_ready),
		.readout_grant(readout_grant),
		.readout_addr(readout_addr),
		.readout_burstcnt(readout_burstcnt),
		.readout_data(readout_data),
		.readout_data_valid(readout_data_valid),

		// Fill
		.fill_ready(fill_ready),
		.fill_grant(fill_grant),
		.fill_addr(fill_addr),
		.fill_burstcnt(fill_burstcnt),
		.fill_data(fill_data),
		.fill_data_valid(fill_data_valid),

		// Flush
		.flush_ready(flush_ready),
		.flush_grant(flush_grant),
		.flush_done(flush_done_arbiter),
		.flush_addr(flush_addr),
		.flush_burstcnt(flush_burstcnt),
		.flush_din(flush_din),
		.flush_be(flush_be),
		.flush_advance(flush_advance),
		.compose_read_ready(compose_read_ready),
		.compose_read_grant(compose_read_grant),
		.compose_read_addr(compose_read_addr),
		.compose_read_burstcnt(compose_read_burstcnt),
		.compose_read_data(compose_read_data),
		.compose_read_data_valid(compose_read_data_valid),
		.compose_write_ready(compose_write_ready),
		.compose_write_grant(compose_write_grant),
		.compose_write_done(compose_write_done),
		.compose_write_addr(compose_write_addr),
		.compose_write_burstcnt(compose_write_burstcnt),
		.compose_write_data(compose_write_data),
		.compose_write_be(compose_write_be),
		.compose_write_advance(compose_write_advance),
		.arbiter_idle(arbiter_idle),
		.reset_busy(arbiter_reset_busy)
	);

	wire [7:0]  raw_vga_r;
	wire [7:0]  raw_vga_g;
	wire [7:0]  raw_vga_b;
	wire        raw_vga_hs;
	wire        raw_vga_vs;
	wire        raw_vga_hblank;
	wire        raw_vga_vblank;
	wire [15:0] raw_canonical_pixel;
	wire [23:0] raw_visible;
	assign {raw_vga_r, raw_vga_g, raw_vga_b} = raw_visible;

	// Accept quasi-static menu settings from clk_source after two matching clk_sys samples.
	// Picture controls can change mid-frame. Dot Scale affects stored pixels.
	// Buffer Mode and Inter-Frame Decay affect which drawings are kept and combined.
	typedef struct packed {
		logic [2:0] halo_knee;
		logic [2:0] halo_curve;
		logic [1:0] buffer_mode;
		logic [2:0] dot_mode;
		logic [1:0] inter_frame_decay;
		logic       slot_mask_rows;
		logic [1:0] slot_mask;
		logic [2:0] presentation_color;
		logic       color_space;
		logic [1:0] halo_spread;
		logic [2:0] halo_filter;
		logic [2:0] bloom_curve;
		logic [2:0] bloom_width;
		logic [1:0] bloom_exp;
		logic [1:0] intra_frame_decay;
		logic       expand;
	} osd_control_t;

	osd_control_t osd_control_in;
	always_comb begin
		osd_control_in.halo_knee          = osd_halo_knee;
		osd_control_in.halo_curve         = osd_halo_curve;
		osd_control_in.buffer_mode        = BUFFER_MODE;
		osd_control_in.dot_mode           = DOT_MODE;
		osd_control_in.inter_frame_decay  = osd_inter_frame_phosphor_mode;
		osd_control_in.slot_mask_rows     = osd_slot_mask_rows;
		osd_control_in.slot_mask          = osd_slot_mask;
		osd_control_in.presentation_color = osd_presentation_color;
		osd_control_in.color_space        = osd_color_space;
		osd_control_in.halo_spread        = osd_halo_spread;
		osd_control_in.halo_filter        = osd_halo_filter;
		osd_control_in.bloom_curve        = osd_bloom_curve;
		osd_control_in.bloom_width        = osd_bloom_width;
		osd_control_in.bloom_exp          = osd_bloom_exp;
		osd_control_in.intra_frame_decay = osd_intra_frame_phosphor_mode;
		osd_control_in.expand = expand_highlights;
	end

	(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *)
	osd_control_t osd_control_meta   = '0;
	(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *)
	osd_control_t osd_control_sync   = '0;
	osd_control_t osd_control_sync_d = '0;
	osd_control_t osd_control_stable = '0;

	always_ff @(posedge clk_sys) begin
		osd_control_meta   <= osd_control_in;
		osd_control_sync   <= osd_control_meta;
		osd_control_sync_d <= osd_control_sync;
		if (osd_control_sync == osd_control_sync_d) osd_control_stable <= osd_control_sync;

		intra_mode_vid <= osd_control_stable.intra_frame_decay;
		expand_vid <= osd_control_stable.expand;
		osd_bloom_exp_vid          <= osd_control_stable.bloom_exp;
		osd_bloom_width_vid        <= osd_control_stable.bloom_width;
		bloom_curve_gain           <= decode_curve_gain(osd_control_stable.bloom_curve);
		halo_filter                <= decode_halo_gain(osd_control_stable.halo_filter);
		osd_halo_spread_vid        <= osd_control_stable.halo_spread;
		osd_color_space_vid        <= osd_control_stable.color_space;
		osd_presentation_color_vid <= osd_control_stable.presentation_color;
		osd_slot_mask_vid          <= osd_control_stable.slot_mask;
		osd_slot_mask_rows_vid     <= osd_control_stable.slot_mask_rows;
		inter_frame_mode_vid       <= osd_control_stable.inter_frame_decay;
		dot_mode_vid               <= osd_control_stable.dot_mode;
		buffer_mode_vid            <= osd_control_stable.buffer_mode;
		halo_curve_gain            <= decode_curve_gain(osd_control_stable.halo_curve);
		osd_halo_knee_vid          <= osd_control_stable.halo_knee;
	end

	vfb_readout readout_inst (
		.clk_sys(clk_sys),
		.reset(readout_reset_q),

		// DDRAM arbiter interface
		.readout_ready(readout_ready),
		.readout_grant(readout_grant),
		.readout_tile_id(readout_tile_id),
		.readout_burstcnt(readout_burstcnt),
		.readout_data(readout_data),
		.readout_data_valid(readout_data_valid),

		.vbl_swap_req(vbl_swap_req),
		.frame_start_req(readout_frame_start),
		.readout_hold(readout_hold),

		// Readout output
		.CANONICAL_PIXEL(raw_canonical_pixel),
		.VISIBLE_RGB(raw_visible),
		.VGA_HS(raw_vga_hs),
		.VGA_VS(raw_vga_vs),
		.VGA_HBLANK(raw_vga_hblank),
		.VGA_VBLANK(raw_vga_vblank),

		.display_tile_addr(display_tile_addr),
		.display_tile_dirty(display_tile_dirty),

		.h_cnt(h_cnt),
		.v_cnt(v_cnt),
		.ce_pix(ce_pix),
		.hsync(hsync),
		.vsync(vsync),
		.hblank(hblank),
		.vblank(vblank),

		.RENDER_WIDTH(RENDER_WIDTH),
		.RENDER_HEIGHT(RENDER_HEIGHT),
		.intra_frame_mode(intra_mode_vid),
		.draw_idx(readout_draw_idx), .phosphor_age_map(readout_age_map),
		.display_is_composed(display_is_composed), .expand_highlights(expand_vid),
		.flash_level(flash_level)
	);

	wire   [7:0] filtered_vga_r;
	wire   [7:0] filtered_vga_g;
	wire   [7:0] filtered_vga_b;
	wire         filtered_vga_hs;
	wire         filtered_vga_vs;
	wire         filtered_vga_hblank;
	wire         filtered_vga_vblank;
	assign       raw_path_vblank       = raw_vga_vblank;
	assign       processed_path_vblank = filtered_vga_vblank;

	vfb_halo_pipeline filter_inst (
		.clk_sys(clk_sys),
		.ce_pix(ce_pix),
		.reset(filter_reset_q),

		.osd_bloom_width(osd_bloom_width_vid),
		.live_rgb(raw_visible),
		.bloom_exp(osd_bloom_exp_vid),
		.bloom_curve_gain(bloom_curve_gain),
		.halo_curve_gain(halo_curve_gain),
		.halo_filter(halo_filter),
		.halo_spread_mode(osd_halo_spread_vid),
		.halo_knee_mode(osd_halo_knee_vid),
		.halo_grid_8(halo_grid_8_q),
		.active_height(RENDER_HEIGHT),
		.color_space_amp709(osd_color_space_vid),
		.presentation_color(osd_presentation_color_vid),
		.slot_mask_mode(osd_slot_mask_vid),
		.slot_mask_rows(osd_slot_mask_rows_vid),

		.CANONICAL_IN(raw_canonical_pixel),
		.VGA_HS_IN(raw_vga_hs),
		.VGA_VS_IN(raw_vga_vs),
		.VGA_HBLANK_IN(raw_vga_hblank),
		.VGA_VBLANK_IN(raw_vga_vblank),

		.VGA_R_OUT(filtered_vga_r),
		.VGA_G_OUT(filtered_vga_g),
		.VGA_B_OUT(filtered_vga_b),
		.VGA_HS_OUT(filtered_vga_hs),
		.VGA_VS_OUT(filtered_vga_vs),
		.VGA_HBLANK_OUT(filtered_vga_hblank),
		.VGA_VBLANK_OUT(filtered_vga_vblank),

		.sdram_data_in(SDRAM_DQ_IN),
		.sdram_data_out(SDRAM_DQ_OUT),
		.sdram_data_oe(SDRAM_DQ_OE),
		.sdram_cke(SDRAM_CKE),
		.sdram_cs(SDRAM_nCS),
		.sdram_ras(SDRAM_nRAS),
		.sdram_cas(SDRAM_nCAS),
		.sdram_we(SDRAM_nWE),
		.sdram_dqm(SDRAM_DQM),
		.sdram_addr(SDRAM_A),
		.sdram_ba(SDRAM_BA),
		// Simulation testbenches wait for SDRAM initialization and check both error flags.
		.sdram_overflow(),
		.sdram_underflow(),
		.sdram_init_done()
	);

	// Full bypass selects the unfiltered readout.
	always_ff @(posedge clk_sys) begin
		if (fb_client_reset | video_timing_reset) begin
			VGA_R      <= 8'd0;
			VGA_G      <= 8'd0;
			VGA_B      <= 8'd0;
			VGA_HS     <= 1'b1;
			VGA_VS     <= 1'b1;
			VGA_HBLANK <= 1'b1;
			VGA_VBLANK <= 1'b1;
		end else if (ce_pix) begin
			if (full_bypass_active_q) begin
				VGA_R      <= raw_vga_r;
				VGA_G      <= raw_vga_g;
				VGA_B      <= raw_vga_b;
				VGA_HS     <= raw_vga_hs;
				VGA_VS     <= raw_vga_vs;
				VGA_HBLANK <= raw_vga_hblank;
				VGA_VBLANK <= raw_vga_vblank;
			end else begin
				VGA_R      <= filtered_vga_r;
				VGA_G      <= filtered_vga_g;
				VGA_B      <= filtered_vga_b;
				VGA_HS     <= filtered_vga_hs;
				VGA_VS     <= filtered_vga_vs;
				VGA_HBLANK <= filtered_vga_hblank;
				VGA_VBLANK <= filtered_vga_vblank;
			end
		end
	end

endmodule
`default_nettype wire

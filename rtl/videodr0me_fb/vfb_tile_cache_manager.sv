// ============================================================================
// Tile cache manager for sparse vector pixel writes.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Stores four Atari pixels per 64-bit word, sixteen words per 8x8 tile.
// Associative slots are flushed and filled in DDRAM bursts. Clean tilemaps clear
// the background without rewriting it.
// ============================================================================

`default_nettype none

module vfb_tile_cache_manager #(
	parameter integer BUFFER_COUNT = vfb_layout_pkg::VFB_BUFFER_COUNT,
	parameter integer BUF_IDX_W    = $clog2(BUFFER_COUNT)
) (
	input  wire  clk_sys,
	input  wire  reset,
	output wire  reset_active,

	input wire [11:0] FB_HEIGHT,

	// Rasterizer
	input  wire         pixel_valid,
	output logic        pixel_ready,
	input  wire  [15:0] pixel_tile_id,   // {tile_y, tile_x} for pixels, zero at EOF.
	input  wire  [5:0]  pixel_offset,  // 64 pixels per tile
	input  wire  [15:0] pixel_data,    // RGB mask, phase and Z, or frame_tick_clks at EOF

	input  wire         eof_token,
	input  wire  [3:0]  eof_frame_age,

	// Buffer controller
	output logic                    eof_token_popped,
	output logic [3:0]              eof_frame_age_popped,
	output logic [15:0]             eof_tick_popped, eof_elapsed_popped,
	input  wire                     flush_req,
	output logic                    flush_done,
	input  wire                     clear_req,
	input  wire  [BUF_IDX_W-1:0]    clear_buf_idx,
	output logic                    clear_done,
	input  wire  [BUF_IDX_W-1:0]    buf_draw,
	input  wire  [BUF_IDX_W-1:0]    buf_display,
	input  wire                     display_valid,
	input  wire                     draw_ready,
	input  wire  [BUFFER_COUNT-1:0] buf_draw_hot,

	// DDRAM fill
	output logic        fill_ready,
	input  wire         fill_grant,
	output logic [28:0] fill_addr,
	output logic [7:0]  fill_burstcnt,
	input  wire  [63:0] fill_data,
	input  wire         fill_data_valid,

	// DDRAM flush
	output logic        flush_ready,
	input  wire         flush_grant,
	input  wire         flush_done_in,
	output logic [28:0] flush_addr,
	output logic [7:0]  flush_burstcnt,
	output logic [63:0] flush_din,      // Current beat data
	output logic [7:0]  flush_be,       // Current beat byte enables
	input  wire         flush_advance,  // Beat accepted, present next

	// Readout tilemap
	input  wire  [vfb_layout_pkg::VFB_TILEMAP_ADDR_W-1:0] display_tile_addr,
	output logic                                          display_tile_dirty,

	// Compositor tilemap port. All maps are read in parallel; only the
	// composing destination map may be written through this port.
	input  wire  [vfb_layout_pkg::VFB_TILEMAP_ADDR_W-1:0] compose_tilemap_addr,
	input  wire  [BUFFER_COUNT-1:0]                       compose_tilemap_write_hot,
	input  wire                                           compose_tilemap_write_din,
	output logic [BUFFER_COUNT-1:0]                       compose_tilemap_dout
);

	import vfb_layout_pkg::*;

	localparam int CACHE_COUNT = 4;

	// Delay the cache reset by two clk_sys stages.
	// reset_active covers the input and both stages so the arbiter waits for the cache.
	logic [1:0] rst_sync = 2'b11;
	always_ff @(posedge clk_sys) rst_sync <= {rst_sync[0], reset};
	wire   rst_sys      = rst_sync[1];
	assign reset_active = reset || (|rst_sync);

	logic  [63:0] pixel_offset_mask;
	genvar        offset_bit;
	generate
		for (offset_bit = 0; offset_bit < 64;
		     offset_bit = offset_bit + 1) begin : gen_pixel_offset_mask
			localparam logic [5:0] OFFSET                        = offset_bit[5:0];
			assign                 pixel_offset_mask[offset_bit] = (pixel_offset == OFFSET);
		end
	endgenerate

	// Two-entry input buffer.
	logic  [42:0] s_data;
	assign        s_data = {eof_token, eof_frame_age, pixel_data, pixel_offset, pixel_tile_id};

	logic                          r_valid = 0, r_valid_buf = 0;
	logic [42:0]                   r_data, r_data_buf;
	(* maxfan = 16 *)
	logic [3:0]                    r_offset_word;
	(* maxfan = 16 *)
	logic [1:0]                    r_offset_lane;
	logic [3:0]                    r_offset_word_buf;
	logic [1:0]                    r_offset_lane_buf;
	logic [63:0]                   r_offset_mask, r_offset_mask_buf;
	logic [VFB_TILEMAP_ADDR_W-1:0] r_tilemap_addr, r_tilemap_addr_buf;
	logic [CACHE_COUNT-1:0]        r_hit_hot;
	logic                          r_hit_valid;

	logic s0_ready; // Set by the cache controller.

	logic  load_primary, load_buffer, unload_buffer;
	assign load_primary  = pixel_ready && pixel_valid && (!r_valid || s0_ready) && !r_valid_buf;
	assign load_buffer   = pixel_ready && pixel_valid && r_valid && !s0_ready;
	assign unload_buffer = s0_ready && r_valid_buf;

	// Stop input when both entries are occupied.
	assign pixel_ready = !r_valid_buf;

	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			r_valid     <= 0;
			r_valid_buf <= 0;
		end else begin
			if (load_primary || unload_buffer) r_valid <= 1;
			else if (s0_ready)                 r_valid <= 0;

			if (load_buffer)        r_valid_buf <= 1;
			else if (unload_buffer) r_valid_buf <= 0;

			if (load_buffer) begin
				r_data_buf         <= s_data;
				r_offset_word_buf  <= pixel_offset[5:2];
				r_offset_lane_buf  <= pixel_offset[1:0];
				r_offset_mask_buf  <= pixel_offset_mask;
				r_tilemap_addr_buf <= vfb_linear_tile_addr(pixel_tile_id);
			end
			if (load_primary) begin
				r_data         <= s_data;
				r_offset_word  <= pixel_offset[5:2];
				r_offset_lane  <= pixel_offset[1:0];
				r_offset_mask  <= pixel_offset_mask;
				r_tilemap_addr <= vfb_linear_tile_addr(pixel_tile_id);
			end else if (unload_buffer) begin
				r_data         <= r_data_buf;
				r_offset_word  <= r_offset_word_buf;
				r_offset_lane  <= r_offset_lane_buf;
				r_offset_mask  <= r_offset_mask_buf;
				r_tilemap_addr <= r_tilemap_addr_buf;
			end
		end
	end

	logic                          s0_valid;
	logic                          s0_eof;
	logic [3:0]                    s0_frame_age;
	logic [15:0]                   s0_pixel_data;
	logic [3:0]                    s0_offset_word;
	logic [1:0]                    s0_offset_lane;
	logic [63:0]                   s0_offset_mask;
	logic [15:0]                   s0_tile_id;
	logic [VFB_TILEMAP_ADDR_W-1:0] s0_tilemap_addr;

	assign s0_valid        = r_valid;
	assign s0_eof          = r_data[42];
	assign s0_frame_age    = r_data[41:38];
	assign s0_pixel_data   = r_data[37:22];
	assign s0_tile_id      = r_data[15:0];
	assign s0_offset_word  = r_offset_word;
	assign s0_offset_lane  = r_offset_lane;
	assign s0_offset_mask  = r_offset_mask;
	assign s0_tilemap_addr = r_tilemap_addr;

	// Read-modify-write states.
	typedef enum logic [3:0] {
		RMW_IDLE,
		RMW_READ,
		RMW_READ2,
		RMW_ORDER,
		RMW_BLEND,
		RMW_WAIT_FILL,
		RMW_WAIT_FILL_FINISH,
		RMW_MODIFY,
		RMW_WAIT_DIRTY_BIT,
		RMW_FLUSH_ALL,
		RMW_WAIT_FLUSH_REQ_LOW
	} rmw_state_t;
	rmw_state_t rmw_state;

	wire [28:0] draw_buf_base = vfb_buffer_base(buf_draw);

	logic [3:0] s1_offset_word;
	logic [1:0] s1_offset_lane;
	logic [1:0] s1_cache_idx;
	logic [1:0] hit_idx;

	logic       flush_active = 0;
	logic [1:0] flush_active_idx;
	logic       flush_active_is_eof = 0;  // Frame flush tag for the active burst.
	logic       flush_contaminated  = 0;  // Active slot changed during its flush.

	// Cache RAM writes take effect one clock after the write controls are registered.
	logic        cache_wr_en [0:CACHE_COUNT-1];
	logic        cache_wr_full [0:CACHE_COUNT-1];     // 1: full-word fill; 0: 16-bit pixel write
	logic [3:0]  cache_wr_word [0:CACHE_COUNT-1];
	logic [1:0]  cache_wr_lane [0:CACHE_COUNT-1];     // 16-bit lane within the word
	logic [15:0] cache_wr_pixel_q;                    // shared partial write data
	logic [63:0] cache_wr_data_64 [0:CACHE_COUNT-1];  // full write data (fill)

	// Register one word index for all slots. RMW_READ loads each 64-bit word
	// into cache_ram_out. RMW_READ2 selects the requested slot and pixel.
	(* maxfan = 32 *) logic [3:0] cache_read_addr_q;

	logic [63:0] cache_ram_out [0:CACHE_COUNT-1];

	// Each cache slot holds one 8x8 tile as sixteen 64-bit words.
	(* ramstyle = "logic" *) logic [63:0] cache_ram [0:CACHE_COUNT-1][0:15];

	always_ff @(posedge clk_sys) begin
		for(int i=0; i<CACHE_COUNT; i++) begin
			if (cache_wr_en[i]) begin
				if (cache_wr_full[i]) begin
					cache_ram[i][cache_wr_word[i]] <= cache_wr_data_64[i];
				end else begin
					cache_ram[i][cache_wr_word[i]][{cache_wr_lane[i], 4'b0000} +: 16] <=
					    cache_wr_pixel_q;
				end
			end
		end

		for (int i=0; i<CACHE_COUNT; i++) begin
			cache_ram_out[i] <= cache_ram[i][cache_read_addr_q];
		end
	end

	logic        cache_valid [0:CACHE_COUNT-1];
	logic        cache_dirty [0:CACHE_COUNT-1];
	logic [15:0] cache_tile_id [0:CACHE_COUNT-1];
	logic [63:0] cache_bitmap [0:CACHE_COUNT-1];

	// Each bit selects one of the four tile slots.
	logic [CACHE_COUNT-1:0] cache_hit_hot;
	logic                   cache_hit;
	logic                   dirty_hit;

	logic [CACHE_COUNT-1:0] slot_dirty_hit;
	always_comb begin
		hit_idx        =  0;
		slot_dirty_hit = '0;
		for (int i=0; i<CACHE_COUNT; i++) begin
			if (cache_hit_hot[i]) hit_idx = i[1:0];
			slot_dirty_hit[i] = cache_bitmap[i][{s0_offset_word, s0_offset_lane}];
		end
		cache_hit = |cache_hit_hot;

		// Test the requested pixel against each matching bitmap.
		dirty_hit = |(cache_hit_hot & slot_dirty_hit);
	end

	assign cache_hit_hot = r_hit_hot;

	// Pseudo-LRU replacement.
	logic [2:0] plru_state      = 3'b0;
	wire  [1:0] plru_victim_way = {plru_state[0], plru_state[0] ? plru_state[2] : plru_state[1]};

	// Register slot state before replacement selection.
	logic [CACHE_COUNT-1:0] slot_dirty;

	always_ff @(posedge clk_sys) begin
		for (int i=0; i<CACHE_COUNT; i++) begin
			slot_dirty[i] <= cache_valid[i] && cache_dirty[i];
		end
	end

	// Search from the PLRU victim with wraparound. The caller checks that the mask is nonempty.
	function automatic [1:0] select_slot(input logic [3:0] mask, input logic [1:0] victim);
		if (mask[victim])             select_slot = victim;
		else if (mask[victim + 2'd1]) select_slot = victim + 2'd1;
		else if (mask[victim + 2'd2]) select_slot = victim + 2'd2;
		else                          select_slot = victim + 2'd3;
	endfunction

	// Register the selected free slot.
	logic [CACHE_COUNT-1:0] slot_avail_d;
	logic [1:0]             free_idx_d;
	logic                   has_free_d;
	logic [1:0]             free_idx_q;
	logic                   has_free_q;

	always_comb begin
		for (int i=0; i<CACHE_COUNT; i++) begin
			slot_avail_d[i] = (!cache_valid[i] || !cache_dirty[i]);
		end

		has_free_d = |slot_avail_d;
		free_idx_d = select_slot(slot_avail_d, plru_victim_way);
	end

	// Registered eviction priority-encoder outputs.
	logic [1:0] lru_dirty_idx;
	logic       has_lru_dirty;

	always_ff @(posedge clk_sys) begin
		has_lru_dirty <= |slot_dirty;
		lru_dirty_idx <= select_slot(slot_dirty, plru_victim_way);
	end

	logic clearer_init_done;
	wire  draw_tile_dirty;

	logic [15:0] s1_pixel_data;
	logic [15:0] s1_tile_id;
	logic [1:0]  s1_alloc_idx;
	logic [63:0] s1_offset_mask_reg;

	// Keep the selected slot fixed while waiting for DDRAM.
	logic [1:0] flush_evict_idx;

	// Update replacement history.
	logic       s1_lru_en  = 0;
	logic [1:0] s1_lru_idx = 0;

	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			plru_state <= 3'b0;
		end else if (s1_lru_en) begin
			plru_state[0] <= ~s1_lru_idx[1];
			if (s1_lru_idx[1] == 1'b0) plru_state[1] <= ~s1_lru_idx[0];
			else                       plru_state[2] <= ~s1_lru_idx[0];
		end
	end

	// Select the cached pixel after the RAM read.
	logic [15:0] s2_cached_pixel;
	always_ff @(posedge clk_sys) begin
		if (rmw_state == RMW_READ2) begin
			s2_cached_pixel <= cache_ram_out[s1_cache_idx][{s1_offset_lane, 4'b0000} +: 16];
		end
	end

	// RMW_ORDER registers the channel sums. RMW_BLEND selects the pixel for RMW_MODIFY.
	wire [2:0] c_old = s2_cached_pixel[15:13];
	wire [2:0] c_new = s1_pixel_data[15:13];
	wire [8:0] z_old = s2_cached_pixel[8:0];
	wire [8:0] z_new = s1_pixel_data[8:0];
	wire [8:0] z_hi  = (z_old >= z_new) ? z_old : z_new;
	wire [8:0] z_lo  = (z_old >= z_new) ? z_new : z_old;
	wire [9:0] z_soft_overlap = {1'b0, z_hi} + {2'b00, z_lo[8:1]};

	function automatic logic [9:0] soft_cross_channel(
		input logic       old_en,
		input logic       new_en,
		input logic [8:0] old_z_in,
		input logic [8:0] new_z_in,
		input logic [9:0] overlap_z
	);
		begin
			if (old_en && new_en) begin
				soft_cross_channel = overlap_z;
			end else if (old_en) begin
				soft_cross_channel = {1'b0, old_z_in};
			end else if (new_en) begin
				soft_cross_channel = {1'b0, new_z_in};
			end else begin
				soft_cross_channel = 10'd0;
			end
		end
	endfunction

	logic [9:0] r_sum, g_sum, b_sum;
	assign r_sum = soft_cross_channel(c_old[2], c_new[2], z_old, z_new, z_soft_overlap);
	assign g_sum = soft_cross_channel(c_old[1], c_new[1], z_old, z_new, z_soft_overlap);
	assign b_sum = soft_cross_channel(c_old[0], c_new[0], z_old, z_new, z_soft_overlap);

	logic [9:0] blend_r_q, blend_g_q, blend_b_q;
	logic [11:0] total_energy;
	assign total_energy = blend_r_q + blend_g_q + blend_b_q;

	logic [2:0] c_out;
	assign c_out = c_old | c_new;

	logic [11:0] z_out_full;
	always_comb begin
		case (c_out)
			3'b001, 3'b010, 3'b100: z_out_full = total_energy;
			3'b011, 3'b101, 3'b110: z_out_full = total_energy >> 1;
			3'b111: z_out_full = (total_energy + (total_energy >> 2)) >> 2; // Approximate /3.
			default: z_out_full = 12'd0;
		endcase
	end

	logic [8:0] final_z;
	assign final_z = (z_out_full > 12'd511) ? 9'd511 : z_out_full[8:0];

	logic [15:0] blended_pixel;
	assign blended_pixel = {c_out, s1_pixel_data[12:9], final_z};
	logic [15:0] write_pixel_q;

	logic        flush_all                  = 0;
	logic  [1:0] eof_flush_idx              = 0;
	logic        flush_done_out             = 0;
	assign       flush_done                 = flush_done_out;
	wire         normal_flush_releases_slot = flush_done_in && !flush_all && !flush_contaminated &&
	                                          !cache_wr_en[flush_active_idx];

	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			has_free_q <= 1'b0;
			free_idx_q <= 2'd0;
		end else if (normal_flush_releases_slot) begin
			// Make the released slot visible without issuing another eviction
			// while the registered metadata catches up.
			has_free_q <= 1'b1;
			free_idx_q <= flush_active_idx;
		end else begin
			has_free_q <= has_free_d;
			free_idx_q <= free_idx_d;
		end
	end

	logic [3:0] flush_beat_int = 0;

	wire [1:0] flush_read_idx = flush_active ? flush_active_idx : flush_evict_idx;

	// Preload words 0/1 and per-slot word 2 while arbitration is pending.
	// Accepted beats advance registered words; stalls hold the output word.
	logic [63:0] flush_data_cur;
	logic [63:0] flush_data_nxt;
	logic [63:0] flush_bitmap_reg;
	logic [63:0] flush_prefetch_q [0:CACHE_COUNT-1];
	(* preserve, dont_merge *)
	logic [15:0] flush_fetch_hot_q [0:CACHE_COUNT-1];
	wire  [63:0] flush_fetch_data [0:CACHE_COUNT-1];

	genvar flush_slot, flush_bit, flush_word;
	generate
		for (flush_slot = 0; flush_slot < CACHE_COUNT; flush_slot++) begin : flush_word_select
			for (flush_bit = 0; flush_bit < 64; flush_bit++) begin : data_bit
				wire [15:0] selected_bits;
				for (flush_word = 0; flush_word < 16; flush_word++) begin : word_bit
					assign selected_bits[flush_word] =
					    cache_ram[flush_slot][flush_word][flush_bit] &
					    flush_fetch_hot_q[flush_slot][flush_word];
				end
				assign flush_fetch_data[flush_slot][flush_bit] = |selected_bits;
			end
		end
	endgenerate

	always_ff @(posedge clk_sys) begin
		if (flush_advance) begin
			flush_data_cur <= flush_data_nxt;
			flush_data_nxt <= flush_prefetch_q[flush_read_idx];
			for (int i = 0; i < CACHE_COUNT; i++) begin
				flush_prefetch_q[i] <= flush_fetch_data[i];
				// After accepting beat N, rotate the one-hot selector to word N+4 (mod 16)
				// so each bit packs into its local FF ALM instead of a shared comparator LUT.
				flush_fetch_hot_q[i] <= {flush_fetch_hot_q[i][14:0], flush_fetch_hot_q[i][15]};
			end
		end else if (flush_ready && !flush_active) begin
			flush_bitmap_reg <= cache_bitmap[flush_evict_idx];
			flush_data_cur   <= cache_ram[flush_evict_idx][4'd0];
			flush_data_nxt   <= cache_ram[flush_evict_idx][4'd1];
			for (int i = 0; i < CACHE_COUNT; i++) begin
				flush_prefetch_q[i]  <= cache_ram[i][4'd2];
				flush_fetch_hot_q[i] <= 16'h0008;
			end
		end
	end

	// Flush masking initializes unwritten pixels to zero.
	assign flush_din = {flush_bitmap_reg[{flush_beat_int, 2'd3}] ? flush_data_cur[63:48] : 16'd0,
	                    flush_bitmap_reg[{flush_beat_int, 2'd2}] ? flush_data_cur[47:32] : 16'd0,
	                    flush_bitmap_reg[{flush_beat_int, 2'd1}] ? flush_data_cur[31:16] : 16'd0,
	                    flush_bitmap_reg[{flush_beat_int, 2'd0}] ? flush_data_cur[15:0] : 16'd0};

	// Each tile is sixteen 64-bit words.
	assign flush_burstcnt = 8'd16;

	// Write the complete 64-bit word; pixels absent from the bitmap are written as zero.
	assign flush_be = 8'hFF;

	logic  [3:0] fill_beat_int =     0;
	assign       fill_burstcnt = 8'd16;

	always_ff @(posedge clk_sys)
		cache_read_addr_q <= (rmw_state == RMW_IDLE) ? s0_offset_word : s1_offset_word;

	// Synchronous tilemap lookup status for a cache miss.
	logic s1_dirty_valid = 0;
	logic s1_tile_clean  = 0;

	logic [VFB_TILEMAP_ADDR_W-1:0] s1_tilemap_addr;
	logic [VFB_TILEMAP_ADDR_W-1:0] rmw_tilemap_addr_q;
	logic                          rmw_tilemap_mark_q;
	wire  [VFB_TILEMAP_ADDR_W-1:0] draw_tilemap_addr = rmw_tilemap_mark_q ? rmw_tilemap_addr_q
	                                                                      : s0_tilemap_addr;

	vfb_dirty_maps #(
		.BUFFER_COUNT(BUFFER_COUNT),
		.BUF_IDX_W(BUF_IDX_W)
	) dirty_maps (
		.clk_sys(clk_sys), .rst_sys(rst_sys), .FB_HEIGHT(FB_HEIGHT),
		.clearer_init_done(clearer_init_done),
		.clear_req(clear_req), .clear_buf_idx(clear_buf_idx), .clear_done(clear_done),
		.buf_draw(buf_draw), .buf_draw_hot(buf_draw_hot),
		.draw_tilemap_addr(draw_tilemap_addr), .draw_mark(rmw_tilemap_mark_q),
		.draw_tile_dirty(draw_tile_dirty),
		.buf_display(buf_display), .display_valid(display_valid),
		.display_tile_addr(display_tile_addr), .display_tile_dirty(display_tile_dirty),
		.compose_tilemap_addr(compose_tilemap_addr),
		.compose_tilemap_write_hot(compose_tilemap_write_hot),
		.compose_tilemap_write_din(compose_tilemap_write_din),
		.compose_tilemap_dout(compose_tilemap_dout)
	);

	// Match cache tags before selecting the next input entry.
	logic [CACHE_COUNT-1:0] primary_tag_match_hot;
	logic [CACHE_COUNT-1:0] buffered_tag_match_hot;
	logic [CACHE_COUNT-1:0] current_tag_match_hot;
	always_comb begin
		primary_tag_match_hot  = '0;
		buffered_tag_match_hot = '0;
		current_tag_match_hot  = '0;
		for (int i=0; i<CACHE_COUNT; i++) begin
			primary_tag_match_hot[i]  = cache_valid[i] && (cache_tile_id[i] == pixel_tile_id);
			buffered_tag_match_hot[i] = cache_valid[i] && (cache_tile_id[i] == r_data_buf[15:0]);
			current_tag_match_hot[i]  = cache_valid[i] && (cache_tile_id[i] == s0_tile_id);
		end
	end

	wire fast_tag_allocation = (rmw_state == RMW_WAIT_DIRTY_BIT) && s1_dirty_valid && has_free_q &&
	                           s1_tile_clean;
	wire fill_tag_allocation = (rmw_state == RMW_WAIT_FILL) && fill_data_valid &&
	                           (fill_beat_int == 4'd15);
	wire tag_map_unstable    = (rmw_state == RMW_FLUSH_ALL) || fast_tag_allocation ||
	                           fill_tag_allocation;

	// draw_ready can lag a buffer handoff by one clock. The flush state
	// holds off new cache writes until flush_req drops and RMW_IDLE resumes.
	assign s0_ready = (rmw_state == RMW_IDLE) && clearer_init_done && draw_ready && !flush_req &&
	                  (!s0_valid || r_hit_valid);

	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			r_hit_hot   <=   '0;
			r_hit_valid <= 1'b0;
		end else if (tag_map_unstable) begin
			r_hit_valid <= 1'b0;
		end else if (load_primary) begin
			r_hit_hot   <= primary_tag_match_hot;
			r_hit_valid <= 1'b1;
		end else if (unload_buffer) begin
			r_hit_hot   <= buffered_tag_match_hot;
			r_hit_valid <= 1'b1;
		end else if (r_valid && !r_hit_valid) begin
			r_hit_hot   <= current_tag_match_hot;
			r_hit_valid <= 1'b1;
		end else if (s0_ready && r_valid) begin
			r_hit_valid <= 1'b0;
		end
	end

	// Cache controller.
	always_ff @(posedge clk_sys) begin
		if (rst_sys) begin
			rmw_state            <= RMW_IDLE;
			fill_ready           <=    0;
			flush_ready          <=    0;
			flush_active         <=    0;
			flush_all            <=    0;
			flush_done_out       <=    0;
			eof_token_popped     <=    0;
			eof_frame_age_popped <= 4'd0;
			flush_beat_int       <=    0;
			fill_beat_int        <=    0;
			s1_dirty_valid       <= 1'b0;
			s1_tile_clean        <= 1'b0;
			s1_tilemap_addr      <=   '0;
			rmw_tilemap_addr_q   <=   '0;
			rmw_tilemap_mark_q   <= 1'b0;
			for(int i=0; i<CACHE_COUNT; i++) begin
				cache_valid[i]  <= 0;
				cache_dirty[i]  <= 0;
				cache_bitmap[i] <= 0;
				cache_wr_en[i]  <= 0;
			end
		end else begin

			eof_token_popped     <= 0;
			eof_frame_age_popped <= s0_frame_age;
		eof_tick_popped    <= s0_pixel_data;
		eof_elapsed_popped <= s0_tile_id;
			flush_done_out       <= 0;

			// Clear the cache write and LRU enables unless this cycle requests an update.
			for (int i=0; i<CACHE_COUNT; i++) cache_wr_en[i] <= 0;
			s1_lru_en          <=    0;
			rmw_tilemap_mark_q <= 1'b0;

			// A normal flush releases an unchanged slot. A frame flush clears
			// all slots after the last one has been processed.
			if (flush_done_in) begin
				flush_active       <= 0;
				flush_contaminated <= 0;

				if (normal_flush_releases_slot) begin
					cache_dirty[flush_active_idx] <= 0;
				end
			end

			// When the cache sees flush_grant, the bitmap and first three words are ready.
			// flush_advance steps the data pipeline on each accepted DDRAM beat.
			if (flush_ready && flush_grant) begin
				flush_ready         <= 0;
				flush_active        <= 1;
				flush_active_idx    <= flush_evict_idx;
				flush_active_is_eof <= flush_all;

				// A cache write on this edge may be newer than the prepared flush word.
				flush_contaminated <= cache_wr_en[flush_evict_idx];

			end else if (flush_active && cache_wr_en[flush_active_idx]) begin
				// A write during the burst makes the DDRAM copy outdated.
				flush_contaminated <= 1;
			end

			if (fill_ready && fill_grant) begin
				fill_ready <= 0;
			end

			if (flush_advance)   flush_beat_int <= flush_beat_int + 1'b1;
			if (fill_data_valid) fill_beat_int  <= fill_beat_int + 1'b1;

			case (rmw_state)
				RMW_IDLE: begin
					if (flush_req || flush_all) begin
						flush_all     <= 1;
						eof_flush_idx <= 0;
						rmw_state     <= RMW_FLUSH_ALL;
					end else if (s0_valid && s0_ready) begin
						if (s0_eof) begin
							// Discard queued EOF tokens while reset propagates through the cache.
							eof_token_popped <= !reset_active;
						end else begin
							s1_pixel_data      <= s0_pixel_data;
							s1_tile_id         <= s0_tile_id;
							s1_tilemap_addr    <= s0_tilemap_addr;
							s1_offset_word     <= s0_offset_word;
							s1_offset_lane     <= s0_offset_lane;
							s1_offset_mask_reg <= s0_offset_mask;

							// Capture the incoming pixel for a direct cache write.
							cache_wr_pixel_q <= s0_pixel_data;
							for (int i=0; i<CACHE_COUNT; i++) begin
								cache_wr_full[i] <= 0;
								cache_wr_word[i] <= s0_offset_word;
								cache_wr_lane[i] <= s0_offset_lane;
							end

							for (int i=0; i<CACHE_COUNT; i++) begin
								if (cache_hit_hot[i]) begin
									cache_dirty[i]  <= 1'b1;
									cache_bitmap[i] <= cache_bitmap[i] | s0_offset_mask;
									if (!slot_dirty_hit[i]) begin
										cache_wr_en[i] <= 1;
									end
								end
							end

							if (cache_hit) begin
								s1_lru_en  <= 1;
								s1_lru_idx <= hit_idx;

								// Keep the selected slot for a possible RMW operation.
								s1_cache_idx <= hit_idx;

								if (dirty_hit) begin
									// Existing pixel: read and blend.
									rmw_state <= RMW_READ;
								end
							end else begin
								// Cache miss: read the tilemap.
								s1_dirty_valid <= 0;
								rmw_state      <= RMW_WAIT_DIRTY_BIT;
							end
						end
					end
				end

				RMW_WAIT_DIRTY_BIT: begin
					if (!s1_dirty_valid) begin
						// Wait for the synchronous tilemap result.
						s1_dirty_valid <= 1;
						s1_tile_clean  <= !draw_tile_dirty;
					end else begin
						if (has_free_q) begin
							if (s1_tile_clean) begin
								// Clean tile: allocate and write directly.
								cache_valid[free_idx_q]   <= 1;
								cache_tile_id[free_idx_q] <= s1_tile_id;
								cache_dirty[free_idx_q]   <= 1;
								cache_bitmap[free_idx_q]  <= s1_offset_mask_reg;

								s1_lru_en  <= 1;
								s1_lru_idx <= free_idx_q;

								cache_wr_en[free_idx_q]   <= 1;
								cache_wr_full[free_idx_q] <= 0;
								cache_wr_word[free_idx_q] <= s1_offset_word;
								cache_wr_lane[free_idx_q] <= s1_offset_lane;
								cache_wr_pixel_q          <= s1_pixel_data;
								rmw_tilemap_addr_q        <= s1_tilemap_addr;
								rmw_tilemap_mark_q        <= 1'b1;

								rmw_state <= RMW_IDLE;
							end else begin
								// Dirty tile: fetch it from DDRAM.
								fill_ready    <= 1;
								fill_beat_int <= 0;
								fill_addr     <= vfb_tile_word_addr(draw_buf_base, s1_tile_id);
								s1_alloc_idx  <= free_idx_q;
								rmw_state     <= RMW_WAIT_FILL;
							end
						end else begin
							// All slots are dirty; flush one before retrying.
							if (has_lru_dirty && !flush_ready && !flush_active) begin
								flush_ready     <= 1;
								flush_beat_int  <= 0;
								flush_evict_idx <= lru_dirty_idx;
								flush_addr      <= vfb_tile_word_addr(draw_buf_base,
								                                      cache_tile_id[lru_dirty_idx]);
							end
						end
					end
				end

				RMW_FLUSH_ALL: begin
					if (cache_valid[eof_flush_idx] && cache_dirty[eof_flush_idx]) begin
						if (!flush_ready && !flush_active) begin
							flush_ready     <= 1;
							flush_beat_int  <= 0;
							flush_evict_idx <= eof_flush_idx; // Select slot for flush pre-read.
							flush_addr      <= vfb_tile_word_addr(draw_buf_base,
							                                      cache_tile_id[eof_flush_idx]);
						end
					end

					if ((cache_valid[eof_flush_idx] && cache_dirty[eof_flush_idx] &&
					     flush_active && flush_active_idx == eof_flush_idx &&
					     flush_done_in && flush_active_is_eof) ||
					    !(cache_valid[eof_flush_idx] && cache_dirty[eof_flush_idx])) begin

						if (eof_flush_idx == 2'(CACHE_COUNT - 1)) begin
							flush_all      <= 0;
							rmw_state      <= RMW_WAIT_FLUSH_REQ_LOW;
							flush_done_out <= 1;
							for (int i=0; i<CACHE_COUNT; i++) begin
								cache_valid[i]  <= 0;
								cache_dirty[i]  <= 0;
								cache_bitmap[i] <= 0;
							end
						end else begin
							eof_flush_idx <= eof_flush_idx + 2'd1;
						end
					end
				end

				RMW_WAIT_FILL: begin
					if (fill_data_valid) begin
						cache_wr_en[s1_alloc_idx]      <= 1;
						cache_wr_full[s1_alloc_idx]    <= 1;
						cache_wr_word[s1_alloc_idx]    <= fill_beat_int;
						cache_wr_data_64[s1_alloc_idx] <= fill_data;
					end
					if (fill_data_valid && fill_beat_int == 4'd15) begin
						cache_valid[s1_alloc_idx]   <= 1;
						cache_tile_id[s1_alloc_idx] <= s1_tile_id;
						// The filled tile now contains every pixel.
						cache_bitmap[s1_alloc_idx] <= 64'hFFFFFFFFFFFFFFFF;
						cache_dirty[s1_alloc_idx]  <=                    0;

						s1_lru_en    <= 1;
						s1_lru_idx   <= s1_alloc_idx;
						s1_cache_idx <= s1_alloc_idx;

						rmw_state    <= RMW_WAIT_FILL_FINISH;
					end
				end

				RMW_WAIT_FILL_FINISH: begin
					rmw_state <= RMW_READ;
				end

				RMW_READ:  begin
					// Wait one clock while cache_ram_out registers the requested 64-bit word.
					rmw_state <= RMW_READ2;
				end
				RMW_READ2: begin
					// Select the requested slot and pixel.
					rmw_state <= RMW_ORDER;
				end

				RMW_ORDER: begin
					blend_r_q <= r_sum;
					blend_g_q <= g_sum;
					blend_b_q <= b_sum;
					rmw_state <= RMW_BLEND;
				end
				RMW_BLEND: begin
					// A refilled tile may contain untouched pixels. Preserve a
					// first hit exactly, including white and its draw phase.
					write_pixel_q <= (s2_cached_pixel[8:0] == 0) ? s1_pixel_data : blended_pixel;
					rmw_state        <= RMW_MODIFY;
				end

				RMW_MODIFY: begin
					cache_wr_en[s1_cache_idx]   <= 1;
					cache_wr_full[s1_cache_idx] <= 0;
					cache_wr_word[s1_cache_idx] <= s1_offset_word;
					cache_wr_lane[s1_cache_idx] <= s1_offset_lane;
					cache_wr_pixel_q <= write_pixel_q;

					cache_bitmap[s1_cache_idx] <= cache_bitmap[s1_cache_idx] | s1_offset_mask_reg;
					cache_dirty[s1_cache_idx]  <= 1'b1;
					rmw_state                  <= RMW_IDLE;
				end

				RMW_WAIT_FLUSH_REQ_LOW: begin
					if (!flush_req) begin
						rmw_state      <= RMW_IDLE;
						flush_done_out <= 0;
					end else begin
						flush_done_out <= 1;
					end
				end
			endcase
		end
	end
endmodule
`default_nettype wire

// ============================================================================
// Local bloom stage for the delayed primary stream.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Applies the bloom source curve, runs the local blur passes, and combines
// the result with the primary image.
// ============================================================================

`default_nettype none

module vfb_filter (
	input  wire         clk_sys,
	input  wire         ce_pix,
	input  wire         reset,

	// Bloom controls
	input  wire  [2:0]  osd_bloom_width,
	input wire [23:0] rgb_in,
	input  wire  [1:0]  bloom_exp,
	input  wire  [9:0]  bloom_curve_gain,
	input  wire         half_v,

	// Delayed primary image
	input  wire  [15:0] CANONICAL_IN,
	input  wire         VGA_HS_IN,
	input  wire         VGA_VS_IN,
	input  wire         VGA_HBLANK_IN,
	input  wire         VGA_VBLANK_IN,

	// Filtered 10-bit RGB101010 output
	output logic [9:0]  VGA_R_OUT,
	output logic [9:0]  VGA_G_OUT,
	output logic [9:0]  VGA_B_OUT,
	output logic        VGA_HS_OUT,
	output logic        VGA_VS_OUT,
	output logic        VGA_HBLANK_OUT,
	output logic        VGA_VBLANK_OUT
);
	import vfb_layout_pkg::*;

	logic [2:0] osd_bloom_width_q  =   3'd0;
	logic [23:0] rgb_q;
	logic [1:0] bloom_exp_q        =   2'd0;
	logic [9:0] bloom_curve_gain_q = 10'd64;
	logic       half_v_q           =   1'b0;
	always_ff @(posedge clk_sys) begin
		osd_bloom_width_q  <= osd_bloom_width;
		bloom_exp_q        <= bloom_exp;
		bloom_curve_gain_q <= bloom_curve_gain;
		half_v_q           <= half_v;
	end

	logic [15:0] canonical_in_r;
	logic        vga_hs_in_r;
	logic        vga_vs_in_r;
	logic        vga_hblank_in_r;
	logic        vga_vblank_in_r;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			canonical_in_r  <= 16'd0;
			rgb_q           <= 24'd0;
			vga_hs_in_r     <=  1'b1;
			vga_vs_in_r     <=  1'b1;
			vga_hblank_in_r <=  1'b1;
			vga_vblank_in_r <=  1'b1;
		end else if (ce_pix) begin
			rgb_q <= rgb_in;
			canonical_in_r  <= CANONICAL_IN;
			vga_hs_in_r     <= VGA_HS_IN;
			vga_vs_in_r     <= VGA_VS_IN;
			vga_hblank_in_r <= VGA_HBLANK_IN;
			vga_vblank_in_r <= VGA_VBLANK_IN;
		end
	end

	// Bloom gain is in sixteenths. Wider kernels spread the light over more pixels.
	logic [8:0] bloom_comp_scale;
	always_comb begin
		case (osd_bloom_width_q)
			vfb_control_pkg::BLOOM_OFF:    bloom_comp_scale =   9'd0;
			vfb_control_pkg::BLOOM_THIN:   bloom_comp_scale =  9'd24;
			vfb_control_pkg::BLOOM_TIGHT:  bloom_comp_scale =  9'd43;
			vfb_control_pkg::BLOOM_SOFT:   bloom_comp_scale =  9'd80;
			vfb_control_pkg::BLOOM_NORMAL: bloom_comp_scale = 9'd114;
			vfb_control_pkg::BLOOM_BROAD:  bloom_comp_scale = 9'd180;
			vfb_control_pkg::BLOOM_WIDE_M: bloom_comp_scale = 9'd240;
			default:                       bloom_comp_scale = 9'd320; // BLOOM_WIDE
		endcase
	end

	logic en_p1, en_p2, en_p3;
	always_comb begin
		en_p1 = (osd_bloom_width_q >= vfb_control_pkg::BLOOM_THIN);
		en_p2 = (osd_bloom_width_q >= vfb_control_pkg::BLOOM_SOFT);
		en_p3 = (osd_bloom_width_q >= vfb_control_pkg::BLOOM_BROAD);
	end

	// Three blur passes delay the image by six lines. The composite adds three.
	// RGB, sync, and blanking align after nine lines and 35 pixel enables past
	// the input register (36 pixel enables port to port).
	logic [10:0] h_count;
	logic [10:0] h_count_d1;

	localparam int SYNC_DEPTH             = 1 << $bits(h_count);
	localparam int COMP_SERVICE_STAGE     = VFB_COMP_SERVICE_STAGE;
	localparam int COMP_OUTPUT_SYNC_STAGE = COMP_SERVICE_STAGE;
	localparam int COMP_WRITE_STAGE       = COMP_SERVICE_STAGE + 1;

	logic [COMP_OUTPUT_SYNC_STAGE:0] hs_pipe, vs_pipe, hb_pipe, vb_pipe;
	logic [3:0]                      sync_in_d1;
	wire                             vga_hblank_d = sync_in_d1[1];

	wire [3:0] sync_row [0:VFB_HALO_LOCAL_LINES];
	assign     sync_row[0] = sync_in_d1;

	genvar row;
	generate
		for (row = 0; row < VFB_HALO_LOCAL_LINES; row++) begin : sync_delay
			(* ramstyle = "M10K, no_rw_check" *) logic [3:0] line [0:SYNC_DEPTH-1];
			logic [3:0] data_q;

			always_ff @(posedge clk_sys) begin
				if (!reset && ce_pix) begin
					data_q           <= line[h_count];
					line[h_count_d1] <= sync_row[row];
				end
			end

			assign sync_row[row+1] = data_q;
		end
	endgenerate

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			hs_pipe      <=      '1;
			vs_pipe      <=      '1;
			hb_pipe      <=      '1;
			vb_pipe      <=      '1;
			h_count      <=      '0;
			sync_in_d1   <= 4'b1111;

			// Point the first post-reset write to unused address 2047 (past the longest
			// line) so it does not collide with the no_rw_check read at address 0.
			h_count_d1 <= '1;
		end else if (ce_pix) begin
			sync_in_d1   <= {vga_hs_in_r, vga_vs_in_r, vga_hblank_in_r, vga_vblank_in_r};

			// Horizontal Position moves HS. The start of horizontal blanking
			// keeps the sync memory on the raster's line period.
			if (vga_hblank_in_r && !vga_hblank_d) h_count <= 0;
			else if (h_count < '1) h_count <= h_count + 11'd1;

			h_count_d1 <= h_count;

			hs_pipe    <= {hs_pipe[COMP_OUTPUT_SYNC_STAGE-1:0], sync_row[VFB_HALO_LOCAL_LINES][3]};
			vs_pipe    <= {vs_pipe[COMP_OUTPUT_SYNC_STAGE-1:0], sync_row[VFB_HALO_LOCAL_LINES][2]};
			hb_pipe    <= {hb_pipe[COMP_OUTPUT_SYNC_STAGE-1:0], sync_row[VFB_HALO_LOCAL_LINES][1]};
			vb_pipe    <= {vb_pipe[COMP_OUTPUT_SYNC_STAGE-1:0], sync_row[VFB_HALO_LOCAL_LINES][0]};
		end
	end

	// Track horizontal position through the filter.
	logic [10:0] active_x;
	logic [10:0] ax_pipe [1:COMP_WRITE_STAGE];
	logic        ax_valid_pipe [1:COMP_WRITE_STAGE];

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			active_x <= 11'd0;
			for (int i = 1; i <= COMP_WRITE_STAGE; i++) ax_pipe[i]       <= 11'd0;
			for (int i = 1; i <= COMP_WRITE_STAGE; i++) ax_valid_pipe[i] <=  1'b0;
		end else if (ce_pix) begin
			if (vga_hblank_in_r) begin
				active_x <= 11'd0;
			end else begin
				if (active_x < 11'(VFB_MAX_ACTIVE_WIDTH-1)) active_x <= active_x + 11'd1;
			end

			ax_pipe[1] <= vga_hblank_in_r ? 11'd0 : active_x;
			for (int i = 2; i <= COMP_WRITE_STAGE; i++) ax_pipe[i] <= ax_pipe[i-1];

			ax_valid_pipe[1] <= !vga_hblank_in_r;
			for (int i = 2; i <= COMP_WRITE_STAGE; i++)
				ax_valid_pipe[i] <= ax_valid_pipe[i-1];
		end
	end

	logic [15:0] source_pixel;
	always_ff @(posedge clk_sys) begin
		if (ce_pix) source_pixel <= canonical_in_r;
	end

	logic [15:0] base_pixel;
	always_ff @(posedge clk_sys) if (ce_pix) base_pixel <= source_pixel;

	// Apply the bloom curve and gain to the DAC output before blurring.
	logic [29:0] bloom_src;
	vfb_bloom_source source_decode (
		.clk_sys         (clk_sys),
		.ce_pix          (ce_pix),
		.rgb_in(rgb_q),
		.bloom_exp       (bloom_exp_q),
		.bloom_curve_gain(bloom_curve_gain_q),
		.bloom_rgb       (bloom_src)
	);

	// Delay packed 16-bit primary pixels by six lines to align with bloom.
	// Decode RGB after the final alignment stage.
	(* ramstyle = "M10K, no_rw_check" *) logic [15:0] base_lb_0 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [15:0] base_lb_1 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [15:0] base_lb_2 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [15:0] base_lb_3 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [15:0] base_lb_4 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [15:0] base_lb_5 [0:VFB_MAX_ACTIVE_WIDTH-1];

	logic [15:0] base_lb_0_ram, base_lb_1_ram, base_lb_2_ram,
	             base_lb_3_ram, base_lb_4_ram, base_lb_5_ram;
	logic [10:0] base_cascade_addr;
	logic        base_cascade_valid;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			base_cascade_addr  <= 11'd0;
			base_cascade_valid <=  1'b0;
		end else if (ce_pix) begin
			base_cascade_addr  <= ax_pipe[1];
			base_cascade_valid <= ax_valid_pipe[1];

			base_lb_0_ram <= base_lb_0[ax_pipe[1]];
			base_lb_1_ram <= base_lb_1[ax_pipe[1]];
			base_lb_2_ram <= base_lb_2[ax_pipe[1]];
			base_lb_3_ram <= base_lb_3[ax_pipe[1]];
			base_lb_4_ram <= base_lb_4[ax_pipe[1]];
			base_lb_5_ram <= base_lb_5[ax_pipe[1]];

			if (ax_valid_pipe[2]) base_lb_0[ax_pipe[2]] <= base_pixel;

			if (base_cascade_valid) begin
				base_lb_1[base_cascade_addr] <= base_lb_0_ram;
				base_lb_2[base_cascade_addr] <= base_lb_1_ram;
				base_lb_3[base_cascade_addr] <= base_lb_2_ram;
				base_lb_4[base_cascade_addr] <= base_lb_3_ram;
				base_lb_5[base_cascade_addr] <= base_lb_4_ram;
			end
		end
	end

	// Two enables for the primary RAM and four for the Atari DAC.
	localparam int BASE_ALIGN_STAGES = COMP_SERVICE_STAGE - 2 - 4;
	logic [15:0]   base_align_pipe [1:BASE_ALIGN_STAGES];
	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			base_align_pipe[1] <= base_lb_5_ram;
			for (int i = 2; i <= BASE_ALIGN_STAGES; i++) base_align_pipe[i] <= base_align_pipe[i-1];
		end
	end

	wire [23:0] base_rgb;
	vfb_atari_dac primary_dac (
		.clk_sys(clk_sys), .ce_pix(ce_pix),
		.pixel(base_align_pipe[BASE_ALIGN_STAGES][14:0]), .rgb(base_rgb)
	);
	wire [29:0] base_primary_rgb = {2'd0, base_rgb[23:16], 2'd0, base_rgb[15:8], 2'd0, base_rgb[7:0]};

	// Three 10-bit bloom passes, clipping each intermediate aperture to visible bounds.
	logic [10:0] hc_p1, hc_p2;
	logic        hb_p1, hb_p2, vb_p1, vb_p2;
	logic [2:0]  source_vblank;
	always_ff @(posedge clk_sys) begin
		if (reset)
			source_vblank <= 3'b111;
		else if (ce_pix)
			source_vblank <= {source_vblank[1:0], vga_vblank_in_r};
	end
	logic [29:0] b_p1, b_p2, b_p3;

	vfb_blur bloom_pass1 (
		.clk_sys     (clk_sys),
		.ce_pix      (ce_pix),
		.reset       (reset),
		.active_x_in (ax_pipe[3]),
		.hblank_in   (!ax_valid_pipe[3]),
		.vblank_in   (source_vblank[2]),
		.enable      (en_p1),
		.half_v      (half_v_q),
		.rgb_in      (bloom_src),
		.active_x_out(hc_p1),
		.hblank_out  (hb_p1),
		.vblank_out  (vb_p1),
		.rgb_out     (b_p1)
	);
	vfb_blur bloom_pass2 (
		.clk_sys     (clk_sys),
		.ce_pix      (ce_pix),
		.reset       (reset),
		.active_x_in (hc_p1),
		.hblank_in   (hb_p1),
		.vblank_in   (vb_p1),
		.enable      (en_p2),
		.half_v      (half_v_q),
		.rgb_in      (b_p1),
		.active_x_out(hc_p2),
		.hblank_out  (hb_p2),
		.vblank_out  (vb_p2),
		.rgb_out     (b_p2)
	);
	vfb_blur bloom_pass3 (
		.clk_sys     (clk_sys),
		.ce_pix      (ce_pix),
		.reset       (reset),
		.active_x_in (hc_p2),
		.hblank_in   (hb_p2),
		.vblank_in   (vb_p2),
		.enable      (en_p3),
		.half_v      (half_v_q),
		.rgb_in      (b_p2),
		.active_x_out(),
		.hblank_out  (),
		.vblank_out  (),
		.rgb_out     (b_p3)
	);

	// Scale the 10-bit bloom result and clamp to 1023.
	logic [9:0] bloom_comp_r, bloom_comp_g, bloom_comp_b;
	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			logic [18:0] cr, cg, cb;
			cr = b_p3[29:20] * bloom_comp_scale;
			cg = b_p3[19:10] * bloom_comp_scale;
			cb = b_p3[9:0] * bloom_comp_scale;

			bloom_comp_r <= |cr[18:14] ? 10'd1023 : cr[13:4];
			bloom_comp_g <= |cg[18:14] ? 10'd1023 : cg[13:4];
			bloom_comp_b <= |cb[18:14] ? 10'd1023 : cb[13:4];
		end
	end

	logic [9:0] bcomp_r_d1, bcomp_g_d1, bcomp_b_d1;
	logic [9:0] bcomp_r_d2, bcomp_g_d2, bcomp_b_d2;
	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			bcomp_r_d1 <= bloom_comp_r;
			bcomp_g_d1 <= bloom_comp_g;
			bcomp_b_d1 <= bloom_comp_b;
			bcomp_r_d2 <= bcomp_r_d1;
			bcomp_g_d2 <= bcomp_g_d1;
			bcomp_b_d2 <= bcomp_b_d1;
		end
	end

	// Combine primary and bloom by channel maximum in 10-bit RGB101010.
	logic [9:0] comp_r, comp_g, comp_b;
	always_ff @(posedge clk_sys) begin
		if (ce_pix) begin
			comp_r <= (bcomp_r_d2 > base_primary_rgb[29:20]) ? bcomp_r_d2 : base_primary_rgb[29:20];
			comp_g <= (bcomp_g_d2 > base_primary_rgb[19:10]) ? bcomp_g_d2 : base_primary_rgb[19:10];
			comp_b <= (bcomp_b_d2 > base_primary_rgb[9:0]) ? bcomp_b_d2 : base_primary_rgb[9:0];
		end
	end

	(* ramstyle = "M10K, no_rw_check" *) logic [29:0] comp_lb_0 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [29:0] comp_lb_1 [0:VFB_MAX_ACTIVE_WIDTH-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [29:0] comp_lb_2 [0:VFB_MAX_ACTIVE_WIDTH-1];

	logic [29:0] clb_0, clb_1, clb_2, clb_2_d, clb_3;
	logic [29:0] comp_first;
	logic [10:0] comp_cascade_addr;
	logic        comp_cascade_valid;
	logic        comp_cascade_first;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			comp_cascade_addr  <= 11'd0;
			comp_cascade_valid <=  1'b0;
			comp_cascade_first <=  1'b0;
			// Left-edge extension becomes valid when the first column has
			// passed through all three line buffers.
			clb_2_d            <= comp_first;
		end else if (ce_pix) begin
			comp_cascade_addr  <= ax_pipe[COMP_SERVICE_STAGE];
			comp_cascade_valid <= ax_valid_pipe[COMP_SERVICE_STAGE];
			comp_cascade_first <= ax_valid_pipe[COMP_SERVICE_STAGE] &&
			                      !ax_valid_pipe[COMP_WRITE_STAGE];

			clb_0 <= comp_lb_0[ax_pipe[COMP_SERVICE_STAGE]];
			clb_1 <= comp_lb_1[ax_pipe[COMP_SERVICE_STAGE]];
			clb_2 <= comp_lb_2[ax_pipe[COMP_SERVICE_STAGE]];

			// The stage 30 read returns in clb_2 at stage 31. Two more pixel enables
			// carry it to clb_3. Blanking repeats the saved first column.
			clb_2_d <= comp_cascade_valid ? clb_2 : comp_first;
			clb_3   <= clb_2_d;

			if (ax_valid_pipe[COMP_WRITE_STAGE])
				comp_lb_0[ax_pipe[COMP_WRITE_STAGE]] <= {comp_r, comp_g, comp_b};

			if (comp_cascade_valid) begin
				comp_lb_1[comp_cascade_addr] <= clb_0;
				comp_lb_2[comp_cascade_addr] <= clb_1;
			end
			if (comp_cascade_first) comp_first <= clb_2;
		end
	end

	logic  [9:0] comp_r_d1, comp_g_d1, comp_b_d1;
	assign       comp_r_d1 = clb_3[29:20];
	assign       comp_g_d1 = clb_3[19:10];
	assign       comp_b_d1 = clb_3[9:0];

	// Register final outputs; sync takes an extra stage (out_*) because
	// hs_pipe[COMP_OUTPUT_SYNC_STAGE] leads clb_3 by one pixel enable.
	logic [9:0] mix_r, mix_g, mix_b;
	logic       mix_hs, mix_vs, mix_hblank, mix_vblank;
	logic       out_hs, out_vs, out_hblank, out_vblank;
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			mix_r          <= 10'd0;
			mix_g          <= 10'd0;
			mix_b          <= 10'd0;
			mix_hs         <=  1'b1;
			mix_vs         <=  1'b1;
			mix_hblank     <=  1'b1;
			mix_vblank     <=  1'b1;
			out_hs         <=  1'b1;
			out_vs         <=  1'b1;
			out_hblank     <=  1'b1;
			out_vblank     <=  1'b1;
			VGA_R_OUT      <= 10'd0;
			VGA_G_OUT      <= 10'd0;
			VGA_B_OUT      <= 10'd0;
			VGA_HS_OUT     <=  1'b1;
			VGA_VS_OUT     <=  1'b1;
			VGA_HBLANK_OUT <=  1'b1;
			VGA_VBLANK_OUT <=  1'b1;
		end else if (ce_pix) begin
			mix_r      <= comp_r_d1;
			mix_g      <= comp_g_d1;
			mix_b      <= comp_b_d1;
			mix_hs     <= hs_pipe[COMP_OUTPUT_SYNC_STAGE];
			mix_vs     <= vs_pipe[COMP_OUTPUT_SYNC_STAGE];
			mix_hblank <= hb_pipe[COMP_OUTPUT_SYNC_STAGE];
			mix_vblank <= vb_pipe[COMP_OUTPUT_SYNC_STAGE];

			out_hs     <= mix_hs;
			out_vs     <= mix_vs;
			out_hblank <= mix_hblank;
			out_vblank <= mix_vblank;

			VGA_R_OUT      <= mix_r;
			VGA_G_OUT      <= mix_g;
			VGA_B_OUT      <= mix_b;
			VGA_HS_OUT     <= out_hs;
			VGA_VS_OUT     <= out_vs;
			VGA_HBLANK_OUT <= out_hblank;
			VGA_VBLANK_OUT <= out_vblank;
		end
	end

endmodule
`default_nettype wire

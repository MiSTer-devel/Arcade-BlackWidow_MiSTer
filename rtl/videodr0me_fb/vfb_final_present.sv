// ============================================================================
// Final CRT presentation stage.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// This stage runs after primary, bloom, halo, and phosphor processing.
// Its settings affect only the final video output.
//
// Pipeline:
//   C1: add floor(B/7) to R and G to approximate Amplifone blue in Rec.709 (optional)
//   C2: channel mapping, B/W, or Toe color transform
//   C3: orientation-aware slot mask with bright-pixel gap closure
//   C4: final VGA-facing packet register
//
// RGB and sync/blank always travel as one packet.
// ============================================================================

`default_nettype none

module vfb_final_present (
	input  wire         clk_sys,
	input  wire         reset,
	input  wire         ce_pix,

	input  wire         color_space_amp709,
	input  wire  [2:0]  presentation_color,
	input  wire  [1:0]  slot_mask_mode,
	input  wire         slot_mask_rows,

	input  wire  [7:0]  VGA_R_IN,
	input  wire  [7:0]  VGA_G_IN,
	input  wire  [7:0]  VGA_B_IN,
	input  wire         VGA_HS_IN,
	input  wire         VGA_VS_IN,
	input  wire         VGA_HBLANK_IN,
	input  wire         VGA_VBLANK_IN,

	output logic [7:0]  VGA_R_OUT,
	output logic [7:0]  VGA_G_OUT,
	output logic [7:0]  VGA_B_OUT,
	output logic        VGA_HS_OUT,
	output logic        VGA_VS_OUT,
	output logic        VGA_HBLANK_OUT,
	output logic        VGA_VBLANK_OUT
);
	import vfb_control_pkg::CHANNEL_RGB, vfb_control_pkg::CHANNEL_RBG,
	       vfb_control_pkg::CHANNEL_GRB, vfb_control_pkg::CHANNEL_GBR,
	       vfb_control_pkg::CHANNEL_BRG, vfb_control_pkg::CHANNEL_BGR,
	       vfb_control_pkg::CHANNEL_BW;

	function automatic [5:0] div7_u8(input logic [7:0] value);
		logic [16:0] product_293;
		begin
			// Exact floor(value / 7) for every 8-bit input:
			// floor(n/7) == (n * 293) >> 11, for n=0..255.
			// 293 = 256 + 32 + 4 + 1, implemented as shift-add.
			product_293 =
				({9'd0, value} << 8) +
				({9'd0, value} << 5) +
				({9'd0, value} << 2) +
				{9'd0, value};
			div7_u8 = product_293[16:11];
		end
	endfunction

	function automatic [7:0] clamp_add_lift(
		input logic [7:0] channel,
		input logic [5:0] lift
	);
		logic [8:0] sum;
		begin
			sum = {1'b0, channel} + {3'b000, lift};
			clamp_add_lift = sum[8] ? 8'hff : sum[7:0];
		end
	endfunction

	function automatic [7:0] scale_14_16(input logic [7:0] channel);
		logic [10:0] scaled;
		begin
			// Exact round(channel * 14 / 16), reduced to
			// floor((channel * 7 + 4) / 8).
			scaled = ({3'd0, channel} << 3) -
			         {3'd0, channel} +
			         11'd4;
			scale_14_16 = scaled[10:3];
		end
	endfunction

	logic [7:0] cs_r;
	logic [7:0] cs_g;
	logic [7:0] cs_b;
	logic cs_hs;
	logic cs_vs;
	logic cs_hblank;
	logic cs_vblank;
	logic [2:0] cs_dominant_mask;

	logic [7:0] ch_r;
	logic [7:0] ch_g;
	logic [7:0] ch_b;
	logic ch_hs;
	logic ch_vs;
	logic ch_hblank;
	logic ch_vblank;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			cs_r <= 8'd0;
			cs_g <= 8'd0;
			cs_b <= 8'd0;
			cs_hs <= 1'b1;
			cs_vs <= 1'b1;
			cs_hblank <= 1'b1;
			cs_vblank <= 1'b1;
			cs_dominant_mask <= 3'b000;
		end else if (ce_pix) begin
			logic [5:0] blue_lift;
			logic any_source_channel;

			cs_hs <= VGA_HS_IN;
			cs_vs <= VGA_VS_IN;
			cs_hblank <= VGA_HBLANK_IN;
			cs_vblank <= VGA_VBLANK_IN;
			any_source_channel = |{VGA_R_IN, VGA_G_IN, VGA_B_IN};
			cs_dominant_mask <= {
				any_source_channel && (VGA_R_IN >= VGA_G_IN) && (VGA_R_IN >= VGA_B_IN),
				any_source_channel && (VGA_G_IN >= VGA_R_IN) && (VGA_G_IN >= VGA_B_IN),
				any_source_channel && (VGA_B_IN >= VGA_R_IN) && (VGA_B_IN >= VGA_G_IN)
			};

			if (VGA_HBLANK_IN || VGA_VBLANK_IN) begin
				cs_r <= 8'd0;
				cs_g <= 8'd0;
				cs_b <= 8'd0;
				cs_dominant_mask <= 3'b000;
			end else if (color_space_amp709) begin
				blue_lift = div7_u8(VGA_B_IN);
				cs_r <= clamp_add_lift(VGA_R_IN, blue_lift);
				cs_g <= clamp_add_lift(VGA_G_IN, blue_lift);
				cs_b <= VGA_B_IN;
			end else begin
				cs_r <= VGA_R_IN;
				cs_g <= VGA_G_IN;
				cs_b <= VGA_B_IN;
			end
		end
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			ch_r <= 8'd0;
			ch_g <= 8'd0;
			ch_b <= 8'd0;
			ch_hs <= 1'b1;
			ch_vs <= 1'b1;
			ch_hblank <= 1'b1;
			ch_vblank <= 1'b1;
		end else if (ce_pix) begin
			logic [9:0] grey_sum;
			logic [7:0] grey;

			ch_hs <= cs_hs;
			ch_vs <= cs_vs;
			ch_hblank <= cs_hblank;
			ch_vblank <= cs_vblank;

			grey_sum = {2'd0, cs_r} + {1'd0, cs_g, 1'b0} + {2'd0, cs_b};
			grey = grey_sum[9:2];

			case (presentation_color)
				CHANNEL_RGB: begin ch_r <= cs_r;        ch_g <= cs_g;        ch_b <= cs_b;        end
				CHANNEL_RBG: begin ch_r <= cs_r;        ch_g <= cs_b;        ch_b <= cs_g;        end
				CHANNEL_GRB: begin ch_r <= cs_g;        ch_g <= cs_r;        ch_b <= cs_b;        end
				CHANNEL_GBR: begin ch_r <= cs_g;        ch_g <= cs_b;        ch_b <= cs_r;        end
				CHANNEL_BRG: begin ch_r <= cs_b;        ch_g <= cs_r;        ch_b <= cs_g;        end
				CHANNEL_BGR: begin ch_r <= cs_b;        ch_g <= cs_g;        ch_b <= cs_r;        end
				CHANNEL_BW:  begin ch_r <= grey;        ch_g <= grey;        ch_b <= grey;        end
				default: begin // Toe
					case (cs_dominant_mask)
					3'b100: begin // Red -> pink
						ch_r <= cs_r;
						ch_g <= cs_g;
						ch_b <= cs_r;
					end
					3'b101: begin // Pink -> red
						ch_r <= cs_r;
						ch_g <= cs_g;
						ch_b <= cs_g;
					end
					default: begin
						ch_r <= cs_r;
						ch_g <= cs_g;
						ch_b <= cs_b;
					end
					endcase
				end
			endcase
		end
	end

	import vfb_control_pkg::SLOT_MASK_OFF;
	import vfb_control_pkg::SLOT_MASK_MILD;
	import vfb_control_pkg::SLOT_MASK_MEDIUM;
	import vfb_control_pkg::SLOT_MASK_MAX;
	logic [1:0] slot_mask_mode_q = SLOT_MASK_OFF;
	logic slot_mask_rows_q = 1'b0;
	always_ff @(posedge clk_sys) begin
		slot_mask_mode_q <= slot_mask_mode;
		slot_mask_rows_q <= slot_mask_rows;
	end

	function automatic [7:0] scale_half(input logic [7:0] channel);
		logic [8:0] rounded;
		begin
			rounded    = {1'b0, channel} + 9'd1;
			scale_half = rounded[8:1];
		end
	endfunction

	// Dim alternate columns or rows. Mild closes the gaps when any channel
	// reaches 200 to mimic bright strokes blooming across the mask.
	// Delay the Medium selection to C4 to align it with the 67% lookup.
	logic [7:0] medium_rgb [0:2];
	(* preserve, dont_retime *) logic selected_medium;
	genvar c;
	generate for (c = 0; c < 3; c = c + 1) begin : medium_channel
		(* romstyle = "M10K" *) logic [7:0] mask_rom [0:255];
		wire [7:0] channel_in = c == 0 ? ch_r : c == 1 ? ch_g : ch_b;
		initial begin
			for (int i = 0; i < 256; i = i + 1)
				mask_rom[i] = 8'((i * 67 + 50) / 100);
		end
		always_ff @(posedge clk_sys) if (ce_pix) medium_rgb[c] <= mask_rom[channel_in];
	end endgenerate

	logic [7:0] selected_r;
	logic [7:0] selected_g;
	logic [7:0] selected_b;
	logic       selected_hs;
	logic       selected_vs;
	logic       selected_hblank;
	logic       selected_vblank;

	logic slot_column_parity;
	logic slot_row_parity;
	logic slot_line_active;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			selected_r         <= 8'd0;
			selected_g         <= 8'd0;
			selected_b         <= 8'd0;
			selected_hs        <= 1'b1;
			selected_vs        <= 1'b1;
			selected_hblank    <= 1'b1;
			selected_vblank    <= 1'b1;
			selected_medium    <= 1'b0;
			slot_column_parity <= 1'b0;
			slot_row_parity    <= 1'b0;
			slot_line_active   <= 1'b0;
		end else if (ce_pix) begin
			logic gap_position;
			logic close_gap;

			selected_hs     <= ch_hs;
			selected_vs     <= ch_vs;
			selected_hblank <= ch_hblank;
			selected_vblank <= ch_vblank;

			gap_position = (slot_mask_mode_q != SLOT_MASK_OFF) &&
			               (slot_mask_rows_q ? slot_row_parity : slot_column_parity);
			close_gap    = (slot_mask_mode_q == SLOT_MASK_MILD) &&
			               ((ch_r >= 8'd200) || (ch_g >= 8'd200) || (ch_b >= 8'd200));
			selected_medium <= !ch_hblank && !ch_vblank && gap_position &&
			                   slot_mask_mode_q == SLOT_MASK_MEDIUM;

			if (ch_hblank || ch_vblank) begin
				selected_r         <= 8'd0;
				selected_g         <= 8'd0;
				selected_b         <= 8'd0;
				slot_column_parity <= 1'b0;
				if (ch_vblank) begin
					slot_row_parity  <= 1'b0;
					slot_line_active <= 1'b0;
				end else begin
					if (slot_line_active) slot_row_parity <= ~slot_row_parity;
					slot_line_active <= 1'b0;
				end
			end else begin
				if (gap_position && !close_gap) begin
					case (slot_mask_mode_q)
						SLOT_MASK_MAX: begin
							selected_r <= scale_half(ch_r);
							selected_g <= scale_half(ch_g);
							selected_b <= scale_half(ch_b);
						end
						default:       begin
							selected_r <= scale_14_16(ch_r);
							selected_g <= scale_14_16(ch_g);
							selected_b <= scale_14_16(ch_b);
						end
					endcase
				end else begin
					selected_r <= ch_r;
					selected_g <= ch_g;
					selected_b <= ch_b;
				end
				slot_column_parity <= ~slot_column_parity;
				slot_line_active   <= 1'b1;
			end
		end
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			VGA_R_OUT      <= 8'd0;
			VGA_G_OUT      <= 8'd0;
			VGA_B_OUT      <= 8'd0;
			VGA_HS_OUT     <= 1'b1;
			VGA_VS_OUT     <= 1'b1;
			VGA_HBLANK_OUT <= 1'b1;
			VGA_VBLANK_OUT <= 1'b1;
		end else if (ce_pix) begin
			VGA_R_OUT      <= selected_medium ? medium_rgb[0] : selected_r;
			VGA_G_OUT      <= selected_medium ? medium_rgb[1] : selected_g;
			VGA_B_OUT      <= selected_medium ? medium_rgb[2] : selected_b;
			VGA_HS_OUT     <= selected_hs;
			VGA_VS_OUT     <= selected_vs;
			VGA_HBLANK_OUT <= selected_hblank;
			VGA_VBLANK_OUT <= selected_vblank;
		end
	end

endmodule
`default_nettype wire

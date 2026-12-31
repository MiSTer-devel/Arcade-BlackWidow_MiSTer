// ============================================================================
// Capture the display size at startup, on a Direct Video change or on F4.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module atari_display_size (
	input  wire         clk_render,
	input  wire         init_reset,
	input  wire         main_ready,
	input  wire         direct_video,
	input  wire         timeout,
	input  wire         retry_toggle,
	input  wire  [11:0] hdmi_width,
	input  wire  [11:0] hdmi_height,
	output logic [11:0] width  = 12'd0,
	output logic [11:0] height = 12'd0
);
	// sys_top registers both dimensions on CLK_VIDEO. Its Direct Video mux
	// can change asynchronously. Qualify two matching samples of the pair.
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [23:0] size_meta  = 24'd0,
	             size_sync  = 24'd0;
	logic [23:0] size_prev  = 24'd0;
	logic        retry_seen =  1'b0;

	// Allow size_meta, size_sync and size_prev to refill before testing the pair.
	localparam logic [2:0] RETRY_CLOCKS   = 3'd4;
	localparam logic [2:0] CAPTURE_CLOCKS = 3'd3 + RETRY_CLOCKS;
	logic [2:0]            capture_q      = CAPTURE_CLOCKS;
	logic                  direct_q       = 1'b0;
	wire                   route_change   = direct_video != direct_q;
	wire                   retry_event    = retry_toggle != retry_seen;

	// Interlaced cropping needs at least one complete pair of lines.
	wire size_valid = size_sync == size_prev && size_sync[23:12] > 12'd200 &&
	                  size_sync[11:0] >= 12'd2;
	wire waiting    = height == 12'd0;

	always_ff @(posedge clk_render) begin
		size_meta  <= {hdmi_width, hdmi_height};
		size_sync  <= size_meta;
		size_prev  <= size_sync;
		retry_seen <= retry_toggle;
	end

	// A PLL unlock can stop clk_render. The reset releases synchronously after relock.
	// Main can adjust the scaler window after measuring DE. Keep the acquired
	// size until a route change or a successful F4 retry.
	always_ff @(posedge clk_render or posedge init_reset) begin
		if (init_reset) begin
			{width, height} <= 24'd0;
			capture_q       <= CAPTURE_CLOCKS;
			direct_q        <= 1'b0;
		end else begin
			direct_q <= direct_video;
			if (route_change) begin
				{width, height} <= 24'd0;
				capture_q       <= CAPTURE_CLOCKS;
			end else if (!main_ready) begin
				capture_q <= waiting ? CAPTURE_CLOCKS : 3'd0;
			end else if (direct_video) begin
				// Zero width disables cropping. A logical height of 240 keeps 120 Hz off in Auto.
				{width, height} <= {12'd0, 12'd240};
				capture_q       <= 3'd0;
			end else if (retry_event) begin
				capture_q <= CAPTURE_CLOCKS;
			end else if (waiting || capture_q != 3'd0) begin
				if (capture_q <= RETRY_CLOCKS && size_valid) begin
					{width, height} <= size_sync;
					capture_q       <= 3'd0;
				end else if (capture_q != 3'd0) begin
					capture_q <= capture_q - 1'b1;
				end else if (waiting && timeout) begin
					{width, height} <= {12'd0, 12'd240};
				end
			end
		end
	end
endmodule

`default_nettype wire

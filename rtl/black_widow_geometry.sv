//============================================================================
//  Black Widow, Gravitar and Lunar Battle vector geometry
//  Copyright (C) 2026 Videodr0me
//  SPDX-License-Identifier: GPL-3.0-or-later
//
//  Transform signed AVG coordinates about the center supplied by atari_video.
//  Test the raster bounds after scaling, zoom and orientation.
//============================================================================

`default_nettype none

module black_widow_geometry
(
	input  wire  signed [15:0] source_x,
	input  wire  signed [15:0] source_y,
	input  wire                mode_1080p,
	input  wire                mode_480p,
	input  wire                mode_240p,
	input  wire         [11:0] center_x,
	input  wire         [11:0] center_y,
	input  wire         [11:0] render_width,
	input  wire         [11:0] render_height,
	input  wire          [2:0] orientation,
	input  wire          [1:0] zoom,
	input  wire          [1:0] geometry_mode,
	output logic signed [23:0] raster_x,
	output logic signed [23:0] raster_y,
	output logic               beam_in_bounds
);

	import atari_config_pkg::*;

	localparam logic [1:0] ZOOM_OVERSCAN  = 2'd1;
	localparam logic [1:0] ZOOM_WIDE      = 2'd2;

	logic signed [10:0] gain_x, gain_y;
	logic signed [25:0] x_term, y_term;
	logic signed [23:0] scaled_x;
	logic signed [23:0] scaled_y;
	logic signed [23:0] selected_x;
	logic signed [23:0] selected_y;
	logic signed [23:0] presented_y;
	logic signed [23:0] oriented_x;
	logic signed [23:0] oriented_y;
	logic               quarter_turn;
	logic               output_x_negative;
	logic               output_y_negative;

	always_comb begin
		quarter_turn = (orientation == 3'd1) ||
		               (orientation == 3'd3) ||
		               (orientation == 3'd6) ||
		               (orientation == 3'd7);

		// Gains follow the game axes in units of 1/8192. Geometric matches the
		// horizontal scale to the vertical scale after rotation.
		gain_x = mode_1080p ? 11'sd784 : (mode_480p || mode_240p) ? 11'sd344 : 11'sd520;
		gain_y = mode_1080p ? 11'sd624 : (mode_480p || mode_240p) ? 11'sd280 : 11'sd416;
		if (geometry_mode == GEOM_LUNAR_BATTLE) begin
			// Lunar Battle's sizing grid reaches +/-8192. After a quarter turn
			// fit both axes to the available height, including the 3/4 step below.
			if (quarter_turn)
				gain_y = mode_1080p ? 11'sd716 : (mode_480p || mode_240p) ? 11'sd316 : 11'sd476;
			gain_x = gain_y;
		end else if (geometry_mode == GEOM_EQUAL) begin
			if (quarter_turn) gain_y = gain_x;
			else              gain_x = gain_y;
		end else if (!mode_480p && !mode_240p) begin
			// Adjust only screen width to frame the HD service rectangles at 4:3 or 3:4.
			// A quarter turn maps game Y to screen X.
			if (quarter_turn) begin
				if (geometry_mode == GEOM_GRAVITAR)
					gain_y = mode_1080p ? 11'sd639 : 11'sd424;
				else
					gain_y = mode_1080p ? 11'sd631 : 11'sd419;
			end else if (geometry_mode == GEOM_GRAVITAR)
				gain_x = mode_1080p ? 11'sd768 : 11'sd512;
			else
				gain_x = mode_1080p ? 11'sd776 : 11'sd518;
		end

		x_term = source_x * gain_x;
		y_term = source_y * gain_y;
		if (zoom == ZOOM_WIDE || quarter_turn) begin
			x_term = x_term - (x_term >>> 2);
			y_term = y_term - (y_term >>> 2);
		end
		// Overscan keeps 15/16 of Normal in every orientation. Quarter turns
		// already use the 3/4 scale, so Wide reduces them by a further 1/8.
		if (zoom == ZOOM_OVERSCAN) begin
			x_term = x_term - (x_term >>> 4);
			y_term = y_term - (y_term >>> 4);
		end else if (zoom == ZOOM_WIDE && quarter_turn) begin
			x_term = x_term - (x_term >>> 3);
			y_term = y_term - (y_term >>> 3);
		end
		// Correct the SD pixel aspect on raster X. At 240p halve raster Y before reflection.
		if (mode_480p || mode_240p) begin
			if (quarter_turn) y_term = y_term + (y_term >>> 3);
			else              x_term = x_term + (x_term >>> 3);
		end
		scaled_x = 24'(x_term >>> 13);
		scaled_y = 24'(y_term >>> 13);

		case (orientation)
			3'd0: begin
				selected_x = scaled_x;
				selected_y = scaled_y;
				output_x_negative = 1'b0;
				output_y_negative = 1'b1;
			end
			3'd1: begin
				selected_x = scaled_y;
				selected_y = scaled_x;
				output_x_negative = 1'b0;
				output_y_negative = 1'b0;
			end
			3'd2: begin
				selected_x = scaled_x;
				selected_y = scaled_y;
				output_x_negative = 1'b1;
				output_y_negative = 1'b0;
			end
			3'd3: begin
				selected_x = scaled_y;
				selected_y = scaled_x;
				output_x_negative = 1'b1;
				output_y_negative = 1'b1;
			end
			3'd4: begin
				selected_x = scaled_x;
				selected_y = scaled_y;
				output_x_negative = 1'b1;
				output_y_negative = 1'b1;
			end
			3'd5: begin
				selected_x = scaled_x;
				selected_y = scaled_y;
				output_x_negative = 1'b0;
				output_y_negative = 1'b0;
			end
			3'd6: begin
				selected_x = scaled_y;
				selected_y = scaled_x;
				output_x_negative = 1'b0;
				output_y_negative = 1'b1;
			end
			default: begin
				selected_x = scaled_y;
				selected_y = scaled_x;
				output_x_negative = 1'b1;
				output_y_negative = 1'b0;
			end
		endcase

		oriented_x = output_x_negative ? -selected_x : selected_x;
		presented_y = mode_240p ? (selected_y >>> 1) : selected_y;
		oriented_y = output_y_negative ? -presented_y : presented_y;

		raster_x = $signed({12'd0, center_x}) -
		           (output_x_negative ? 24'sd1 : 24'sd0) + oriented_x;
		raster_y = $signed({12'd0, center_y}) -
		           (output_y_negative ? 24'sd1 : 24'sd0) + oriented_y;

		beam_in_bounds = (raster_x >= 24'sd0) &&
		                 (raster_x < $signed({12'd0, render_width})) &&
		                 (raster_y >= 24'sd0) &&
		                 (raster_y < $signed({12'd0, render_height}));
	end

endmodule
`default_nettype wire

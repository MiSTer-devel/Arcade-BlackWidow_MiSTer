//============================================================================
//  Generic pause handling for MiSTer cores.
//
//  https://github.com/JimmyStones/Pause_MiSTer
//
//  Copyright (c) 2021 Jim Gregory
//  Videodr0me added automatic resume after video changes and a pause
//  delay for EAROM writes in 2026.
//  SPDX-License-Identifier: GPL-3.0-or-later
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 3 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//============================================================================
// The pause button, an external request or the OSD can pause the game.
// With dimming enabled, dim_video asserts after 60 seconds of continuous pause.
`default_nettype none

module pause #(
	parameter RW     =          8, // Width of red channel
	parameter GW     =          8, // Width of green channel
	parameter BW     =          8, // Width of blue channel
	parameter CLK_HZ = 12_096_000  // Main clock in Hz
)
(
	input wire            clk_sys,       // Clock matching CLK_HZ
	input wire            reset,         // CPU reset signal (active-high)
	input wire            user_button,   // User pause button signal (active-high)
	input wire            pause_request, // Pause requested by other code (active-high)
	input wire            video_resized,
	input wire            framing_changed,
	input wire            machine_running,
	input wire            save_busy,
	input wire [1:0]      options,       // Pause options from OSD
	                                     //   [0] = pause in OSD (active-high)
	                                     //   [1] = dim video (active-high)
	input wire            OSD_STATUS,    // OSD is open (active-high)
	input wire [(RW-1):0] r,             // Red channel
	input wire [(GW-1):0] g,             // Green channel
	input wire [(BW-1):0] b,             // Blue channel

	output wire                  pause_cpu,        // Pause signal to CPU (active-high)
	output reg                   dim_video = 1'b0, // Source-clock dim request
	output wire [(RW+GW+BW-1):0] rgb_out           // RGB output after optional dimming
);

// Option constants
localparam pause_in_osd    = 1'b0;
localparam dim_video_timer = 1'b1;

reg               pause_toggle     =  1'b0; // User paused (active-high)
reg [31:0]        pause_timer      = 32'd0;
localparam [31:0] save_timeout     = CLK_HZ * 32'd6;
localparam [31:0] dim_timeout      = CLK_HZ * 32'd60;
reg               user_button_last =  1'b0;

// A resize or framing change needs fresh vectors. Resume play and
// skip automatic pause until the menu closes.
wire resume_for_video = video_resized || framing_changed;
reg  skip_osd_pause = 1'b0;
wire osd_pause = OSD_STATUS && options[pause_in_osd] && !skip_osd_pause;

// The 6502 finishes pending writes before it stops. If the last write starts
// an EAROM update, save_busy rises while the machine is still running.
reg  pause_held   = 1'b0;
wire pause_wanted = (pause_request || pause_toggle || osd_pause) && !reset;
wire waiting      = pause_wanted && !pause_held && machine_running;
wire wait_expired = pause_timer >= save_timeout - 32'd1;
assign pause_cpu = pause_wanted && (pause_held || !save_busy);

always @(posedge clk_sys) begin
	user_button_last <= user_button;
	if (reset || !OSD_STATUS) skip_osd_pause <= 1'b0;
	else if (resume_for_video) skip_osd_pause <= 1'b1;

	if (reset || resume_for_video) pause_toggle <= 1'b0;
	else if (!user_button_last && user_button) pause_toggle <= ~pause_toggle;

	// Scores and bookkeeping take up to about five seconds. Bound the wait
	// from the first request, then reuse the counter for 60 seconds of dim delay.
	pause_held <= pause_wanted && (!waiting || wait_expired);
	if (waiting) begin
		pause_timer <= wait_expired ? 32'd0 : pause_timer + 1'b1;
		dim_video   <= 1'b0;
	end else if (pause_cpu && options[dim_video_timer]) begin
		dim_video <= pause_held && pause_timer >= dim_timeout - 32'd1;
		if (!pause_held) pause_timer <= 32'd1;
		else if (pause_timer < dim_timeout) pause_timer <= pause_timer + 1'b1;
	end else begin
		pause_timer <= 32'd0;
		dim_video   <=  1'b0;
	end
end

assign rgb_out = dim_video ? {r >> 1, g >> 1, b >> 1} : {r, g, b};

endmodule
`default_nettype wire

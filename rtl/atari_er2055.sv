// ============================================================================
// GI ER2055, 64 x 8 electrically alterable ROM with Atari's control latch.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module atari_er2055 (
	input  wire       clk,
	input  wire       reset,
	input  wire [5:0] addr,
	input  wire [7:0] din,
	input  wire       data_wr,
	input  wire       ctrl_wr,
	output logic [7:0] dout = 8'hff,

	input  wire [5:0] host_addr,
	input  wire [7:0] host_din,
	input  wire       host_wr,
	output wire [7:0] host_dout,
	output wire       modified
);
	(* ramstyle = "logic" *) logic [7:0] cells [0:63];
	logic [5:0] address = 6'd0;
	logic [3:0] control = 4'd0;

	initial begin
		for (integer i = 0; i < 64; i = i + 1) cells[i] = 8'hff;
	end

	// K2 drives CS1, inverted C1, C2 and CK from D3..D0. A falling CK
	// latches read data. Erase sets all bits. Programming clears each bit
	// whose corresponding data input is low.
	wire falling = control[0] && !din[0];
	wire select_chip = ctrl_wr && din[3];
	assign modified = !reset && select_chip && din[2] &&
	                  (din[3:1] != control[3:1] || falling);

	// The core resets the ER2055 interface and retains the 64 memory cells.
	always_ff @(posedge clk) begin
		if (reset) begin
			address <= 6'd0;
			control <= 4'd0;
			dout    <= 8'hff;
		end else begin
			if (data_wr) begin
				address <= addr;
				dout    <= din;
			end
			if (ctrl_wr) control <= din[3:0];
			if (select_chip && !din[2] && falling) dout <= cells[address];
		end
	end

	assign host_dout = cells[host_addr];
	always @(posedge clk) begin
		if (host_wr) cells[host_addr] <= host_din;
		else if (modified) cells[address] <= din[1] ? 8'hff : cells[address] & dout;
	end
endmodule

`default_nettype wire

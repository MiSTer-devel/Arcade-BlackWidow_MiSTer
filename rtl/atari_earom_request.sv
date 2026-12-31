// ============================================================================
// Atari 6502 EAROM requests and native record layout.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module atari_earom_request #(
	parameter bit TEMPEST = 0
) (
	input  wire        clk,
	input  wire        reset,
	input  wire        rom_write,
	input  wire [15:0] rom_addr,
	input  wire  [7:0] rom_data,
	input  wire        page_write,
	input  wire  [7:0] page_addr,
	input  wire        write_zero,
	input  wire [15:0] cpu_pc,
	input  wire  [4:0] cpu_acc,
	input  wire        ram_swap,

	output wire        start,
	input  wire  [5:0] offset,
	output wire [10:0] ram_addr,
	output wire        selected,
	output logic       checksum
);
	// CRC-32 of the assembled program ROM. Vortex Sets 1 and 2 have
	// identical request addresses but only Set 2 programs the ER2055.
	function automatic [31:0] crc_byte(input [31:0] crc, input [7:0] data);
		logic [31:0] value;
		value = crc ^ {24'd0, data};
		for (integer i = 0; i < 8; i = i + 1)
			value = (value >> 1) ^ (value[0] ? 32'hedb88320 : 32'd0);
		return value;
	endfunction

	typedef enum logic [2:0] {NATIVE, STANDARD, CAX, VORTEX, WIDOW, GRAVITAR, LUNAR} layout_t;
	layout_t layout_id = NATIVE;
	logic [31:0] crc = '1;
	logic [15:0] flag_pc = 0;
	wire [31:0] next_crc = crc_byte(rom_addr == 0 ? 32'hffffffff : crc, rom_data);
	wire [31:0] program_crc = ~next_crc;
	always_ff @(posedge clk) begin
		if (rom_write) begin
			crc <= next_crc;
			if (rom_addr == 0) layout_id <= NATIVE;
			if (TEMPEST && rom_addr == 16'h4fff) begin
				if (program_crc == 32'hbaed624b || program_crc == 32'h382fc021 || // Rev 1, revised
				    program_crc == 32'hfe3de914 || program_crc == 32'h7cff4b7e || // Rev 2, Rev 3
				    program_crc == 32'hfabbbfab) // Tubes
					{layout_id, flag_pc} <= {STANDARD, 16'hde02};
				else if (program_crc == 32'hb7baa36c) // 2K
					{layout_id, flag_pc} <= {STANDARD, 16'hdd81};
				else if (program_crc == 32'ha408f876)
					{layout_id, flag_pc} <= {CAX, 16'hde02};
				else if (program_crc == 32'h5d7a3cbb)
					{layout_id, flag_pc} <= {VORTEX, 16'hde11};
				else layout_id <= NATIVE;
			end
			if (!TEMPEST && rom_addr == 16'h5fff) begin
				if (program_crc == 32'hd2c42f76)
					{layout_id, flag_pc} <= {WIDOW, 16'hd69a};
				else if (program_crc == 32'h5924b20c) // Ver 1
					{layout_id, flag_pc} <= {GRAVITAR, 16'he4da};
				else if (program_crc == 32'h09a58146) // Ver 2
					{layout_id, flag_pc} <= {GRAVITAR, 16'he4df};
				else if (program_crc == 32'h6dfea97f) // Ver 3
					{layout_id, flag_pc} <= {GRAVITAR, 16'he4ed};
				else if (program_crc == 32'h64981e63)
					{layout_id, flag_pc} <= {LUNAR, 16'he521};
				else layout_id <= NATIVE;
			end
		end
	end

	// STY EAZFLG with Y=0 selects a normal write. A still holds this
	// call's mask before the ROM combines it with outstanding requests.
	// T65 exposes the following instruction's PC on each store cycle.
	wire [7:0] request = TEMPEST ? 8'hc7 : layout_id == WIDOW ? 8'h2b :
	                     layout_id == LUNAR ? 8'hac : 8'h71;
	logic [4:0] mask = 0, groups = 0;
	logic swap = 0;
	assign start = !reset && page_write && mask != 0 &&
	               cpu_pc == flag_pc + 16'd14 && page_addr == request + 8'd1;
	always_ff @(posedge clk) begin
		if (reset || start) mask <= 0;
		else if (page_write && layout_id != NATIVE &&
		         cpu_pc == flag_pc && page_addr == request - 8'd1)
			mask <= write_zero ? cpu_acc : 5'd0;

		// Commit on STA EARWRQ even if a second player's request sets
		// the same bits. Keep the physical RAM bank through a reset.
		if (start) begin
			groups <= mask;
			swap   <= ram_swap;
		end
	end

	// Each group stores its RAM bytes followed by their 8-bit sum.
	// The base below is the RAM address corresponding to file offset 0.
	logic [10:0] base;
	logic  [4:0] group_bit;
	always_comb begin
		base      = 0;
		group_bit = 0;
		checksum  = 0;
		if (TEMPEST) begin
			if (offset <= 9) begin
				group_bit = 1; base = 11'h615; checksum = offset == 9;
			end else if (offset <= (layout_id == VORTEX ? 19 : 21)) begin
				group_bit = 2; base = 11'h715 - 11'd10;
				checksum = offset == (layout_id == VORTEX ? 19 : 21);
			end else if (offset <= (layout_id == VORTEX ? 32 : 34)) begin
				group_bit = 4; base = 11'h406 - (layout_id == VORTEX ? 11'd20 : 11'd22);
				checksum = offset == (layout_id == VORTEX ? 32 : 34);
			end else if (layout_id == CAX && offset <= 38) begin
				group_bit = 8; base = 11'h721 - 11'd35; checksum = offset == 38;
			end else if (layout_id == CAX && offset <= 42) begin
				group_bit = 16; base = 11'h73d - 11'd39; checksum = offset == 42;
			end
		end else if (layout_id == WIDOW) begin
			if (offset <= 2) begin
				group_bit = 1; base = 11'h07a; checksum = offset == 2;
			end else if (offset <= 24) begin
				group_bit = 2; base = 11'h310 - 11'd3; checksum = offset == 24;
			end else if (offset <= 28) begin
				group_bit = 4; base = 11'h076 - 11'd25; checksum = offset == 28;
			end else if (offset <= 32) begin
				group_bit = 8; base = 11'h07c - 11'd29; checksum = offset == 32;
			end
		end else begin
			// Gravitar's accounting block includes six bytes shared with
			// score staging. Lunar Battle moves all three sources by 13.
			if (offset <= 9) begin
				group_bit = 1; base = 11'h463; checksum = offset == 9;
			end else if (offset <= 19) begin
				group_bit = 2; base = 11'h45a - 11'd10; checksum = offset == 19;
			end else if (offset <= 36) begin
				group_bit = 4; base = 11'h450 - 11'd20; checksum = offset == 36;
			end
			if (layout_id == LUNAR) base = base + 11'd13;
		end
	end
	wire [10:0] source = base + {5'd0, offset};
	assign ram_addr = {source[10] ^ swap, source[9:0]};
	assign selected = |(groups & group_bit);
endmodule

`default_nettype wire

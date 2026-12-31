// ============================================================================
// Accept complete settings writes from MiSTer Main and advertise pending replies.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module atari_status_guard (
	input  wire           clk_sys,
	inout  wire  [35:0]   ext_bus,
	input  wire  [127:0]  incoming,
	input  wire           reply_pending, reply_zero,
	output logic [127:0]  stored = '0,
	output wire           commit, echo, clear_settings, capture,
	output wire           settings_valid
);
	localparam logic [15:0] UIO_GET_STATUS  = 16'h0029;
	localparam logic [15:0] UIO_SET_STATUS2 = 16'h001e;
	localparam logic [3:0]  STATUS_WORDS    =     4'd8;
	localparam logic [3:0]  REPLY_TAG       =     4'ha;

	typedef enum logic [1:0] {IDLE, OTHER, WRITE_CFG, READ_REPLY} command_t;
	command_t    command = IDLE;
	logic [3:0]  words = 0, reply_number = 0;
	logic        nonzero = 0, await_echo = 0, header = 0, offered = 0, offered_zero = 0;
	// Keep settings_valid as a real power-up-low register under ALLOW_POWER_UP_DONT_CARE.
	(* preserve, altera_attribute = "-name POWER_UP_LEVEL LOW" *)
	logic        settings_valid_q = 1'b0;
	assign settings_valid = settings_valid_q;
	wire         select_io = ext_bus[34], strobe = ext_bus[33];
	wire  [15:0] data_in    = ext_bus[31:16];
	wire         get_header = select_io && strobe && command == IDLE && data_in == UIO_GET_STATUS;

	assign commit = !select_io && command == WRITE_CFG && words == STATUS_WORDS;
	// Main reads all eight status words and writes them back to acknowledge a local edit.
	// Recognize the echo so an older value cannot overwrite a newer edit in the meantime.
	// An all-zero write resets settings unless it acknowledges an all-zero reply.
	assign echo           = commit && await_echo && (nonzero || offered_zero);
	assign clear_settings = commit && !nonzero && !echo;

	// The guard drives the UIO_GET_STATUS header on EXT_BUS. Bits 7:4 carry
	// the fixed tag. Bits 3:0 advance only when Main requests a pending reply,
	// so unpolled edits cannot wrap the count. A game reset preserves this state.
	assign capture       = get_header && settings_valid_q && reply_pending;
	assign ext_bus[32]   = select_io && header;
	assign ext_bus[15:0] = offered ? {8'd0, REPLY_TAG, reply_number} : 16'd0;

	always_ff @(posedge clk_sys) begin
		if (!select_io) begin
			if (commit) begin
				stored           <= incoming;
				settings_valid_q <= 1'b1;
				await_echo       <=    0;
			end
			if (command == READ_REPLY) await_echo <= words == STATUS_WORDS;
			command <= IDLE;
			header  <= 0;
		end else if (strobe) begin
			header <= get_header;
			if (command == IDLE) begin
				command <= OTHER;
				words   <= 0;
				nonzero <= 0;
				offered <= capture;
				if (data_in == UIO_SET_STATUS2) command <= WRITE_CFG;
				if (capture) begin
					command      <= READ_REPLY;
					offered_zero <= reply_zero;
					reply_number <= reply_number + 1'b1;
				end
			end else if ((command == WRITE_CFG || command == READ_REPLY) &&
			             words < STATUS_WORDS) begin
				words   <= words + 1'b1;
				nonzero <= nonzero || (|data_in);
			end
		end
	end
endmodule

`default_nettype wire

// ============================================================================
// Atomic 64-byte ER2055 snapshots and MiSTer transfers.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module atari_earom_save #(
	parameter bit TEMPEST = 0
) (
	input  wire        clk,
	input  wire        earom_reset,
	input  wire        control_write,
	input  wire        chip_select,
	input  wire        modified,
	output wire  [5:0] cell_addr,
	output wire  [7:0] cell_din,
	output wire        cell_write,
	input  wire  [7:0] cell_dout,

	input  wire        page_write,
	input  wire  [7:0] page_addr,
	input  wire        write_zero,
	input  wire [15:0] cpu_pc,
	input  wire  [4:0] cpu_acc,
	input  wire        ram_swap,
	output wire [10:0] ram_addr,
	input  wire  [7:0] ram_data,

	input  wire        save_request,
	input  wire        autosave,
	input  wire        clear_request,
	output wire        save_busy,
	input  wire        ioctl_download,
	input  wire        ioctl_upload,
	input  wire [15:0] ioctl_index,
	input  wire [26:0] ioctl_addr,
	input  wire        ioctl_wr,
	input  wire        ioctl_rd,
	input  wire  [7:0] ioctl_dout,
	output wire  [7:0] ioctl_din,
	output wire        ioctl_upload_req,
	output wire        ioctl_wait,
	output wire        loading
);
	wire selected    = ioctl_index == 16'd4;
	wire downloading = ioctl_download && selected;
	wire uploading   = ioctl_upload && selected;
	wire fetch       = uploading && ioctl_rd;
	logic download_q = 0, upload_q = 0;
	wire load_blocked;
	wire idle = !ioctl_download && !ioctl_upload && !download_q && !upload_q;

	// hps_io writes 0..63 on load. A save starts with a prefetch at 0
	// and requests 64 as it transmits byte 63.
	logic [6:0] count = 0;
	logic failed = 0;
	wire first = (downloading && !download_q) || (uploading && !upload_q);
	wire [6:0] expected = first ? 7'd0 : count;
	wire in_order = ioctl_addr == {20'd0, expected} && expected <= (uploading ? 7'd64 : 7'd63);
	wire accept_load = download_q && !ioctl_download && !failed && count == 64;
	wire saved       = upload_q && !ioctl_upload && !failed && count == 65;

	always_ff @(posedge clk) begin
		download_q <= downloading;
		upload_q   <= uploading;
		if (first) begin
			count  <= 0;
			failed <= 0;
		end
		if ((downloading && ioctl_wr) || fetch) begin
			if (in_order && !(downloading && load_blocked)) count <= expected + 1'd1;
			else failed <= 1;
		end
	end

	typedef enum logic [2:0] {IDLE, SNAPSHOT, COMPARE, RESTORE, ERASE} state_t;
	state_t state = IDLE;
	logic [5:0] offset = 0;
	wire start, replace_byte, checksum;
	atari_earom_request #(.TEMPEST(TEMPEST)) request (
		.clk(clk), .reset(earom_reset || loading),
		.rom_write(ioctl_download && ioctl_index == 0 && ioctl_wr),
		.rom_addr(ioctl_addr[15:0]), .rom_data(ioctl_dout),
		.page_write(page_write), .page_addr(page_addr), .write_zero(write_zero),
		.cpu_pc(cpu_pc), .cpu_acc(cpu_acc), .ram_swap(ram_swap),
		.start(start), .offset(offset), .ram_addr(ram_addr),
		.selected(replace_byte), .checksum(checksum)
	);

	// EAUPD deselects the chip on entry. Two consecutive deselects
	// after programming mark completion, including any queued groups.
	logic pending = 0, deselected = 0, predicted = 0;
	wire settled = pending && control_write && !chip_select && deselected && !earom_reset;
	always_ff @(posedge clk) begin
		if (earom_reset || loading) begin
			pending    <= 0;
			predicted  <= 0;
			deselected <= 0;
		end else begin
			if (control_write) deselected <= !chip_select;
			if (modified)      pending    <= 1;
			if (settled) begin
				pending   <= 0;
				predicted <= 0;
			end
			if (start) begin
				predicted  <= 1;
				deselected <= 0;
			end
		end
	end
	// Only the native fallback needs game clocks before a save can proceed.
	assign save_busy = (pending || modified) && !predicted && !start;

	// Align the record selector with the synchronous second RAM port.
	// The final STA is followed by RTS. At eight board clocks per CPU
	// cycle all 64 reads finish before the caller can store another byte.
	// The second port keeps running while the machine is paused.
	logic [5:0] offset_q;
	logic valid_q = 0, replace_q, checksum_q;
	logic [7:0] sum = 0;
	wire snapshot = state == SNAPSHOT;
	wire capture = snapshot && valid_q;
	always_ff @(posedge clk) begin
		valid_q    <= snapshot;
		offset_q   <= offset;
		replace_q  <= replace_byte;
		checksum_q <= checksum;
		if (start || (capture && checksum_q)) sum <= 0;
		else if (capture) sum <= sum + ram_data;
	end

	// Main may still be reading a previous file when a second player
	// confirms initials. Keep the upload, published image and candidate
	// separate. A bank changes ownership only after all 64 bytes arrive.
	(* ramstyle = "MLAB, no_rw_check" *) logic [7:0] image [0:191];
	initial begin
		for (integer i = 0; i < 192; i = i + 1) image[i] = 8'hff;
	end
	logic [1:0] bank = 0, target = 1, pinned_bank = 0;
	logic pinned = 0;
	wire [1:0] free_bank = bank != 0 && pinned_bank != 0 ? 2'd0 :
	                       bank != 1 && pinned_bank != 1 ? 2'd1 : 2'd2;
	wire [1:0] load_bank = bank == 0 ? 2'd1 : 2'd0;
	wire [5:0] index = snapshot ? offset_q : offset;
	wire [7:0] previous = image[{bank, index}];
	wire [7:0] candidate = state == ERASE ? 8'hff : state == COMPARE ? cell_dout :
	                       !replace_q ? previous : checksum_q ? sum : ram_data;
	wire compare = state == COMPARE && !modified && !start;
	wire scan = capture || compare;
	logic changed = 0;
	wire complete = scan && index == 63;
	wire publish = complete && (changed || candidate != previous);
	wire clear = clear_request && idle && !loading;

	always @(posedge clk) begin
		if (scan || state == ERASE) image[{target, index}] <= candidate;
		else if (downloading && ioctl_wr) image[{load_bank, ioctl_addr[5:0]}] <= ioctl_dout;
	end

	// A reset may precede the very first erase. Finish an accepted
	// snapshot, then refill the live chip before releasing the CPU.
	logic recover = 0;
	wire interrupted = (earom_reset || downloading) && (predicted || pending || modified) &&
	                   !cell_write && !recover;
	assign cell_addr  = offset;
	assign cell_din   = state == ERASE ? 8'hff : previous;
	assign cell_write = state == RESTORE || state == ERASE;
	assign loading    = downloading || download_q || cell_write || recover;
	always_ff @(posedge clk) begin
		if (clear || accept_load) begin
			state   <= clear ? ERASE : RESTORE;
			offset  <= 0;
			recover <= 0;
			target  <= free_bank;
			if (accept_load) bank <= load_bank;
		end else if (start || (settled && !snapshot)) begin
			state   <= start ? SNAPSHOT : COMPARE;
			target  <= free_bank;
			offset  <= 0;
			changed <= 0;
		end else if (interrupted && !snapshot) begin
			state  <= RESTORE;
			offset <= 0;
		end else if (state == COMPARE && modified) begin
			state <= IDLE;
		end else if (snapshot || compare || cell_write) begin
			offset <= offset + 1'd1;
			if (scan && candidate != previous) changed <= 1;
			if (interrupted) recover <= 1;
			if (complete || (cell_write && offset == 63)) begin
				state   <= recover || interrupted ? RESTORE : IDLE;
				offset  <= 0;
				recover <= 0;
				if (publish || state == ERASE) bank <= target;
			end
		end
	end

	// A previous request may already be latched in hps_io. Delay only
	// the first prefetch until the new image is ready, then pin its bank.
	logic deferred = 0, erase_pending = 0;
	logic [7:0] host_data;
	wire guard = !pinned && (start || snapshot || state == COMPARE || state == ERASE);
	wire read_host = uploading && (fetch || deferred) && !guard;
	wire [1:0] host_bank = pinned ? pinned_bank : bank;
	always_ff @(posedge clk) begin
		if (!uploading) begin
			pinned   <= 0;
			deferred <= 0;
		end else if (read_host) begin
			host_data   <= erase_pending ? 8'hff : image[{host_bank, ioctl_addr[5:0]}];
			pinned_bank <= host_bank;
			pinned      <= 1;
			deferred    <= 0;
		end else if (fetch) deferred <= 1;
	end
	// A replacement download can end early. Finish the current bank
	// and restore interrupted programming before reusing its storage.
	assign load_blocked = snapshot || state == COMPARE || cell_write;
	assign ioctl_wait   = cell_write || (downloading && load_blocked) ||
	                      (uploading && (guard || deferred));
	assign ioctl_din  = selected ? host_data : 8'h00;

	// The ROM can pick up later initials or updated accounting counters.
	// Repost only a changed image. An older upload cannot acknowledge it.
	logic dirty = 0, manual_pending = 0, superseded = 0;
	wire updating = save_busy || state == COMPARE;
	always_ff @(posedge clk) begin
		if (accept_load || clear) begin
			dirty          <= 0;
			manual_pending <= 0;
			erase_pending  <= clear;
			superseded     <= 0;
		end else begin
			if (!uploading) superseded <= 0;
			if (saved) begin
				erase_pending <= 0;
				if (!superseded && !erase_pending) dirty <= 0;
				// The forced blank file acknowledges Clear only. A newer
				// Save Now still needs its own transfer with Autosave off.
				if (!superseded && !updating && !snapshot && !start && !(erase_pending && dirty))
					manual_pending <= 0;
			end
			if (publish) begin
				dirty <= 1;
				if (uploading && (pinned || read_host)) superseded <= 1;
			end
			if (save_request) manual_pending <= 1;
		end
	end
	wire auto_pending = autosave && dirty;
	assign ioctl_upload_req = idle && !loading &&
	                          (erase_pending || (!updating && (manual_pending || auto_pending)));
endmodule

`default_nettype wire

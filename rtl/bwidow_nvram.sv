// ============================================================================
// Black Widow, Gravitar and Lunar Battle EAROM and MiSTer save interface.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module bwidow_nvram (
	input  wire        clk,
	input  wire        earom_reset,
	input  wire        ram_swap,
	input  wire        page_write,
	input  wire  [7:0] page_addr,
	input  wire        write_zero,
	input  wire [15:0] cpu_pc,
	input  wire  [4:0] cpu_acc,
	output wire [10:0] ram_addr,
	input  wire  [7:0] ram_data,
	input  wire  [5:0] earom_addr,
	input  wire  [7:0] earom_din,
	input  wire        earom_wr,
	input  wire        earom_ctrl_wr,
	output wire  [7:0] earom_dout,
	output wire        save_busy,

	input  wire        autosave,
	input  wire        save_request,
	input  wire        clear_request,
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
	wire [5:0] cell_addr;
	wire [7:0] cell_din, cell_dout;
	wire cell_write, modified;

	atari_er2055 m2 (
		.clk(clk), .reset(earom_reset),
		.addr(earom_addr), .din(earom_din), .dout(earom_dout),
		.data_wr(earom_wr), .ctrl_wr(earom_ctrl_wr),
		.host_addr(cell_addr), .host_din(cell_din), .host_wr(cell_write),
		.host_dout(cell_dout), .modified(modified)
	);

	atari_earom_save #(.TEMPEST(1'b0)) store (
		.clk(clk), .earom_reset(earom_reset),
		.control_write(earom_ctrl_wr), .chip_select(earom_din[3]), .modified(modified),
		.cell_addr(cell_addr), .cell_din(cell_din), .cell_write(cell_write), .cell_dout(cell_dout),
		.page_write(page_write), .page_addr(page_addr), .write_zero(write_zero),
		.cpu_pc(cpu_pc), .cpu_acc(cpu_acc), .ram_swap(ram_swap),
		.ram_addr(ram_addr), .ram_data(ram_data),
		.save_request(save_request), .autosave(autosave),
		.clear_request(clear_request), .save_busy(save_busy),
		.ioctl_download(ioctl_download), .ioctl_upload(ioctl_upload), .ioctl_index(ioctl_index),
		.ioctl_addr(ioctl_addr), .ioctl_wr(ioctl_wr), .ioctl_rd(ioctl_rd),
		.ioctl_dout(ioctl_dout), .ioctl_din(ioctl_din),
		.ioctl_upload_req(ioctl_upload_req), .ioctl_wait(ioctl_wait), .loading(loading)
	);
endmodule

`default_nettype wire

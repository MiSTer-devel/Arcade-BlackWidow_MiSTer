//============================================================================
//  Black Widow, Gravitar and Lunar Battle for MiSTer
//
//  Major rewrite by Videodr0me, 2026.
//  Based on Jeroen Domburg's original Black Widow FPGA implementation
//  and Alan Steremberg's 2020 MiSTer port.
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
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

module emu
(
	`include "sys/emu_ports.vh"
);

wire clk_12, clk_50, clk_125;
wire pll_locked;

wire [127:0] status;

wire  [1:0] buttons;
wire        direct_video;
wire        forced_scandoubler;
wire [21:0] gamma_bus;

wire        ioctl_download;
wire        ioctl_upload;
wire        ioctl_upload_req;
wire        ioctl_wr;
wire        ioctl_rd;
wire [26:0] ioctl_addr;
wire  [7:0] ioctl_dout;
wire  [7:0] ioctl_din;
wire [15:0] ioctl_index;
wire        ioctl_wait;

wire [15:0] joy_0, joy_1;
wire [15:0] joy = joy_0 | joy_1;
wire        rom_download = ioctl_download && !ioctl_index;
wire [15:0] dl_addr = ioctl_addr[15:0];
wire reset_request = status[atari_config_pkg::ST_MAIN_RESET] ||
                     status[atari_config_pkg::ST_GAME_RESET] || buttons[1] || rom_download;
wire reset = RESET || reset_request;

wire [5:0] earom_addr;
wire [7:0] earom_din, earom_dout;
wire       earom_wr, earom_ctrl_wr, earom_reset;
wire       nvram_loading;
wire        save_page_write, save_write_zero;
wire  [7:0] save_page_addr, save_ram_data;
wire [15:0] save_cpu_pc;
wire  [4:0] save_cpu_acc;
wire [10:0] save_ram_addr;
wire        save_ram_swap;

reg mod_bwidow   = 0;
reg mod_gravitar = 0;
reg mod_lunarbat = 0;
reg [7:0] mod    = 0;

assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;

wire [15:0] sdram_data_out;
wire        sdram_data_oe;
wire  [1:0] sdram_dqm;

assign SDRAM_DQ   = sdram_data_oe ? sdram_data_out : 16'hzzzz;
assign SDRAM_DQML = sdram_dqm[0];
assign SDRAM_DQMH = sdram_dqm[1];

assign VGA_SCALER= 0;
assign VGA_DISABLE = 0;
assign VGA_SL = 0;
assign USER_OUT  = '1;
wire fifo_full;
assign LED_USER  = fifo_full | ioctl_download;
assign LED_DISK  = 0;
assign LED_POWER = 0;
assign BUTTONS   = 0;
assign AUDIO_MIX = 0;
assign CLK_VIDEO = clk_125;
	wire [7:0] raw_video_r, raw_video_g, raw_video_b;
	wire [23:0] paused_rgb;
	logic video_field, video_freeze;
	assign VGA_R = paused_rgb[23:16];
	assign VGA_G = paused_rgb[15:8];
	assign VGA_B = paused_rgb[7:0];
	assign VGA_F1 = video_field;
	assign HDMI_FREEZE = video_freeze;
	assign HDMI_BLACKOUT = 1'b0;
	assign HDMI_BOB_DEINT = 1'b0;

	`include "build_id.v"
	import vfb_control_pkg::*;
	import atari_config_pkg::*;

	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0] platform_reset_pipe = 2'b11, pll_ready_pipe = 2'b00;
	always_ff @(posedge clk_12 or posedge RESET) begin
		if (RESET) platform_reset_pipe <= 2'b11;
		else       platform_reset_pipe <= {platform_reset_pipe[0], 1'b0};
	end
	always_ff @(posedge clk_12 or negedge pll_locked) begin
		if (!pll_locked) pll_ready_pipe <= 2'b00;
		else             pll_ready_pipe <= {pll_ready_pipe[0], 1'b1};
	end
	wire platform_reset_src = platform_reset_pipe[1];
	wire pll_ready_src      = pll_ready_pipe[1];

	wire  [127:0]          main_status, stored_status;
	tri   [35:0]           extension_bus;
	wire                   settings_commit, settings_echo, settings_clear,
	                       capture_reply, settings_valid;
	wire                   reply_pending, profile_info_req;
	wire  [7:0]            profile_info;
	wire  [10:0]           ps2_key;
	wire  [15:0]           menu_mask;
	wire  [1:0]            profile_resolution, auto_resolution;
	wire                   auto_height_valid;
	wire                   display_timeout, display_retry_toggle;
	wire                   video_resized;
	wire  [2:0]            video_override;
	wire                   applied_120hz;
	vfb_profile_settings_t resolved_settings;
	logic                  video_supports_120hz;
	logic                  video_mode_restart, video_mode_toggle;
	logic [15:0]           osd_menu_mask;
	logic                  clear_armed = 1'b0;
	always_comb begin
		osd_menu_mask                     = menu_mask;
		osd_menu_mask[MASK_GAME]          = mod_bwidow;
		osd_menu_mask[MASK_CONFIRM_CLEAR] = clear_armed;
		osd_menu_mask[MASK_LUNAR_BATTLE]  = mod_lunarbat;
	end
	atari_status_guard status_guard (
		.clk_sys       (clk_12),
		.ext_bus       (extension_bus),
		.incoming      (main_status),
		.reply_pending (reply_pending),
		.reply_zero    (status == 128'd0),
		.stored        (stored_status),
		.commit        (settings_commit),
		.echo          (settings_echo),
		.clear_settings(settings_clear),
		.capture       (capture_reply),
		.settings_valid(settings_valid)
	);

	// Register the menu feedback before the profile controller samples it.
	logic [1:0] menu_resolution_q      = RES_480P;
	logic [1:0] menu_auto_resolution_q = RES_480P;
	logic       menu_auto_valid_q      = 1'b0;
	logic       menu_freeze_q          = 1'b1,
	            menu_120hz_q           = 1'b0;

	always_ff @(posedge clk_125) begin
		menu_resolution_q      <= profile_resolution;
		menu_auto_resolution_q <= auto_resolution;
		menu_auto_valid_q      <= auto_height_valid;
		menu_freeze_q          <= video_freeze;
		menu_120hz_q           <= video_supports_120hz;
	end

	wire main_ready = settings_valid && !stored_status[ST_MAIN_RESET];

	// Save Now, erase confirmation and framing edits require a fresh menu
	// action. Ignore startup settings and status replies echoed by Main.
	wire nvram_menu = OSD_STATUS && main_ready && !reset && !nvram_loading;
	wire menu_write = nvram_menu && settings_commit && !settings_echo;
	wire save_nvram = menu_write && main_status[ST_SAVE] && !stored_status[ST_SAVE];
	wire clear_select = menu_write && main_status[ST_CLEAR_NVRAM] &&
	                    !stored_status[ST_CLEAR_NVRAM];
	wire clear_nvram = menu_write && clear_armed && main_status[ST_CONFIRM_CLEAR] &&
	                   !stored_status[ST_CONFIRM_CLEAR] && !main_status[ST_CLEAR_NVRAM];

	always_ff @(posedge clk_12) begin
		if (!nvram_menu || settings_clear || clear_nvram) clear_armed <= 1'b0;
		else if (clear_select) clear_armed <= !clear_armed;
	end

	// Coin and Fire Right (Fire in Gravitar and Lunar Battle) on one controller.
	wire rescue_480p_combo = (joy_0[10] && joy_0[4]) ||
	                         (joy_1[10] && joy_1[4]);

	atari_profile_control #(
		.DEBOUNCE_CYCLES(29'd9_072_581),
		.REVERT_CYCLES  (29'd120_967_740),
		.RESCUE_CYCLES  (28'd36_290_322)
	) profile_control (
		.clk_sys             (clk_12),
		.reset               (platform_reset_src || !pll_ready_src || rom_download),
		.commit              (settings_commit),
		.echo                (settings_echo),
		.clear_settings      (settings_clear),
		.stored              (stored_status),
		.incoming            (main_status),
		.main_ready          (main_ready),
		.settings_ready      (settings_valid && !rom_download),
		.video_resolution    (menu_resolution_q),
		.auto_resolution     (menu_auto_resolution_q),
		.auto_height_valid   (menu_auto_valid_q),
		.video_freeze        (menu_freeze_q),
		.video_supports_120hz(menu_120hz_q),
		.osd_open            (OSD_STATUS),
		.rescue_combo        (joy[10] && joy[5]),
		.rescue_480p_combo   (rescue_480p_combo),
		.ps2_key             (ps2_key),
		.custom_1_settings   (),
		.custom_2_settings   (),
		.resolved_settings   (resolved_settings),
		.profile             (),
		.video_override      (video_override),
		.applied_120hz       (applied_120hz),
		.display_timeout     (display_timeout),
		.display_retry_toggle(display_retry_toggle),
		.video_resized       (video_resized),
		.status              (status),
		.reply_pending       (reply_pending),
		.custom_editable     (),
		.menu_mask           (menu_mask),
		.info_req            (profile_info_req),
		.info                (profile_info)
	);

localparam logic [7:0] OSD_VLINE = 8'h89;
localparam CONF_STR = {
	"Black Widow;;",
	"-;",
		"P1,Video Profiles & Effects;",
		"P1O[14:12],Profile,80s Cruise Control,80s Overdrive,Neon Fever Dream,Pinktoe Tarantula,Custom 1,Custom 2,A Touch of CRT;",

		"HBP1-;",
		"H9hAhBP1-;",

		"H9HAHBP1-,Step away from the modern..;",
		"H9HAHBP1-,The Amplifone Slot-Mask;",
		"H9HAHBP1-,adds faint vertical CRT;",
		"H9HAHBP1-,stripes + richer halos;",
		"H9HAHBP1-,and blooming.;",
		"H9HAHBP1-,A new color space setting;",
		"H9HAHBP1-,delivers authentic blues.;",
		"H9HAHBP1-;",
		"H9HAHBP1-,Warning: Overdrive is next;",

		"h9HAHBP1-,A remote arcade in the 80s:;",
		"h9HAHBP1-,CRTs overdriven and abused;",
		"h9HAHBP1-,pulsate with vector glow.;",
		"h9HAHBP1-;",
		"h9HAHBP1-,Phosphor decay simulation;",
		"h9HAHBP1-,depends highly on your;",
		"h9HAHBP1-,monitor's panel type and;",
		"h9HAHBP1-,settings;",

		"H9hAHBP1-,Drift into an 80s arcade;",
		"H9hAHBP1-,where neon flickers softly;",
		"H9hAHBP1-,and the colors bleed;",
		"H9hAHBP1-,into your dreams.;",

		"h9hAHBP1-,Meet Pinktoe Tarantula...;",
		"h9hAHBP1-,Black Widow's alter ego.;",
		"h9hAHBP1-,Red and Pink trade places;",
		"h9hAHBP1-,in this pulsating web;",
		"h9hAHBP1-,of neon light.;",

		"hAHBP1-;",
		"hAHBP1-,     Epilepsy warning:;",
		"hAHBP1-,    excessive flashing;",
		"hAHBP1-,       bright lights;",
		"hAHBP1-;",
		"hAHBP1-,   Use Custom Profiles 1/2;",
		"hAHBP1-, to create your own effects;",

		"H9hAhBP1-,This profile adds a subtle;",
		"H9hAhBP1-,CRT halo and bloom effect;",
		"H9hAhBP1-,to modern AA vector drawing;",
		"H9hAhBP1-;",
		"H9hAhBP1-,   Use Custom Profiles 1/2;",
		"H9hAhBP1-, to create your own effects;",

		"HAHBP1-;",
		"HAHBP1-,For advanced settings;",
		"HAHBP1-,select Custom Profiles 1/2;",

		"hCH9P1O[26:24],", OSD_VLINE, "Dot Scale,1x,1.5x,2x,2.5x,3x,4x,5x;",
		"hCH9P1O[17:16],", OSD_VLINE, "Tone Mapping,Linear 1,Linear 2,Bright,Off;",
		"hCH9D7P1O[33:31],", OSD_VLINE, "Bloom Width,Off,Thin,Tight,Soft,Normal,Broad,Wide-,Wide;",
		"hCH9H5D7P1O[36:34],", OSD_VLINE, "Bloom Curve,Minimal,Min+,Mild,Mild+,Moderate,Mod+,Strong-,Strong;",
		"hCH9D7P1O[39:37],", OSD_VLINE, "Halo,Off,0.25x,0.33x,0.5x,0.75x,1.0x,1.25x,1.5x;",
		"hCH9H6D7P1O[42:40],", OSD_VLINE, "Halo Curve,Minimal,Min+,Mild,Mild+,Moderate,Mod+,Strong-,Strong;",
		"hCH9H6D7P1O[44:43],", OSD_VLINE, "Halo Spread,Original,Wide 1,Wide 2,Wide 3;",
		"hCH9H6D7P1O[47:45],", OSD_VLINE, "Halo Compression,Off,2,4,6,8,16,24,32;",
		"hCH9H6D7P1O[48],", OSD_VLINE, "Halo Grid,16x16,8x8;",
		"hCH9P1O[30:29],", OSD_VLINE, "Inter-Frame Decay,Off,Short,Medium,Long;",
		"hCH9P1O[28:27],", OSD_VLINE, "Intra-Frame Decay,Off,LUT A,LUT B,LUT C;",
		"hCH9D7P1O[21],", OSD_VLINE, "Color Space,Off,Amp709;",
		"hCH9D7P1O[20:18],", OSD_VLINE, "Color Channels,RGB,RBG,GRB,GBR,BRG,BGR,B/W,Toe;",
		"hCH9D7P1O[23:22],", OSD_VLINE, "Slot Mask,Off,Mild,Medium,Max;",
		"hCh9P1O[90:88],", OSD_VLINE, "Dot Scale,1x,1.5x,2x,2.5x,3x,4x,5x;",
		"hCh9P1O[81:80],", OSD_VLINE, "Tone Mapping,Linear 1,Linear 2,Bright,Off;",
		"hCh9D7P1O[97:95],", OSD_VLINE, "Bloom Width,Off,Thin,Tight,Soft,Normal,Broad,Wide-,Wide;",
		"hCh9H5D7P1O[100:98],", OSD_VLINE, "Bloom Curve,Minimal,Min+,Mild,Mild+,Moderate,Mod+,Strong-,Strong;",
		"hCh9D7P1O[103:101],", OSD_VLINE, "Halo,Off,0.25x,0.33x,0.5x,0.75x,1.0x,1.25x,1.5x;",
		"hCh9H6D7P1O[106:104],", OSD_VLINE, "Halo Curve,Minimal,Min+,Mild,Mild+,Moderate,Mod+,Strong-,Strong;",
		"hCh9H6D7P1O[108:107],", OSD_VLINE, "Halo Spread,Original,Wide 1,Wide 2,Wide 3;",
		"hCh9H6D7P1O[111:109],", OSD_VLINE, "Halo Compression,Off,2,4,6,8,16,24,32;",
		"hCh9H6D7P1O[112],", OSD_VLINE, "Halo Grid,16x16,8x8;",
		"hCh9P1O[94:93],", OSD_VLINE, "Inter-Frame Decay,Off,Short,Medium,Long;",
		"hCh9P1O[92:91],", OSD_VLINE, "Intra-Frame Decay,Off,LUT A,LUT B,LUT C;",
		"hCh9D7P1O[85],", OSD_VLINE, "Color Space,Off,Amp709;",
		"hCh9D7P1O[84:82],", OSD_VLINE, "Color Channels,RGB,RBG,GRB,GBR,BRG,BGR,B/W,Toe;",
		"hCh9D7P1O[87:86],", OSD_VLINE, "Slot Mask,Off,Mild,Medium,Max;",
		"P2,Video Geometry;",
		"P2O[77:75],Orientation,Normal,Rotate 90 CW,Rotate 180,Rotate 90 CCW,Mirror H,Mirror V,Mirror H+90CW,Mirror H+90CCW;",
		"P2O[64:63],Zoom,Normal,Overscan,Wide;",
		"H2P2-;",
		"H2P2O[65],Geometry,Atari Calibration,Geometric;",
		"hDP2-;",
		"h3P2O[59:57],CRT V-Offset,0,+4,+8,+12,-4,-8,-10;",
		"h4P2O[59:57],CRT V-Offset,0,+2,+4,+6,-2,-4,-6;",
		"hDP2O[62:60],CRT H-Offset,0,+1,+2,+3,-1,-2,-3;",
		"-;",
		"P3,System;",
		"P3O[10],PCB Audio Filter,On,Off;",
		"P3-;",
		"P3O[5],Pause when OSD is open,Off,On;",
		"P3O[6],Dim video after 60s,On,Off;",
		"P3-;",
		"P3-,NVRAM & High Scores;",
		"P3T[4],", OSD_VLINE, "Save Now;",
		"P3O[3],", OSD_VLINE, "Autosave on Menu,On,Off;",
		"H1P3T[1],", OSD_VLINE, "Clear;",
		"h1P3T[1],", OSD_VLINE, "Clear: Cancel Erase;",
		"h1P3T[2],", OSD_VLINE, "       Confirm Erase;",
		"hEP5,Controls;",
		"hEP5O[8],Fire Controls,Normal,P2 Controller;",
		"DIP;",
		"-;",
		"P6,Core Info;",
		"P6-;",
		"P6-,Atari Black Widow;",
		"P6-,Gravitar and Lunar Battle;",
		"P6-,     by Videodr0me 2026;",
		"P6-;",
		"P6-,If you enjoy reliving the;",
		"P6-,golden age of arcade games;",
		"P6-,please support my work and;",
		"P6-,future updates:;",
		"P6-;",
		"P6-,buymeacoffee.com/videodr0me;",
		"P4,Service Menu;",
		"P4-,WARNING: Leave at default!;",
		"P4-,Changes can degrade image;",
		"P4-,quality or exceed CRT specs;",
		"P4-,       See README.md;",
		"P4-;",
		"P4O[119:117],Override,Auto  Next: 240p ,240p  Next: 480i ,480i  Next: 480p ,480p  Next: 720p ,720p  Next: 1080p,1080p Next: Auto ;",
		"dFP4T[116],   Keep Resolution (10s);",
		"h0P4O[56],        120 Hz,Off        ,On         ;",
		"P4-;",
		"P4O[79:78],Aspect Ratio,Auto,Scale AR,Stretched,Pixel Perfect;",
		"P4-;",
		"P4O[11],Effects Bypass,Off,On;",
		"P4O[127:126],Buffer Mode,EOF + VBL,VBL,EOF;",
		"P4O[123:122],Bloom Exponent,2.50,2.25,2.00,1.50;",
		"-;",
		"R7,Reset;",
	"J1,Fire Right,Fire Left,Fire Up,Fire Down,Start 1,Start 2,Coin,Pause,Aux Coin,Coin Right;",
	"jn,A,Y,X,B,Start,Select,R,L;",
		"I,Profile: 80s Cruise Control,Profile: 80s Overdrive,Profile: Neon Fever Dream,Profile: Pinktoe Tarantula,Profile: Custom 1,Profile: Custom 2,Profile: A Touch of CRT,Copied to Custom 1,Copied to Custom 2,Video override reverted,Video mode: 480i,Video mode: 240p,Reading display size,Video mode: 480p;",
		"v,2;",
	"V,v3.10.",`BUILD_DATE
};


// Clock generation

assign SDRAM_CLK = ~clk_125;

pll pll
(
	.refclk(CLK_50M),
	.rst(1'b0),
	.outclk_0(clk_50),
	.outclk_1(clk_12),
	.outclk_2(),
	.outclk_3(clk_125),
	.locked(pll_locked)
);

hps_io #(.CONF_STR(CONF_STR)) hps_io
(
	.clk_sys(clk_12),
	.HPS_BUS(HPS_BUS),

	.buttons(buttons),
		.video_rotated(1'b0),
		.new_vmode(video_mode_toggle),
		.status(main_status),
		.status_in(status),
		.status_set(capture_reply),
		.EXT_BUS(extension_bus),
		.ps2_key(ps2_key),
		.info_req(profile_info_req),
		.info(profile_info),
		.status_menumask(osd_menu_mask),
	.gamma_bus(gamma_bus),
	.direct_video(direct_video),
	.forced_scandoubler(forced_scandoubler),

	.ioctl_download(ioctl_download),
	.ioctl_upload(ioctl_upload),
	.ioctl_upload_req(ioctl_upload_req),
	.ioctl_upload_index(8'd4),
	.ioctl_wait(ioctl_wait),
	.ioctl_wr(ioctl_wr),
	.ioctl_rd(ioctl_rd),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_din(ioctl_din),
	.ioctl_index(ioctl_index),

	.joystick_0(joy_0),
	.joystick_1(joy_1)
);

always @(posedge clk_12) begin
	if (ioctl_wr && (ioctl_index==1)) mod <= ioctl_dout;
	mod_bwidow     <= ( mod == 0 );
	mod_gravitar   <= ( mod == 1 );
	mod_lunarbat   <= ( mod == 2 );
end

// MRA bytes 0 and 1 supply D4 and B4 (SP-234 sheet 7A). The CPU reads
// them through POKEY ALLPOT at $6008 and $6808. Coinage uses D4 on
// Black Widow and B4 on Gravitar.
reg [7:0] sw[8];
always @(posedge clk_12)
	if (ioctl_wr && ioctl_index == 16'd254 && !ioctl_addr[26:3])
		sw[ioctl_addr[2:0]] <= ioctl_dout;


wire m_up     = joy_0[3];
wire m_down   = joy_0[2];
wire m_left   = joy_0[1];
wire m_right  = joy_0[0];

// Black Widow can use P2 directions to fire. On Gravitar and Lunar Battle,
// P1 joystick bits 4, 5 and 7 control Fire, Thrust and Shield.
wire m_fire_up     = (mod_bwidow && status[ST_P2]) ? joy_1[3] : joy_0[6];
wire m_fire_down   = (mod_bwidow && status[ST_P2]) ? joy_1[2] : joy_0[7];
wire m_fire_left   = (mod_bwidow && status[ST_P2]) ? joy_1[1] : joy_0[5];
wire m_fire_right  = (mod_bwidow && status[ST_P2]) ? joy_1[0] : joy_0[4];

wire m_start1     = joy[8];
wire m_start2     = joy[9];
wire m_coin       = joy[10];
wire m_pause      = joy[11];
wire m_auxcoin    = joy[12];
wire m_coin_right = joy[13];


// Pause controller
wire pause_cpu;
wire avg_source_tick;
wire earom_busy;
	// Compare only the fields that move new vectors. Lunar Battle has fixed geometry.
	function automatic logic [5:0] framing(input logic [127:0] cfg);
		logic [1:0] zoom;
		zoom = cfg[ZOOM_LSB +: 2];
		framing = {cfg[ORIENTATION_LSB +: 3], zoom == 2'd3 ? 2'd0 : zoom,
		           !mod_lunarbat && cfg[ST_GEOMETRIC]};
	endfunction

	wire framing_changed = menu_write && !settings_clear &&
	                       framing(main_status) != framing(stored_status);
	wire        pause_dim;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0] pause_dim_sync = 2'b00;

	always_ff @(posedge clk_125)
		pause_dim_sync <= {pause_dim_sync[0], pause_dim};

	assign paused_rgb = pause_dim_sync[1] ? {raw_video_r >> 1, raw_video_g >> 1, raw_video_b >> 1}
	                                      : {raw_video_r, raw_video_g, raw_video_b};

	pause #(.RW(8), .GW(8), .BW(8), .CLK_HZ(12_096_774)) pause_inst (
		.clk_sys(clk_12),
		.reset(reset),
		.user_button(m_pause),
		.pause_request(1'b0),
		.video_resized(video_resized),
		.framing_changed(framing_changed),
		.machine_running(avg_source_tick),
		.save_busy(earom_busy),
		.options({~status[ST_DIM], status[ST_OSD_PAUSE]}),
		.OSD_STATUS(OSD_STATUS),
		.r(8'd0),
		.g(8'd0),
		.b(8'd0),
		.pause_cpu(pause_cpu),
		.dim_video(pause_dim),
		.rgb_out()
	);
reg [7:0] input_0;
reg [7:0] input_3;
reg [7:0] input_4;

// Map active-low coin and service inputs to IN0 and game controls to IN3 and IN4.
//
// All three Gravitar revisions follow Atari's manual (TM-206, Table 1-3) and differ
// from MAME's reversed difficulty labels. D4 switch 4 ON sets bit 4 at
// $6008 for Easy. OFF clears it for Hard. Self-test selects E or H at
// $EF24 (Ver 1), $EF2B (Ver 2) or $EF39 (Ver 3).
always @(*) begin
	input_0 = 8'hff;
	input_3 = 8'hff;
	input_4 = 8'hff;

	if (mod_bwidow || mod_gravitar || mod_lunarbat)
		input_0 = ~{ 1'b0, 1'b1, sw[2][1], sw[2][0], 1'b0, m_auxcoin, m_coin, m_coin_right };

	// P10/11 switches 2-4 drive OPTION2:0 on IN3[7:5].
	if (mod_bwidow) begin
		input_3 = ~{ sw[2][4:2], 1'b0, m_up, m_down, m_left, m_right };
		input_4 = ~{ 1'b0, m_start2, m_start1, 1'b0, m_fire_up, m_fire_down, m_fire_left, m_fire_right };
	end else if (mod_gravitar || mod_lunarbat) begin
		input_3 = ~{ sw[2][4:2], m_fire_left, m_left, m_right, m_fire_right, m_fire_down };
		input_4 = ~{ 1'b0, m_start2, m_start1, 5'b0 };
	end
end

wire [7:0] pokey_a, pokey_b;
assign AUDIO_R = AUDIO_L;
assign AUDIO_S = 0;

wire signed [15:0] avg_x;
wire signed [15:0] avg_y;
wire [7:0]  avg_z_raw;
wire [7:0]  avg_z;
wire [2:0]  avg_rgb;
wire        avg_is_dot;
wire        avg_halted;

// The AVG and both POKEYs share the machine enable. A pause takes effect
// after the 6502 finishes its current write sequence.
bwidow_audio audio (
	.clk        (clk_12),
	.reset      (reset || nvram_loading),
	.enable     (avg_source_tick),
	.gravitar   (mod_gravitar || mod_lunarbat),
	.filter_off (status[ST_AUDIO_FILTER_OFF]),
	.pokey_a    (pokey_a),
	.pokey_b    (pokey_b),
	.pcm        (AUDIO_L)
);

wire machine_reset = platform_reset_src || reset_request;

BWIDOW_TOP BWIDOW_TOP
(
	.POKEYA_AUDIO(pokey_a),
	.POKEYB_AUDIO(pokey_b),

	.dn_addr(dl_addr),
	.dn_wr(ioctl_wr & rom_download),
	.dn_data(ioctl_dout),

	.AVG_X_OUT(avg_x),
	.AVG_Y_OUT(avg_y),
	.AVG_Z_OUT(avg_z_raw),
	.AVG_RGB_OUT(avg_rgb),
	.AVG_IS_DOT_OUT(avg_is_dot),
	.AVG_HALTED_OUT(avg_halted),
	.AVG_SOURCE_TICK(avg_source_tick),

	.input_0(input_0),
	.input_3(input_3),
	.input_4(input_4),

	.SW_B4(sw[1]),
	.SW_D4(sw[0]),

	.RESET_L(~machine_reset),
	.NVRAM_LOADING(nvram_loading),
	.clk_12(clk_12),

	.pause_h(pause_cpu),

	.earom_addr(earom_addr),
	.earom_din(earom_din),
	.earom_wr(earom_wr),
	.earom_ctrl_wr(earom_ctrl_wr),
	.earom_dout(earom_dout),
	.page_write(save_page_write),
	.page_addr(save_page_addr),
	.write_zero(save_write_zero),
	.cpu_pc(save_cpu_pc),
	.cpu_acc(save_cpu_acc),
	.ram_addr(save_ram_addr),
	.ram_data(save_ram_data),
	.ram_swap(save_ram_swap),
	.earom_reset(earom_reset)
);

	wire [1:0] effective_tonemapping = resolved_settings.tone;
(* romstyle = "logic" *) reg [7:0] z_lut[0:255] = '{default:0};
initial begin
	z_lut[0] = 8'd0; z_lut[1] = 8'd2; z_lut[2] = 8'd3; z_lut[3] = 8'd5; z_lut[4] = 8'd7;
	z_lut[5] = 8'd9; z_lut[6] = 8'd10; z_lut[7] = 8'd12; z_lut[8] = 8'd14; z_lut[9] = 8'd15;
	z_lut[10] = 8'd17; z_lut[11] = 8'd19; z_lut[12] = 8'd21; z_lut[13] = 8'd22; z_lut[14] = 8'd24;
	z_lut[15] = 8'd26; z_lut[16] = 8'd27; z_lut[17] = 8'd29; z_lut[18] = 8'd31; z_lut[19] = 8'd33;
	z_lut[20] = 8'd34; z_lut[21] = 8'd36; z_lut[22] = 8'd38; z_lut[23] = 8'd39; z_lut[24] = 8'd41;
	z_lut[25] = 8'd43; z_lut[26] = 8'd45; z_lut[27] = 8'd46; z_lut[28] = 8'd48; z_lut[29] = 8'd50;
	z_lut[30] = 8'd52; z_lut[31] = 8'd54; z_lut[32] = 8'd56; z_lut[33] = 8'd58; z_lut[34] = 8'd60;
	z_lut[35] = 8'd62; z_lut[36] = 8'd64; z_lut[37] = 8'd66; z_lut[38] = 8'd68; z_lut[39] = 8'd70;
	z_lut[40] = 8'd72; z_lut[41] = 8'd74; z_lut[42] = 8'd76; z_lut[43] = 8'd78; z_lut[44] = 8'd80;
	z_lut[45] = 8'd82; z_lut[46] = 8'd84; z_lut[47] = 8'd86; z_lut[48] = 8'd88; z_lut[49] = 8'd90;
	z_lut[50] = 8'd92; z_lut[51] = 8'd94; z_lut[52] = 8'd96; z_lut[53] = 8'd98; z_lut[54] = 8'd100;
	z_lut[55] = 8'd102; z_lut[56] = 8'd104; z_lut[57] = 8'd106; z_lut[58] = 8'd108; z_lut[59] = 8'd110;
	z_lut[60] = 8'd112; z_lut[61] = 8'd114; z_lut[62] = 8'd116; z_lut[63] = 8'd118; z_lut[64] = 8'd120;
	z_lut[65] = 8'd122; z_lut[66] = 8'd124; z_lut[67] = 8'd126; z_lut[68] = 8'd128; z_lut[69] = 8'd130;
	z_lut[70] = 8'd132; z_lut[71] = 8'd134; z_lut[72] = 8'd136; z_lut[73] = 8'd138; z_lut[74] = 8'd140;
	z_lut[75] = 8'd142; z_lut[76] = 8'd144; z_lut[77] = 8'd146; z_lut[78] = 8'd148; z_lut[79] = 8'd150;
	z_lut[80] = 8'd152; z_lut[81] = 8'd154; z_lut[82] = 8'd156; z_lut[83] = 8'd158; z_lut[84] = 8'd160;
	z_lut[85] = 8'd162; z_lut[86] = 8'd164; z_lut[87] = 8'd166; z_lut[88] = 8'd168; z_lut[89] = 8'd170;
	z_lut[90] = 8'd172; z_lut[91] = 8'd174; z_lut[92] = 8'd176; z_lut[93] = 8'd178; z_lut[94] = 8'd180;
	z_lut[95] = 8'd182; z_lut[96] = 8'd184; z_lut[97] = 8'd186; z_lut[98] = 8'd188; z_lut[99] = 8'd190;
	z_lut[100] = 8'd192; z_lut[101] = 8'd194; z_lut[102] = 8'd196; z_lut[103] = 8'd198; z_lut[104] = 8'd200;
	z_lut[105] = 8'd202; z_lut[106] = 8'd204; z_lut[107] = 8'd206; z_lut[108] = 8'd208; z_lut[109] = 8'd210;
	z_lut[110] = 8'd212; z_lut[111] = 8'd214; z_lut[112] = 8'd216; z_lut[113] = 8'd216; z_lut[114] = 8'd217;
	z_lut[115] = 8'd217; z_lut[116] = 8'd217; z_lut[117] = 8'd217; z_lut[118] = 8'd218; z_lut[119] = 8'd218;
	z_lut[120] = 8'd218; z_lut[121] = 8'd219; z_lut[122] = 8'd219; z_lut[123] = 8'd219; z_lut[124] = 8'd219;
	z_lut[125] = 8'd220; z_lut[126] = 8'd220; z_lut[127] = 8'd220; z_lut[128] = 8'd221; z_lut[129] = 8'd221;
	z_lut[130] = 8'd221; z_lut[131] = 8'd221; z_lut[132] = 8'd222; z_lut[133] = 8'd222; z_lut[134] = 8'd222;
	z_lut[135] = 8'd223; z_lut[136] = 8'd223; z_lut[137] = 8'd223; z_lut[138] = 8'd223; z_lut[139] = 8'd224;
	z_lut[140] = 8'd224; z_lut[141] = 8'd224; z_lut[142] = 8'd225; z_lut[143] = 8'd225; z_lut[144] = 8'd225;
	z_lut[145] = 8'd225; z_lut[146] = 8'd226; z_lut[147] = 8'd226; z_lut[148] = 8'd226; z_lut[149] = 8'd227;
	z_lut[150] = 8'd227; z_lut[151] = 8'd227; z_lut[152] = 8'd227; z_lut[153] = 8'd228; z_lut[154] = 8'd228;
	z_lut[155] = 8'd228; z_lut[156] = 8'd229; z_lut[157] = 8'd229; z_lut[158] = 8'd229; z_lut[159] = 8'd229;
	z_lut[160] = 8'd230; z_lut[161] = 8'd230; z_lut[162] = 8'd230; z_lut[163] = 8'd231; z_lut[164] = 8'd231;
	z_lut[165] = 8'd231; z_lut[166] = 8'd231; z_lut[167] = 8'd232; z_lut[168] = 8'd232; z_lut[169] = 8'd233;
	z_lut[170] = 8'd233; z_lut[171] = 8'd234; z_lut[172] = 8'd234; z_lut[173] = 8'd235; z_lut[174] = 8'd235;
	z_lut[175] = 8'd236; z_lut[176] = 8'd236; z_lut[177] = 8'd237; z_lut[178] = 8'd237; z_lut[179] = 8'd238;
	z_lut[180] = 8'd239; z_lut[181] = 8'd239; z_lut[182] = 8'd240; z_lut[183] = 8'd240; z_lut[184] = 8'd241;
	z_lut[185] = 8'd241; z_lut[186] = 8'd242; z_lut[187] = 8'd242; z_lut[188] = 8'd243; z_lut[189] = 8'd244;
	z_lut[190] = 8'd244; z_lut[191] = 8'd245; z_lut[192] = 8'd245; z_lut[193] = 8'd246; z_lut[194] = 8'd246;
	z_lut[195] = 8'd247; z_lut[196] = 8'd247; z_lut[197] = 8'd248; z_lut[198] = 8'd248; z_lut[199] = 8'd249;
	z_lut[200] = 8'd250; z_lut[201] = 8'd250; z_lut[202] = 8'd251; z_lut[203] = 8'd251; z_lut[204] = 8'd252;
	z_lut[205] = 8'd252; z_lut[206] = 8'd253; z_lut[207] = 8'd253; z_lut[208] = 8'd254; z_lut[209] = 8'd254;
	z_lut[210] = 8'd255; z_lut[211] = 8'd255; z_lut[212] = 8'd255; z_lut[213] = 8'd255; z_lut[214] = 8'd255;
	z_lut[215] = 8'd255; z_lut[216] = 8'd255; z_lut[217] = 8'd255; z_lut[218] = 8'd255; z_lut[219] = 8'd255;
	z_lut[220] = 8'd255; z_lut[221] = 8'd255; z_lut[222] = 8'd255; z_lut[223] = 8'd255; z_lut[224] = 8'd255;
	z_lut[225] = 8'd255; z_lut[226] = 8'd255; z_lut[227] = 8'd255; z_lut[228] = 8'd255; z_lut[229] = 8'd255;
	z_lut[230] = 8'd255; z_lut[231] = 8'd255; z_lut[232] = 8'd255; z_lut[233] = 8'd255; z_lut[234] = 8'd255;
	z_lut[235] = 8'd255; z_lut[236] = 8'd255; z_lut[237] = 8'd255; z_lut[238] = 8'd255; z_lut[239] = 8'd255;
	z_lut[240] = 8'd255; z_lut[241] = 8'd255; z_lut[242] = 8'd255; z_lut[243] = 8'd255; z_lut[244] = 8'd255;
	z_lut[245] = 8'd255; z_lut[246] = 8'd255; z_lut[247] = 8'd255; z_lut[248] = 8'd255; z_lut[249] = 8'd255;
	z_lut[250] = 8'd255; z_lut[251] = 8'd255; z_lut[252] = 8'd255; z_lut[253] = 8'd255; z_lut[254] = 8'd255;
	z_lut[255] = 8'd255;
end

wire raw_beam_on = (|avg_z_raw && (avg_rgb != 3'b000));
reg raw_beam_on_d = 0;
always @(posedge clk_12)
	if (avg_source_tick) raw_beam_on_d <= raw_beam_on;

wire [8:0] z_base = {1'b0, avg_z_raw};
wire [8:0] z_inertia_soft = (raw_beam_on && !raw_beam_on_d) ? (z_base + (z_base >> 1)) : z_base;
assign avg_z = (z_inertia_soft > 9'd232) ? 8'd232 : z_inertia_soft[7:0];

wire [16:0] linear1_mult = avg_z * 17'd311;
wire [7:0] linear1_final_z = (avg_z >= 8'd210) ? 8'd255 : linear1_mult[15:8];
wire [16:0] linear2_mult = avg_z * 17'd389;
wire [7:0] linear2_final_z = (avg_z >= 8'd168) ? 8'd255 : linear2_mult[15:8];

wire [7:0] final_z =
	(effective_tonemapping == TONE_LINEAR1) ? linear1_final_z :
	(effective_tonemapping == TONE_LINEAR2) ? linear2_final_z :
	(effective_tonemapping == TONE_BRIGHT)  ? z_lut[avg_z] :
	                                          avg_z;

	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0] video_mode_restart_src = 2'b00;
	always_ff @(posedge clk_12)
		video_mode_restart_src <= {video_mode_restart_src[0], video_mode_restart};
	wire video_reset = reset || video_mode_restart_src[1];

	wire [1:0] geometry_mode = mod_lunarbat         ? GEOM_LUNAR_BATTLE :
	                           status[ST_GEOMETRIC] ? GEOM_EQUAL :
	                           mod_gravitar         ? GEOM_GRAVITAR :
	                                                  GEOM_BLACK_WIDOW;

	atari_video video (
		.clk_source(clk_12),
		.clk_render(clk_125),
		.video_reset(video_reset),
		.init_reset(!pll_ready_src),
		.allow_hdmi_lock(main_ready),
		.display_timeout(display_timeout),
		.display_retry_toggle(display_retry_toggle),
		.direct_video(direct_video),
		.forced_scandoubler(forced_scandoubler),
		.hdmi_width(HDMI_WIDTH),
		.hdmi_height(HDMI_HEIGHT),
		.mode_120hz(applied_120hz),
		.video_override(video_override),
		.crt_vertical_position(status[CRT_VERTICAL_LSB +: 3]),
		.crt_horizontal_position(status[CRT_HORIZONTAL_LSB +: 3]),
		.aspect_ratio(status[ASPECT_LSB +: 2]),
		.buffer_mode(status[BUFFER_MODE_LSB +: 2]),
		.geometry_orientation(status[ORIENTATION_LSB +: 3]),
		.geometry_zoom(status[ZOOM_LSB +: 2]),
		.geometry_mode(geometry_mode),
		.mod_bwidow(mod_bwidow),
		.profile_settings(resolved_settings),
		.effects_bypass(status[ST_BYPASS]),
		.bloom_exp(status[BLOOM_EXP_LSB +: 2]),
		.clk_avg(clk_12),
		.source_tick(avg_source_tick),
		.avg_x(avg_x),
		.avg_y(avg_y),
		.avg_color({1'b0, avg_rgb}),
		.avg_z(final_z),
		.avg_sample(raw_beam_on),
		.avg_is_dot(avg_is_dot),
		.frame_done(avg_halted),
		.flash_level(8'd0),
		.video_arx(VIDEO_ARX),
		.video_ary(VIDEO_ARY),
		.ce_pixel(CE_PIXEL),
		.video_de(VGA_DE),
		.video_r(raw_video_r),
		.video_g(raw_video_g),
		.video_b(raw_video_b),
		.hsync(VGA_HS),
		.vsync(VGA_VS),
		.field(video_field),
		.mode_supports_120hz(video_supports_120hz),
		.profile_resolution(profile_resolution),
		.auto_resolution(auto_resolution),
		.auto_height_valid(auto_height_valid),
		.fifo_high_water(fifo_full),
		.video_mode_toggle(video_mode_toggle),
		.video_freeze(video_freeze),
		.mode_restart(video_mode_restart),
		.ddram_clk(DDRAM_CLK),
		.ddram_busy(DDRAM_BUSY),
		.ddram_burst_count(DDRAM_BURSTCNT),
		.ddram_address(DDRAM_ADDR),
		.ddram_data_out(DDRAM_DOUT),
		.ddram_data_ready(DDRAM_DOUT_READY),
		.ddram_read(DDRAM_RD),
		.ddram_data_in(DDRAM_DIN),
		.ddram_byte_enable(DDRAM_BE),
		.ddram_write(DDRAM_WE),
		.sdram_data_in(SDRAM_DQ),
		.sdram_data_out(sdram_data_out),
		.sdram_data_oe(sdram_data_oe),
		.sdram_cke(SDRAM_CKE),
		.sdram_ncs(SDRAM_nCS),
		.sdram_nras(SDRAM_nRAS),
		.sdram_ncas(SDRAM_nCAS),
		.sdram_nwe(SDRAM_nWE),
		.sdram_dqm(sdram_dqm),
		.sdram_address(SDRAM_A),
		.sdram_bank(SDRAM_BA)
	);

bwidow_nvram nvram (
	.clk(clk_12),
	.page_write(save_page_write),
	.page_addr(save_page_addr),
	.write_zero(save_write_zero),
	.cpu_pc(save_cpu_pc),
	.cpu_acc(save_cpu_acc),
	.ram_addr(save_ram_addr),
	.ram_data(save_ram_data),
	.ram_swap(save_ram_swap),
	.earom_reset(earom_reset),
	.earom_addr(earom_addr),
	.earom_din(earom_din),
	.earom_wr(earom_wr),
	.earom_ctrl_wr(earom_ctrl_wr),
	.earom_dout(earom_dout),
	.save_busy(earom_busy),
	.autosave(nvram_menu && !status[ST_AUTOSAVE_OFF]),
	.save_request(save_nvram),
	.clear_request(clear_nvram),
	.ioctl_download(ioctl_download),
	.ioctl_upload(ioctl_upload),
	.ioctl_index(ioctl_index),
	.ioctl_addr(ioctl_addr),
	.ioctl_wr(ioctl_wr),
	.ioctl_rd(ioctl_rd),
	.ioctl_dout(ioctl_dout),
	.ioctl_din(ioctl_din),
	.ioctl_upload_req(ioctl_upload_req),
	.ioctl_wait(ioctl_wait),
	.loading(nvram_loading)
);

endmodule

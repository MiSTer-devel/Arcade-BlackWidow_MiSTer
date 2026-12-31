// ============================================================================
// Atari vector video presentation.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Connects AVG samples to the framebuffer and controls raster timing.
// Live picture adjustments may mix old and new settings until the affected
// pixels leave the filters and the phosphor accumulator.
//
// The mode controller schedules timing, interlace, bypass and visible halo
// delay changes at video boundaries. HDMI_FREEZE holds the scaled picture
// during the changes. Direct Video and unscaled VGA can show the transition.
// ============================================================================

`default_nettype none

module atari_video (
	input  wire         clk_source,
	input  wire         clk_render,
	input  wire         video_reset,
	input  wire         init_reset,
	input  wire         allow_hdmi_lock,
	input  wire         display_timeout,
	input  wire         display_retry_toggle,

	input  wire         direct_video,
	input  wire         forced_scandoubler,
	input  wire  [11:0] hdmi_width,
	input  wire  [11:0] hdmi_height,
	input  wire         mode_120hz,
	input  wire   [2:0] video_override,
	input  wire   [2:0] crt_vertical_position,
	input  wire   [2:0] crt_horizontal_position,
	input  wire   [1:0] aspect_ratio,
	input  wire   [1:0] buffer_mode,
	input  wire   [2:0] geometry_orientation,
	input  wire   [1:0] geometry_zoom,
	input  wire   [1:0] geometry_mode,
	input  wire         mod_bwidow,

	input vfb_control_pkg::vfb_profile_settings_t profile_settings,
	input wire                                    effects_bypass,
	input wire  [1:0]                             bloom_exp,
	input  wire                clk_avg, source_tick,
	input  wire  signed [15:0] avg_x, avg_y,
	input  wire          [3:0] avg_color,
	input  wire          [7:0] avg_z, flash_level,
	input  wire                avg_sample, avg_is_dot, frame_done,

	output logic [12:0] video_arx,
	output logic [12:0] video_ary,
	output logic        ce_pixel,
	output wire         video_de,
	output logic  [7:0] video_r,
	output logic  [7:0] video_g,
	output logic  [7:0] video_b,
	output logic        hsync,
	output logic        vsync,
	output logic        field,
	output logic        mode_supports_120hz,
	output wire   [1:0] profile_resolution,
	output wire   [1:0] auto_resolution,
	output wire         auto_height_valid,
	output logic        fifo_high_water,
	output logic        video_mode_toggle,
	output logic        video_freeze,
	output logic        mode_restart,

	output logic        ddram_clk,
	input  wire         ddram_busy,
	output logic  [7:0] ddram_burst_count,
	output logic [28:0] ddram_address,
	input  wire  [63:0] ddram_data_out,
	input  wire         ddram_data_ready,
	output logic        ddram_read,
	output logic [63:0] ddram_data_in,
	output logic  [7:0] ddram_byte_enable,
	output logic        ddram_write,

	input  wire  [15:0] sdram_data_in,
	output logic [15:0] sdram_data_out,
	output logic        sdram_data_oe,
	output logic        sdram_cke,
	output logic        sdram_ncs,
	output logic        sdram_nras,
	output logic        sdram_ncas,
	output logic        sdram_nwe,
	output logic  [1:0] sdram_dqm,
	output logic [12:0] sdram_address,
	output logic  [1:0] sdram_bank
);

	import vfb_video_modes_pkg::*;

	wire hblank, vblank;

	typedef struct packed {
		logic        main_ready;
		logic        direct_video;
		logic        direct_auto_480p;
		logic        display_timeout;
		logic        retry_toggle;
		logic        mode_120hz;
		logic [2:0]  video_override;
		logic [2:0]  vertical_position;
		logic [2:0]  horizontal_position;
		logic        bypass;
		logic        halo_grid;
		logic [1:0]  aspect_ratio;
	} video_control_t;
	// Register the combined source control bus in clk_source before crossing to clk_render.
	wire            direct_auto_480p = direct_video && forced_scandoubler;
	video_control_t control_in;
	(* preserve *)
	video_control_t control_src_q = '0;
	assign          control_in    = {allow_hdmi_lock, direct_video, direct_auto_480p,
	                                 display_timeout, display_retry_toggle, mode_120hz, video_override,
	                                 crt_vertical_position, crt_horizontal_position,
	                                 effects_bypass, profile_settings.halo_grid, aspect_ratio};
	always_ff @(posedge clk_source) begin
		if (init_reset) control_src_q <= '0;
		else            control_src_q <= control_in;
	end
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	video_control_t control_meta           =   '0,
	                control_sync           =   '0;
	video_control_t control_sync_d         =   '0,
	                control_stable         =   '0;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic           init_reset_render_meta = 1'b1,
	                init_reset_render      = 1'b1;
	wire  [11:0]    stable_width, stable_height;

	atari_display_size display_size (
		.clk_render  (clk_render),
		.init_reset  (init_reset_render),
		.main_ready  (control_stable.main_ready),
		.direct_video(control_stable.direct_video),
		.timeout     (control_stable.display_timeout),
		.retry_toggle(control_stable.retry_toggle),
		.hdmi_width  (hdmi_width),
		.hdmi_height (hdmi_height),
		.width       (stable_width),
		.height      (stable_height)
	);

	// Only the preset index and its validity return to the menu clock domain.
	wire   [11:0] sync_auto_height  = auto_raster_height(stable_height);
	assign        auto_height_valid = stable_height != 12'd0;
	assign        auto_resolution   = sync_auto_height == 12'd1080 ?
	                                  atari_config_pkg::RES_1080P :
	                                  sync_auto_height == 12'd720 ? atari_config_pkg::RES_720P :
	                                      atari_config_pkg::RES_480P;

	// Decode request parameters from control_sync and register them alongside control_stable.
	wire         sync_ovr_valid             = (control_sync.video_override >=
	     atari_config_pkg::VIDEO_OVR_240P) &&
	    (control_sync.video_override <= atari_config_pkg::VIDEO_OVR_1080P);
	wire         sync_ovr_240p              = control_sync.video_override ==
	                                          atari_config_pkg::VIDEO_OVR_240P;
	wire         sync_ovr_480i              = control_sync.video_override ==
	                                          atari_config_pkg::VIDEO_OVR_480I;
	wire         sync_ovr_480p              = control_sync.video_override ==
	                                          atari_config_pkg::VIDEO_OVR_480P;
	wire         sync_ovr_720p              = control_sync.video_override ==
	                                          atari_config_pkg::VIDEO_OVR_720P;
	wire         sync_ovr_1080p             = control_sync.video_override ==
	                                          atari_config_pkg::VIDEO_OVR_1080P;
	wire         sync_height_supports_120hz = sync_ovr_valid ?
	                                          (sync_ovr_480p || sync_ovr_720p) :
	                                          (stable_height >= 12'd480 &&
	                                           stable_height <= 12'd768);
	wire         sync_request_120hz         = control_sync.mode_120hz && sync_height_supports_120hz;
	wire         sync_auto_480i             = stable_height < 12'd480 && !control_sync.direct_auto_480p;
	wire         sync_request_480i          = sync_ovr_valid ? sync_ovr_480i : sync_auto_480i;

	wire  [11:0] sync_request_height              = sync_ovr_240p ? 12'd240 :
	                                                (sync_ovr_480i || sync_ovr_480p) ? 12'd480 :
	                                                    sync_ovr_720p ? 12'd720 :
	                                                        sync_ovr_1080p ? 12'd1080 :
	                                                            sync_auto_height;
	wire  [2:0]  sync_request_crt_position        = sync_request_height < 12'd720 ?
	                                                control_sync.vertical_position :
	                                                3'd0;
	wire  [2:0]  sync_request_horizontal_position = sync_request_height < 12'd720 ?
	                                                control_sync.horizontal_position :
	                                                3'd0;
	logic        height_supports_120hz            =  1'b0;
	logic        request_120hz                    =  1'b0;
	logic        request_480i                     =  1'b0;
	logic [11:0] request_height                   = 12'd0;
	logic [2:0]  request_crt_position             =  3'd0;
	logic [2:0]  request_horizontal_position      =  3'd0;
	logic        request_auto_valid               =  1'b0;
	always_ff @(posedge clk_render or posedge init_reset) begin
		if (init_reset)
			{init_reset_render, init_reset_render_meta} <= 2'b11;
		else
			{init_reset_render, init_reset_render_meta} <= {init_reset_render_meta, 1'b0};
	end
	always_ff @(posedge clk_render) begin
		control_meta   <= control_src_q;
		control_sync   <= control_meta;
		control_sync_d <= control_sync;
		if (init_reset_render) begin
			control_stable              <=    '0;
			request_auto_valid          <=  1'b0;
			height_supports_120hz       <=  1'b0;
			request_120hz               <=  1'b0;
			request_480i                <=  1'b0;
			request_height              <= 12'd0;
			request_crt_position        <=  3'd0;
			request_horizontal_position <=  3'd0;
		end else if (control_sync == control_sync_d) begin
			control_stable              <= control_sync;
			request_auto_valid          <= auto_height_valid;
			height_supports_120hz       <= sync_height_supports_120hz;
			request_120hz               <= sync_request_120hz;
			request_480i                <= sync_request_480i;
			request_height              <= sync_request_height;
			request_crt_position        <= sync_request_crt_position;
			request_horizontal_position <= sync_request_horizontal_position;
		end
	end

	video_mode_t mode_q = DEFAULT_VIDEO_MODE;

	wire        [11:0] fb_width            = mode_q.fb_width;
	wire        [11:0] fb_height           = mode_q.fb_height;
	wire               is_120hz            = mode_q.is_120hz;
	wire               is_interlaced       = mode_q.is_interlaced;
	wire signed [4:0]  crt_vertical_offset = mode_q.crt_vertical_offset;

	assign profile_resolution = fb_height >= 12'd1000 ? atari_config_pkg::RES_1080P :
	                            fb_height >= 12'd700  ? atari_config_pkg::RES_720P :
	                            fb_height >= 12'd400  ? atari_config_pkg::RES_480P :
	                                                    atari_config_pkg::RES_240P;

	video_mode_t requested_mode = DEFAULT_VIDEO_MODE;
	video_mode_t pending_mode_q = DEFAULT_VIDEO_MODE;
	// Omit video_override so Auto <-> explicit override on the same raster causes no restart.
	typedef struct packed {
		logic [11:0] height;
		logic [2:0]  horizontal_position;
		logic [2:0]  crt_position;
		logic        mode_120hz;
		logic        interlaced;
		logic        halo_grid;
	} video_key_t;
	logic        request_valid  = 1'b0;
	logic        request_bypass = 1'b1;
	video_key_t  request_key = '0, key_active_q = '0, key_pending_q = '0;

	wire control_ovr_active    = (control_stable.video_override >=
	                              atari_config_pkg::VIDEO_OVR_240P) &&
	                             (control_stable.video_override <=
	                              atari_config_pkg::VIDEO_OVR_1080P);
	wire request_inputs_stable = (control_ovr_active || request_auto_valid) &&
	                             control_stable == control_sync && control_sync == control_sync_d;

	always_ff @(posedge clk_render) begin
		if (init_reset_render) begin
			requested_mode <= DEFAULT_VIDEO_MODE;
			request_valid  <= 1'b0;
			request_bypass <= 1'b1;
			request_key    <=   '0;
		end else begin
			requested_mode                  <= decode_video_mode(request_height,
			                                                     request_120hz, request_480i,
			                                                     request_crt_position,
			                                                     request_horizontal_position);
			request_valid                   <= request_inputs_stable;
			request_bypass                  <= control_stable.bypass;
			request_key.height              <= request_height;
			request_key.horizontal_position <= request_horizontal_position;
			request_key.crt_position        <= request_crt_position;
			request_key.mode_120hz          <= request_120hz;
			request_key.interlaced          <= request_480i;
			request_key.halo_grid           <= control_stable.halo_grid;
		end
	end

	// Prevent partial frames during video-mode and effects-bypass changes.
	typedef enum logic [2:0] {
		MODE_WAIT_START,
		MODE_START_TIMING,
		MODE_START_HOLD,
		MODE_RUN,
		MODE_WAIT_ACTIVE_VBLANK,
		MODE_WAIT_TIMING_WRAP,
		MODE_WAIT_TARGET_VBLANK,
		MODE_HOLD_TARGET_FRAME
	} mode_state_t;

	mode_state_t mode_state           = MODE_WAIT_START;
	logic        mode_ready           = 1'b0;
	logic        video_mode_toggle_q  = 1'b0;
	logic        video_freeze_q       = 1'b1;
	logic        active_bypass_q      = 1'b1;
	logic        pending_bypass_q     = 1'b1;
	logic        transition_timing_q  = 1'b0;
	logic        transition_restart_q = 1'b0;
	logic        mode_restart_q       = 1'b0;
	logic        geometry_request = 1'b0, geometry_ack_src = 1'b0;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0]  geometry_ack_sync = 2'b00;
	wire         geometry_accepted = geometry_ack_sync[1] == geometry_request;
	always_ff @(posedge clk_render)
		geometry_ack_sync <= {geometry_ack_sync[0], geometry_ack_src};
	logic        raw_path_vblank;
	logic        processed_path_vblank;
	logic        raw_path_vblank_q       = 1'b1;
	logic        processed_path_vblank_q = 1'b1;
	logic        output_vblank_q         = 1'b1;
	logic        output_vblank_entry_q   = 1'b0;
	logic        frame_wrap;
	logic        mode_commit;
	logic        grid_commit;

	// Only the processed path changes pipeline delay when halo_grid changes.
	video_key_t alternate_grid_key;
	always_comb begin
		alternate_grid_key           = key_active_q;
		alternate_grid_key.halo_grid = !key_active_q.halo_grid;
	end
	wire grid_only = !active_bypass_q && !pending_bypass_q && (key_pending_q == alternate_grid_key);

	wire         raw_path_vblank_entry           = raw_path_vblank && !raw_path_vblank_q;
	wire         processed_path_vblank_entry     = processed_path_vblank &&
	                                               !processed_path_vblank_q;
	wire         progressive_active_vblank_entry = active_bypass_q ? raw_path_vblank_entry
	                                                               : processed_path_vblank_entry;
	wire         progressive_target_vblank_entry = pending_bypass_q ? raw_path_vblank_entry
	                                                                : processed_path_vblank_entry;
	wire         active_path_vblank_entry        = key_active_q.interlaced ?
	                                               output_vblank_entry_q :
	                                               progressive_active_vblank_entry;
	wire         target_path_vblank_entry        = key_pending_q.interlaced ?
	                                               output_vblank_entry_q :
	                                               progressive_target_vblank_entry;
	wire         hidden_grid_change              = active_bypass_q && request_bypass &&
	                                               (request_key == alternate_grid_key);
	wire         request_changed                 = !hidden_grid_change &&
	                                               ((request_key != key_active_q) ||
	                                                (request_bypass != active_bypass_q));
	wire         profile_path_commit             = (mode_state == MODE_WAIT_TARGET_VBLANK) &&
	                                               !transition_restart_q &&
	                                               target_path_vblank_entry &&
	                                               (pending_bypass_q != active_bypass_q);

	assign video_mode_toggle = video_mode_toggle_q;
	assign video_freeze      = video_freeze_q || (!control_ovr_active && !request_auto_valid);
	assign mode_restart      = mode_restart_q;

	always_ff @(posedge clk_render) begin
		if (init_reset_render) begin
			raw_path_vblank_q       <= 1'b1;
			processed_path_vblank_q <= 1'b1;
			output_vblank_q         <= 1'b1;
			output_vblank_entry_q   <= 1'b0;
		end else begin
			raw_path_vblank_q       <= raw_path_vblank;
			processed_path_vblank_q <= processed_path_vblank;
			output_vblank_entry_q   <= ce_pixel && vblank && !output_vblank_q;
			if (ce_pixel) output_vblank_q <= vblank;
		end
	end

	always_ff @(posedge clk_render) begin
		if (init_reset_render) begin
			geometry_request     <= 1'b0;
			mode_q               <= DEFAULT_VIDEO_MODE;
			pending_mode_q       <= DEFAULT_VIDEO_MODE;
			key_active_q         <=   '0;
			key_pending_q        <=   '0;
			active_bypass_q      <= 1'b1;
			pending_bypass_q     <= 1'b1;
			transition_timing_q  <= 1'b0;
			transition_restart_q <= 1'b0;
			mode_restart_q       <= 1'b0;
			mode_state           <= MODE_WAIT_START;
			mode_ready           <= 1'b0;
			video_freeze_q       <= 1'b1;
		end else begin
			case (mode_state)
				MODE_WAIT_START:         begin
					mode_ready     <= 1'b0;
					video_freeze_q <= 1'b1;
					mode_restart_q <= 1'b0;
					if (request_valid) begin
						geometry_request <= !geometry_request;
						mode_q           <= requested_mode;
						pending_mode_q   <= requested_mode;
						key_active_q     <= request_key;
						key_pending_q    <= request_key;
						active_bypass_q  <= request_bypass;
						pending_bypass_q <= request_bypass;
						mode_state       <= MODE_START_TIMING;
					end
				end

				MODE_START_TIMING:       begin
					mode_ready     <= 1'b1;
					video_freeze_q <= 1'b1;
					mode_state     <= MODE_START_HOLD;
				end

				MODE_START_HOLD:         begin
					mode_ready     <= 1'b1;
					video_freeze_q <= 1'b1;
					if (frame_wrap && geometry_accepted) begin
						video_freeze_q <= 1'b0;
						mode_state     <= MODE_RUN;
					end
				end

				MODE_RUN:                begin
					mode_ready           <= 1'b1;
					video_freeze_q       <= 1'b0;
					mode_restart_q       <= 1'b0;
					transition_restart_q <= 1'b0;
					// Update halo_grid at blanking while Effects Bypass keeps video uninterrupted.
					if (request_valid && hidden_grid_change && active_path_vblank_entry)
						key_active_q.halo_grid <= request_key.halo_grid;
					if (request_valid && request_changed) begin
						pending_mode_q   <= requested_mode;
						key_pending_q    <= request_key;
						pending_bypass_q <= request_bypass;
						mode_state       <= MODE_WAIT_ACTIVE_VBLANK;
					end
				end

				MODE_WAIT_ACTIVE_VBLANK: begin
					mode_ready     <= 1'b1;
					video_freeze_q <= 1'b0;
					if (request_valid && !request_changed) begin
						mode_state <= MODE_RUN;
					end else if (request_valid) begin
						pending_mode_q   <= requested_mode;
						key_pending_q    <= request_key;
						pending_bypass_q <= request_bypass;
						if (active_path_vblank_entry) begin
							transition_timing_q  <= (request_key != key_active_q);
							transition_restart_q <= (requested_mode.fb_width != mode_q.fb_width) ||
							                        (requested_mode.fb_height != mode_q.fb_height);
							video_freeze_q       <= 1'b1;
							mode_state           <= (request_key != key_active_q) ?
							                        MODE_WAIT_TIMING_WRAP :
							                        MODE_WAIT_TARGET_VBLANK;
						end
					end
				end

				MODE_WAIT_TIMING_WRAP:   begin
					mode_ready     <= 1'b1;
					video_freeze_q <= 1'b1;
					if (grid_commit) begin
						key_active_q <= key_pending_q;
						mode_state   <= MODE_WAIT_TARGET_VBLANK;
					end else if (mode_commit) begin
						if (transition_restart_q) geometry_request <= !geometry_request;
						mode_q              <= pending_mode_q;
						key_active_q        <= key_pending_q;
						video_mode_toggle_q <= !video_mode_toggle_q;
						mode_restart_q      <= transition_restart_q;
						mode_state          <= MODE_WAIT_TARGET_VBLANK;
					end
				end

				MODE_WAIT_TARGET_VBLANK: begin
					mode_ready     <= 1'b1;
					video_freeze_q <= 1'b1;
					if (transition_restart_q && frame_wrap && geometry_accepted) begin
						mode_restart_q  <= 1'b0;
						key_active_q    <= key_pending_q;
						active_bypass_q <= pending_bypass_q;
						mode_state      <= MODE_HOLD_TARGET_FRAME;
					end else if (!transition_restart_q && target_path_vblank_entry) begin
						key_active_q    <= key_pending_q;
						active_bypass_q <= pending_bypass_q;
						if (!transition_timing_q) video_mode_toggle_q <= !video_mode_toggle_q;
						mode_state <= MODE_HOLD_TARGET_FRAME;
					end
				end

				// After a geometry restart, release freeze at the next raster wrap.
				// Other transitions wait for the next vertical blank on the target path.
				MODE_HOLD_TARGET_FRAME:  begin
					mode_ready     <= 1'b1;
					video_freeze_q <= 1'b1;
					if (transition_restart_q && frame_wrap) begin
						transition_restart_q <= 1'b0;
						video_freeze_q       <= 1'b0;
						mode_state           <= MODE_RUN;
					end else if (!transition_restart_q && target_path_vblank_entry) begin
						video_freeze_q <= 1'b0;
						mode_state     <= MODE_RUN;
					end
				end

				default:                 begin
					mode_state     <= MODE_WAIT_START;
					mode_ready     <= 1'b0;
					video_freeze_q <= 1'b1;
					mode_restart_q <= 1'b0;
				end
			endcase
		end
	end

	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [1:0]  geometry_request_sync = 2'b00;
	logic [23:0] geometry_src          = {DEFAULT_VIDEO_MODE.fb_width,
	                                      DEFAULT_VIDEO_MODE.fb_height};
	logic        geometry_valid_src    =  1'b0;
	// The mode register holds both dimensions until the source acknowledges capture.
	always_ff @(posedge clk_avg) begin
		if (init_reset) begin
			geometry_request_sync <= 2'b00;
			geometry_ack_src      <=  1'b0;
			geometry_valid_src    <=  1'b0;
		end else begin
			geometry_request_sync <= {geometry_request_sync[0], geometry_request};
			if (geometry_request_sync[1] != geometry_ack_src) begin
				geometry_src       <= {fb_width, fb_height};
				geometry_ack_src   <= geometry_request_sync[1];
				geometry_valid_src <= 1'b1;
			end
		end
	end

	(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *)
	logic mode_ready_src_meta = 1'b0, mode_ready_src = 1'b0;
	always_ff @(posedge clk_avg) begin
		mode_ready_src_meta <= mode_ready;
		mode_ready_src      <= mode_ready_src_meta;
	end

	logic [1:0] source_reset_pipe = 2'b11;
	always_ff @(posedge clk_avg)
		source_reset_pipe <= {source_reset_pipe[0], video_reset || !mode_ready_src};
	wire source_reset = source_reset_pipe[1] || !geometry_valid_src;
	// Sample the combined game and video reset through two render-clock stages.
	// The source path uses mode_ready synchronized back to clk_avg.
	// The DDR arbiter drains accepted transfers before framebuffer clients reset.
	(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *)
	logic [1:0] render_reset_sync = 2'b11;
	logic       render_reset;
	always_ff @(posedge clk_render)
		render_reset_sync <= {render_reset_sync[0], video_reset || !mode_ready || mode_restart_q};
	assign render_reset = render_reset_sync[1];


	wire [11:0] width_src  = geometry_src[23:12];
	wire [11:0] height_src = geometry_src[11:0];
	wire mode_sd = height_src == 12'd480;
	wire mode_low = height_src == 12'd240;
	wire mode_hd = height_src == 12'd1080;

	// Register the geometry controls for the AVG coordinate transform.
	logic [6:0] geom_meta, geom_sync;
	always_ff @(posedge clk_avg) begin
		geom_meta <= {geometry_mode, geometry_orientation, geometry_zoom};
		geom_sync <= geom_meta;
	end

	// At Normal zoom in SD, move Black Widow up two framebuffer rows
	// to keep the copyright clear of the border.
	wire shift_bwidow = mod_bwidow && (geom_sync[1:0] == 2'd0);
	logic [11:0] center_y_src;
	always_comb begin
		case (geom_sync[4:2])
			vfb_control_pkg::ORIENT_NORMAL, vfb_control_pkg::ORIENT_MIRROR_H:
				center_y_src = mode_low ? (shift_bwidow ? 12'd117 : 12'd119) :
				               mode_sd  ? (shift_bwidow ? 12'd235 : 12'd237) :
				               mode_hd  ? 12'd525 : 12'd350;
			vfb_control_pkg::ORIENT_180, vfb_control_pkg::ORIENT_MIRROR_V:
				center_y_src = mode_low ? (shift_bwidow ? 12'd123 : 12'd121) :
				               mode_sd  ? (shift_bwidow ? 12'd245 : 12'd243) :
				               mode_hd  ? 12'd555 : 12'd370;
			default: center_y_src = height_src >> 1;
		endcase
	end

	wire signed [23:0] raster_x, raster_y;
	wire in_bounds;
	black_widow_geometry geometry (
		.source_x(avg_x), .source_y(avg_y),
		.mode_1080p(mode_hd), .mode_480p(mode_sd), .mode_240p(mode_low),
		.center_x(width_src >> 1), .center_y(center_y_src),
		.render_width(width_src), .render_height(height_src),
		.orientation(geom_sync[4:2]), .zoom(geom_sync[1:0]), .geometry_mode(geom_sync[6:5]),
		.raster_x(raster_x), .raster_y(raster_y), .beam_in_bounds(in_bounds)
	);

	logic [10:0] vector_x_q, vector_y_q;
	logic [7:0] vector_z_q;
	logic [3:0] vector_color_q;
	logic vector_is_dot_q, vector_beam_on_q, frame_done_q, tick_q;
	// Hold the entire sample across pause. A blank beam would start a new stroke.
	always_ff @(posedge clk_avg) begin
		tick_q           <= source_tick;
		if (source_tick || source_reset) begin
			vector_x_q       <= raster_x[10:0];
			vector_y_q       <= raster_y[10:0];
			vector_z_q       <= avg_z;
			vector_color_q   <= avg_color;
			vector_is_dot_q  <= avg_is_dot;
			vector_beam_on_q <= !source_reset && avg_sample && in_bounds;
			frame_done_q     <= !source_reset && frame_done;
		end
	end
	wire         progressive_ce_pixel;
	wire  [10:0] h_counter;
	wire  [10:0] v_counter;
	wire         grid_boundary;
	wire         timing_reset = !mode_ready;
	logic        raw_hsync;
	logic        raw_vsync;
	logic        raw_hblank;
	logic        raw_vblank;
	logic [7:0]  progressive_video_r;
	logic [7:0]  progressive_video_g;
	logic [7:0]  progressive_video_b;
	logic        progressive_hsync;
	logic        progressive_vsync;
	logic        progressive_hblank;
	logic        progressive_vblank;

	assign mode_commit = (mode_state == MODE_WAIT_TIMING_WRAP) && !grid_only && frame_wrap;
	assign grid_commit = (mode_state == MODE_WAIT_TIMING_WRAP) && grid_only && grid_boundary;

	vfb_raster_timing raster (
		.clk_render   (clk_render),
		.timing_reset (timing_reset),
		.mode         (mode_q),
		.mode_commit  (mode_commit),
		.grid_commit  (grid_commit),
		.grid_8       (key_pending_q.halo_grid),
		.frame_wrap   (frame_wrap),
		.grid_boundary(grid_boundary),
		.ce_pixel     (progressive_ce_pixel),
		.h_counter    (h_counter),
		.v_counter    (v_counter),
		.raw_hsync    (raw_hsync),
		.raw_vsync    (raw_vsync),
		.raw_hblank   (raw_hblank),
		.raw_vblank   (raw_vblank)
	);

	// Register orientation axis-swap before crossing into vfb_top's OSD synchronizer.
	(* preserve *)
	logic slot_mask_rows_src_q = 1'b0;
	always_ff @(posedge clk_source)
		slot_mask_rows_src_q <= vfb_control_pkg::orientation_swaps_axes(geometry_orientation);

	wire expand = profile_settings.tone == vfb_control_pkg::TONE_BRIGHT;
	vfb_top framebuffer (
		.clk_sys(clk_render),
		.clk_source(clk_avg),
		.source_tick(tick_q),
		.reset(render_reset),
		.source_reset(source_reset),
		.ddr_reset(video_reset),
		.video_timing_reset(timing_reset),

		.X_VECTOR(vector_x_q),
		.Y_VECTOR(vector_y_q),
		.Z_VECTOR(vector_z_q),
		.COLOR(vector_color_q),
		.IS_DOT(vector_is_dot_q),
		.BEAM_ON(vector_beam_on_q),

		.DDRAM_CLK(ddram_clk),
		.DDRAM_BUSY(ddram_busy),
		.DDRAM_BURSTCNT(ddram_burst_count),
		.DDRAM_ADDR(ddram_address),
		.DDRAM_DOUT(ddram_data_out),
		.DDRAM_DOUT_READY(ddram_data_ready),
		.DDRAM_RD(ddram_read),
		.DDRAM_DIN(ddram_data_in),
		.DDRAM_BE(ddram_byte_enable),
		.DDRAM_WE(ddram_write),

		.SDRAM_DQ_IN(sdram_data_in),
		.SDRAM_DQ_OUT(sdram_data_out),
		.SDRAM_DQ_OE(sdram_data_oe),
		.SDRAM_CKE(sdram_cke),
		.SDRAM_nCS(sdram_ncs),
		.SDRAM_nRAS(sdram_nras),
		.SDRAM_nCAS(sdram_ncas),
		.SDRAM_nWE(sdram_nwe),
		.SDRAM_DQM(sdram_dqm),
		.SDRAM_A(sdram_address),
		.SDRAM_BA(sdram_bank),

		.RENDER_WIDTH(fb_width),
		.RENDER_HEIGHT(fb_height),
		.VGA_R(progressive_video_r),
		.VGA_G(progressive_video_g),
		.VGA_B(progressive_video_b),
		.VGA_HS(progressive_hsync),
		.VGA_VS(progressive_vsync),
		.VGA_HBLANK(progressive_hblank),
		.VGA_VBLANK(progressive_vblank),

		.h_cnt(h_counter),
		.v_cnt(v_counter),
		.ce_pix(progressive_ce_pixel),
		.hsync(raw_hsync),
		.vsync(raw_vsync),
		.hblank(raw_hblank),
		.vblank(raw_vblank),

		.FRAME_DONE(frame_done_q),
		.BUFFER_MODE(buffer_mode),
		.DOT_MODE(profile_settings.dot_mode),
		.FIFO_HIGH_WATER_LED(fifo_high_water),
		.osd_intra_frame_phosphor_mode(profile_settings.intra_decay),
		.expand_highlights(expand),
		.flash_level(flash_level),
		.osd_bloom_exp(bloom_exp),
		.osd_bloom_width(profile_settings.bloom_width),
		.osd_bloom_curve(profile_settings.bloom_curve),
		.osd_halo_filter(profile_settings.halo_filter),
		.osd_halo_curve(profile_settings.halo_curve),
		.osd_inter_frame_phosphor_mode(profile_settings.inter_decay),
		.osd_halo_spread(profile_settings.halo_spread),
		.osd_halo_knee(profile_settings.halo_knee),
		.osd_color_space(profile_settings.color_space),
		.osd_presentation_color(profile_settings.color_channels),
		.osd_slot_mask(profile_settings.slot_mask),
		// Use mask columns in landscape and rows when the display axes swap.
		.osd_slot_mask_rows(slot_mask_rows_src_q),
		.full_bypass_active(active_bypass_q),
		.halo_grid_8(key_active_q.halo_grid),
		.output_120hz(is_120hz),
		.raw_path_vblank(raw_path_vblank),
		.processed_path_vblank(processed_path_vblank)
	);

	// Delay mode_commit one render clock so the interlacer sees the new mode_q.
	// In 480i the first progressive pixel enable after a bypass commit
	// updates the output register two or three render clocks later.
	// Hold the interlacer in reset through that edge so it samples the new path.
	localparam logic [1:0] INTERLACER_PATH_RESTART_CYCLES = 2'd3;
	logic [1:0]            interlacer_restart_count       = 2'd0;
	logic                  interlacer_mode_commit_q       = 1'b0;
	always_ff @(posedge clk_render) begin
		if (init_reset_render || timing_reset)
			interlacer_mode_commit_q <= 1'b0;
		else
			interlacer_mode_commit_q <= mode_commit;
	end

	always_ff @(posedge clk_render) begin
		if (init_reset_render || timing_reset || !is_interlaced)
			interlacer_restart_count <= 2'd0;
		else if (profile_path_commit)
			interlacer_restart_count <= INTERLACER_PATH_RESTART_CYCLES;
		else if (interlacer_restart_count != 2'd0)
			interlacer_restart_count <= interlacer_restart_count - 1'd1;
	end

	vfb_interlacer interlacer (
		.clk_sys(clk_render),
		.reset(timing_reset || interlacer_mode_commit_q || mode_restart_q ||
		       !is_interlaced ||
		       (interlacer_restart_count != 2'd0)),
		.enable(is_interlaced),
		.vertical_offset(crt_vertical_offset),
		.horizontal_offset(mode_q.crt_horizontal_offset),
		.ce_pix_in(progressive_ce_pixel),
		.r_in(progressive_video_r),
		.g_in(progressive_video_g),
		.b_in(progressive_video_b),
		.hsync_in(progressive_hsync),
		.vsync_in(progressive_vsync),
		.hblank_in(progressive_hblank),
		.vblank_in(progressive_vblank),
		.ce_pix_out(ce_pixel),
		.r_out(video_r),
		.g_out(video_g),
		.b_out(video_b),
		.hsync_out(hsync),
		.vsync_out(vsync),
		.hblank_out(hblank),
		.vblank_out(vblank),
		.field_out(field)
	);

	atari_viewport viewport (
		.clk_render   (clk_render),
		.restart      (timing_reset || mode_restart_q),
		.ce_pixel     (ce_pixel),
		.direct_video (direct_video),
		.is_interlaced(is_interlaced),
		.disp_width   (stable_width),
		.disp_height  (stable_height),
		.fb_width     (fb_width),
		.fb_height    (fb_height),
		.aspect_ratio (control_stable.aspect_ratio),
		.hblank       (hblank),
		.vblank       (vblank),
		.video_de     (video_de),
		.video_arx    (video_arx),
		.video_ary    (video_ary)
	);

	always_comb mode_supports_120hz = mode_ready && height_supports_120hz;

endmodule

`default_nettype wire

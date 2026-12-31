// ============================================================================
// CRT profile shortcuts, custom slots, video override and MiSTer status replies.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

module atari_profile_control #(
	parameter logic [28:0] DEBOUNCE_CYCLES = 29'd37_500_000,
	parameter logic [28:0] REVERT_CYCLES   = 29'd500_000_000,
	parameter logic [27:0] RESCUE_CYCLES   = 28'd150_000_000
) (
	input  wire           clk_sys,
	input  wire           reset,
	input  wire           commit, echo, clear_settings,
	input  wire  [127:0]  stored, incoming,
	input  wire           main_ready,
	input  wire           settings_ready,
	input  wire  [1:0]    video_resolution,
	input  wire  [1:0]    auto_resolution,
	input  wire           auto_height_valid,
	input  wire           video_freeze,
	input  wire           video_supports_120hz,
	input  wire           osd_open,
	input  wire           rescue_combo,
	input  wire           rescue_480p_combo,
	input  wire  [10:0]   ps2_key,

	output vfb_control_pkg::vfb_profile_settings_t custom_1_settings,
	output vfb_control_pkg::vfb_profile_settings_t custom_2_settings,
	output vfb_control_pkg::vfb_profile_settings_t resolved_settings =
		atari_config_pkg::fixed_profile(atari_config_pkg::PROFILE_TYPICAL,
	                                        atari_config_pkg::RES_480P),

	output wire  [2:0]    profile,
	output wire  [2:0]    video_override,
	output wire           applied_120hz,
	output wire           display_timeout,
	output wire           video_resized,
	output logic          display_retry_toggle = 1'b0,
	output logic [127:0]  status,
	output wire           reply_pending, custom_editable,
	output logic [15:0]   menu_mask,
	output logic          info_req             = 1'b0,
	output logic [7:0]    info                 = 8'd0
);
	import vfb_control_pkg::*;
	import atari_config_pkg::*;

	function automatic vfb_profile_settings_t read_custom(
		input logic [127:0] cfg,
		input logic         slot
	);
		read_custom = slot ? cfg[CUSTOM2_LSB +: PROFILE_BITS] : cfg[CUSTOM1_LSB +: PROFILE_BITS];
	endfunction

	function automatic logic [127:0] write_custom(
		input logic [127:0] cfg, input logic slot, input vfb_profile_settings_t value);
		write_custom = cfg;
		if (slot) write_custom[CUSTOM2_LSB +: PROFILE_BITS] = value;
		else      write_custom[CUSTOM1_LSB +: PROFILE_BITS] = value;
	endfunction

	function automatic logic [2:0] sanitize_override(input logic [2:0] sel);
		sanitize_override = (sel <= VIDEO_OVR_1080P) ? sel : VIDEO_OVR_AUTO;
	endfunction

	function automatic logic [1:0] override_resolution(input logic [2:0] sel);
		case (sel)
			VIDEO_OVR_240P: override_resolution = RES_240P;
			VIDEO_OVR_480I,
			VIDEO_OVR_480P: override_resolution = RES_480P;
			VIDEO_OVR_720P: override_resolution = RES_720P;
			default:        override_resolution = RES_1080P;
		endcase
	endfunction

	// Capture resolved_settings and seed the Custom slots only after two matching mode samples.
	localparam logic [5:0] MODE_INIT   = {1'b0, RES_480P, 1'b1, RES_480P};
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic [5:0]            mode_meta   = MODE_INIT,
	                       mode_sync   = MODE_INIT;
	logic [5:0]            mode_sync_d = MODE_INIT;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	logic                  rate_meta   = 1'b0,
	                       rate_sync   = 1'b0;
	always_ff @(posedge clk_sys) begin
		mode_meta   <= {auto_height_valid, auto_resolution, video_freeze, video_resolution};
		mode_sync   <= mode_meta;
		mode_sync_d <= mode_sync;
		rate_meta   <= video_supports_120hz;
		rate_sync   <= rate_meta;
	end

	wire       auto_valid,  mode_freeze;
	wire [1:0] auto_preset, mode_resolution;
	assign {auto_valid, auto_preset, mode_freeze, mode_resolution} = mode_sync;

	// The first settled raster sets the baseline. Both 480 formats share one size.
	wire        mode_settled = !mode_freeze && mode_sync == mode_sync_d;
	logic [1:0] last_resolution = 2'd0;
	logic       have_resolution = 1'b0;
	assign video_resized = mode_settled && have_resolution && mode_resolution != last_resolution;

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			have_resolution <= 1'b0;
		end else if (mode_settled) begin
			last_resolution <= mode_resolution;
			have_resolution <= 1'b1;
		end
	end

	localparam logic [28:0] DEBOUNCE_LAST = (DEBOUNCE_CYCLES <= 29'd1) ?
	                                        29'd0 : (DEBOUNCE_CYCLES - 29'd1);
	localparam logic [28:0] REVERT_LAST   = (REVERT_CYCLES <= 29'd1) ?
	                                        29'd0 : (REVERT_CYCLES - 29'd1);
	localparam logic [27:0] RESCUE_LAST   = (RESCUE_CYCLES <= 28'd1) ?
	                                        28'd0 : (RESCUE_CYCLES - 28'd1);

	typedef enum logic [1:0] {
		OVR_IDLE,
		OVR_DEBOUNCE,
		OVR_CONFIRM,
		OVR_REVERT_WAIT
	} ovr_state_t;

	typedef enum logic [1:0] {
		HOLD_ARMED,
		HOLD_STAGE1,
		HOLD_DONE
	} hold_stage_t;

	// Keep resolution and the 120 Hz request in one preview and one status reply.
	localparam logic [3:0] AUTO_MODE        = {1'b0, VIDEO_OVR_AUTO};
	localparam logic [3:0] RESCUE_480I_MODE = {1'b0, VIDEO_OVR_480I};
	localparam logic [3:0] RESCUE_240P_MODE = {1'b0, VIDEO_OVR_240P};
	localparam logic [3:0] RESCUE_480P_MODE = {1'b0, VIDEO_OVR_480P};

	logic        boot_ovr_settled_q = 1'b0;
	ovr_state_t  ovr_state_q        = OVR_IDLE;
	logic [3:0]  anchor_ovr_q       = AUTO_MODE;
	logic [3:0]  applied_ovr_q      = AUTO_MODE;
	logic [3:0]  seen_ovr_q         = AUTO_MODE;
	logic [28:0] override_cnt_q     =  29'd0;
	logic [2:0]  frozen_crt_q       = 3'b000;
	hold_stage_t hold_stage_q       = HOLD_ARMED;
	logic [1:0]  hold_mode_q        =  2'd0;
	logic [27:0] hold_cnt_q         = 28'd0;
	logic        f3_down_q          =  1'b0;
	logic        f4_down_q          =  1'b0;
	logic        f5_down_q          =  1'b0;

	// The rescue hold timer can start while the core waits for the display size.
	// Both timers use the same interval and count independently.
	logic  [27:0] acquire_cnt_q   = 28'd0;
	wire          acquiring       = main_ready && !reset && !auto_valid;
	assign        display_timeout = acquiring && acquire_cnt_q >= RESCUE_LAST;

	always_ff @(posedge clk_sys) begin
		if (!acquiring)            acquire_cnt_q <= 28'd0;
		else if (!display_timeout) acquire_cnt_q <= acquire_cnt_q + 1'd1;
	end

	wire [2:0] raw_crt_mask = {mode_resolution < RES_720P  && !mode_freeze,
	                           mode_resolution == RES_240P && !mode_freeze,
	                           mode_resolution == RES_480P && !mode_freeze};
	wire [3:0] stored_ovr   = {stored[ST_120HZ], sanitize_override(stored[VIDEO_OVERRIDE_LSB +: 3])};
	wire [3:0] override_setting;
	wire [3:0] menu_ovr     = {override_setting[3], sanitize_override(override_setting[2:0])};
	wire       keep_pulse   = commit && !echo && incoming[ST_VIDEO_KEEP];

	assign video_override = applied_ovr_q[2:0];
	assign applied_120hz  = applied_ovr_q[3];

	wire       can_reply_ovr   = main_ready && !reset && !stored[ST_GAME_RESET];
	wire       can_reply       = settings_ready && !reset && !stored[ST_MAIN_RESET] &&
	                             !stored[ST_GAME_RESET];
	wire       override_active = (video_override >= VIDEO_OVR_240P) &&
	                             (video_override <= VIDEO_OVR_1080P);
	// Wait for the committed mode's preset table so cold boot and Reset settings never seed stale
	// resolution profiles while atari_video is still switching.
	wire       table_ready     = boot_ovr_settled_q &&
	                             (override_active ?
	                              (mode_resolution == override_resolution(video_override)) :
	                              (auto_valid && mode_resolution == auto_preset));
	wire       seed_ready      = can_reply && !commit && mode_settled && table_ready;

	vfb_profile_settings_t custom1_status, custom2_status, custom1_default, custom2_default;
	vfb_profile_settings_t selected_settings;
	wire   [1:0]           slot_valid;
	wire                   initialized = &slot_valid;
	wire   [2:0]           selected_profile;
	wire                   custom_selected = profile == PROFILE_CUSTOM1 ||
	                                         profile == PROFILE_CUSTOM2;
	wire   [3:0]           pending;
	assign                 profile         = selected_profile == 3'd7 ? PROFILE_TYPICAL
	                                                                  : selected_profile;
	assign                 custom1_default = fixed_profile(PROFILE_TYPICAL, mode_resolution);
	assign                 custom2_default = fixed_profile(PROFILE_OVERDRIVEN,
	                                                       mode_resolution);

	always_comb begin
		custom_1_settings = custom1_status;
		custom_2_settings = custom2_status;
		// Use default presets until the custom slots are initialized.
		if (!slot_valid[0]) custom_1_settings = custom1_default;
		if (!slot_valid[1]) custom_2_settings = custom2_default;
		case (profile)
			PROFILE_CUSTOM1: selected_settings = custom_1_settings;
			PROFILE_CUSTOM2: selected_settings = custom_2_settings;
			default:         selected_settings = fixed_profile(profile, mode_resolution);
		endcase
	end

	// Effects Bypass selects the unfiltered framebuffer output in vfb_top.
	// Tone Mapping, Dot Scale and both decay controls affect that image
	// because they act before or during framebuffer readout.
	always_ff @(posedge clk_sys) begin
		if (reset) resolved_settings <= fixed_profile(PROFILE_TYPICAL, RES_480P);
		else if (mode_sync == mode_sync_d) resolved_settings <= selected_settings;
	end

	function automatic logic [2:0] cycle_profile(input logic [2:0] current, input logic next);
		if (next) cycle_profile = current == PROFILE_TOUCH ? PROFILE_TYPICAL : current + 3'd1;
		else      cycle_profile = current == PROFILE_TYPICAL ? PROFILE_TOUCH : current - 3'd1;
	endfunction

	logic       key_toggle_q      = 1'b0;
	logic [1:0] profile_keys_down =    0,
	            copy_keys_down    =    0;
	wire        key_event         = ps2_key[10] != key_toggle_q;
	// Minus (PS/2 Set 2 code 4E) selects the previous profile. Equals (55) selects the next.
	// Hold F3 or the 15 kHz combo for 3 s for 480i or 6 s for 240p.
	// Hold F5 or the 31 kHz combo for 3 s for 480p60. Hold F4 for 3 s to read the display size.
	// F6/F7 copy the current profile to Custom 1/2.
	wire        profile_prev_key = ps2_key[7:0] == 8'h4e;
	wire        profile_next_key = ps2_key[7:0] == 8'h55;
	wire        rescue_f3_key    = ps2_key[7:0] == 8'h04;
	wire        retry_f4_key     = ps2_key[7:0] == 8'h0c;
	wire        rescue_f5_key    = ps2_key[7:0] == 8'h03;
	wire        key_press        = key_event && ps2_key[9] && !ps2_key[8] && !osd_open && can_reply;
	wire        profile_press    = key_press &&
	                               ((profile_prev_key && !profile_keys_down[0]) ||
	                                (profile_next_key && !profile_keys_down[1]));
	wire        copy_f6_key      = ps2_key[7:0] == 8'h0b;
	wire        copy_f7_key      = ps2_key[7:0] == 8'h83;
	// Require a new copy-key press once the source preset is ready.
	wire       copy_ready = seed_ready || (can_reply && initialized && custom_selected);
	wire [1:0] copy_to    = {2{key_press && copy_ready}} &
	                        {copy_f7_key, copy_f6_key} & ~copy_keys_down &
	                        {profile != PROFILE_CUSTOM2, profile != PROFILE_CUSTOM1};
	wire       copy_press = |copy_to;

	always_ff @(posedge clk_sys) begin
		key_toggle_q <= ps2_key[10];
		// Prevent stale held-key state after closing the OSD.
		if (osd_open) begin
			profile_keys_down <= 0;
			copy_keys_down    <= 0;
		end else if (key_event && !ps2_key[8]) begin
			if (profile_prev_key) profile_keys_down[0] <= ps2_key[9];
			if (profile_next_key) profile_keys_down[1] <= ps2_key[9];
			if (copy_f6_key)      copy_keys_down[0]    <= ps2_key[9];
			if (copy_f7_key)      copy_keys_down[1]    <= ps2_key[9];
		end
		if (reset || osd_open)
			f3_down_q <= 1'b0;
		else if (key_event && !ps2_key[8] && rescue_f3_key)
			f3_down_q <= ps2_key[9];
		if (reset || osd_open)
			f4_down_q <= 1'b0;
		else if (key_event && !ps2_key[8] && retry_f4_key)
			f4_down_q <= ps2_key[9];
		if (reset || osd_open || clear_settings)
			f5_down_q <= 1'b0;
		else if (key_event && !ps2_key[8] && rescue_f5_key)
			f5_down_q <= ps2_key[9];
	end

	wire       hold_enabled       = boot_ovr_settled_q && !osd_open;
	wire       rescue_held        = hold_enabled && (rescue_combo || f3_down_q);
	wire       rescue_480p_held   = hold_enabled && (rescue_480p_combo || f5_down_q);
	wire       retry_held         = hold_enabled && can_reply && f4_down_q;
	wire [1:0] hold_req           = rescue_held ? 2'd1 : rescue_480p_held ? 2'd3 :
	                                retry_held ? 2'd2 : 2'd0;
	wire       hold_same          = (hold_mode_q == 2'd0) || (hold_req == hold_mode_q);
	wire       hold_step          = (hold_req != 2'd0) && hold_same &&
	                                (hold_stage_q != HOLD_DONE) && (hold_cnt_q >= RESCUE_LAST);
	wire       rescue_480i_fire   = hold_step && (hold_req == 2'd1) && (hold_stage_q == HOLD_ARMED);
	wire       rescue_240p_fire   = hold_step && (hold_req == 2'd1) &&
	                                (hold_stage_q == HOLD_STAGE1);
	wire       rescue_480p_fire   = hold_step && (hold_req == 2'd3) && (hold_stage_q == HOLD_ARMED);
	wire       rescue_trigger     = rescue_480i_fire || rescue_240p_fire || rescue_480p_fire;
	wire [3:0] rescue_target_mode = rescue_480p_fire ? RESCUE_480P_MODE :
	                                rescue_240p_fire ? RESCUE_240P_MODE : RESCUE_480I_MODE;
	wire       retry_trigger      = hold_step && (hold_req == 2'd2) && (hold_stage_q == HOLD_ARMED);

	// Hold the toggle polarity across resets and settings clears. Each change requests a new capture.
	always_ff @(posedge clk_sys) begin
		if (!reset && !clear_settings && retry_trigger)
			display_retry_toggle <= !display_retry_toggle;
	end

	wire       confirm_timeout  =
	    (ovr_state_q == OVR_CONFIRM)
	    && !keep_pulse
	    && (menu_ovr != anchor_ovr_q)
	    && (menu_ovr == seen_ovr_q)
	    && (override_cnt_q >= REVERT_LAST);
	wire       auto_revert_fire = boot_ovr_settled_q && !reset && !clear_settings &&
	                              !rescue_trigger && confirm_timeout;
	wire       revert_set       = boot_ovr_settled_q && !reset && !clear_settings &&
	                              (confirm_timeout || rescue_trigger);
	// Apply the preview and send any rate correction to Main on the same clock.
	wire       idle_edit     = ovr_state_q == OVR_IDLE && menu_ovr != anchor_ovr_q;
	wire       confirm_edit  = ovr_state_q == OVR_CONFIRM && menu_ovr != seen_ovr_q;
	wire       at_anchor     = menu_ovr == anchor_ovr_q && applied_ovr_q == anchor_ovr_q;
	wire       preview_due   = (DEBOUNCE_CYCLES == 29'd0) ?
	                           (idle_edit || confirm_edit) :
	                           (ovr_state_q == OVR_DEBOUNCE &&
	                            !at_anchor &&
	                            menu_ovr == seen_ovr_q &&
	                            override_cnt_q >= DEBOUNCE_LAST);
	wire       apply_preview = boot_ovr_settled_q && !reset && !clear_settings && !rescue_trigger &&
	                           !commit && preview_due;
	wire       mode_changed  = menu_ovr[2:0] != applied_ovr_q[2:0];
	wire [3:0] preview_ovr   = {menu_ovr[3] && !mode_changed, menu_ovr[2:0]};
	wire       clear_120hz   = apply_preview && mode_changed && menu_ovr[3];

	// A new resolution starts with 120 Hz off. Timeout restores the last confirmed pair.
	// A rescue sets the mode restored if the next preview times out.
	always_ff @(posedge clk_sys) begin
		if (reset) begin
			boot_ovr_settled_q <= 1'b0;
			ovr_state_q        <= OVR_IDLE;
			anchor_ovr_q       <= AUTO_MODE;
			applied_ovr_q      <= AUTO_MODE;
			seen_ovr_q         <= AUTO_MODE;
			override_cnt_q     <=  29'd0;
			frozen_crt_q       <= 3'b000;
			hold_stage_q       <= HOLD_ARMED;
			hold_mode_q        <=  2'd0;
			hold_cnt_q         <= 28'd0;
		end else if (clear_settings) begin
			ovr_state_q    <= OVR_IDLE;
			anchor_ovr_q   <= AUTO_MODE;
			applied_ovr_q  <= AUTO_MODE;
			seen_ovr_q     <= AUTO_MODE;
			override_cnt_q <=  29'd0;
			frozen_crt_q   <= 3'b000;
			hold_stage_q   <= HOLD_ARMED;
			hold_mode_q    <=  2'd0;
			hold_cnt_q     <= 28'd0;
		end else if (!boot_ovr_settled_q) begin
			if (main_ready && !commit) begin
				boot_ovr_settled_q <= 1'b1;
				anchor_ovr_q       <= stored_ovr;
				applied_ovr_q      <= stored_ovr;
				seen_ovr_q         <= stored_ovr;
			end
		end else begin
			if (hold_req == 2'd0 || !hold_same) begin
				hold_mode_q  <= hold_req;
				hold_cnt_q   <= 28'd0;
				hold_stage_q <= HOLD_ARMED;
			end else begin
				hold_mode_q <= hold_req;
				if (hold_stage_q != HOLD_DONE) begin
					if (hold_cnt_q >= RESCUE_LAST) begin
						hold_cnt_q   <= 28'd0;
						hold_stage_q <= rescue_480i_fire ? HOLD_STAGE1 : HOLD_DONE;
					end else begin
						hold_cnt_q <= hold_cnt_q + 28'd1;
					end
				end
			end

			if (ovr_state_q == OVR_IDLE && !rescue_trigger && mode_settled)
				frozen_crt_q <= raw_crt_mask;

			if (rescue_trigger) begin
				anchor_ovr_q   <= rescue_target_mode;
				applied_ovr_q  <= rescue_target_mode;
				seen_ovr_q     <= rescue_target_mode;
				override_cnt_q <= 29'd0;
				ovr_state_q    <= OVR_REVERT_WAIT;
			end else if (apply_preview) begin
				applied_ovr_q  <= preview_ovr;
				seen_ovr_q     <= preview_ovr;
				override_cnt_q <= 29'd0;
				ovr_state_q    <= (preview_ovr == anchor_ovr_q) ? OVR_IDLE : OVR_CONFIRM;
			end else begin
				case (ovr_state_q)
					OVR_IDLE: begin
						override_cnt_q <= 29'd0;
						seen_ovr_q     <= menu_ovr;
						if (idle_edit && DEBOUNCE_CYCLES != 29'd0) ovr_state_q <= OVR_DEBOUNCE;
					end

					OVR_DEBOUNCE: begin
						if (at_anchor) begin
							seen_ovr_q     <= anchor_ovr_q;
							override_cnt_q <= 29'd0;
							ovr_state_q    <= OVR_IDLE;
						end else if (menu_ovr != seen_ovr_q) begin
							seen_ovr_q     <= menu_ovr;
							override_cnt_q <= 29'd0;
						end else if (override_cnt_q < DEBOUNCE_LAST) begin
							override_cnt_q <= override_cnt_q + 29'd1;
						end
					end

					OVR_CONFIRM: begin
						if (keep_pulse) begin
							anchor_ovr_q   <= applied_ovr_q;
							seen_ovr_q     <= applied_ovr_q;
							override_cnt_q <= 29'd0;
							ovr_state_q    <= OVR_IDLE;
						end else if (confirm_edit) begin
							override_cnt_q <= 29'd0;
							if (DEBOUNCE_CYCLES != 29'd0) begin
								seen_ovr_q  <= menu_ovr;
								ovr_state_q <= OVR_DEBOUNCE;
							end
						end else if (override_cnt_q >= REVERT_LAST) begin
							applied_ovr_q  <= anchor_ovr_q;
							override_cnt_q <= 29'd0;
							ovr_state_q    <= OVR_REVERT_WAIT;
						end else begin
							override_cnt_q <= override_cnt_q + 29'd1;
						end
					end

					default: begin // OVR_REVERT_WAIT
						override_cnt_q <= 29'd0;
						if (!pending[3]) begin
							seen_ovr_q  <= menu_ovr;
							ovr_state_q <= OVR_IDLE;
						end
					end
				endcase
			end
		end
	end

	wire seed = seed_ready && !initialized;
	atari_settings_field #(3) profile_edit (
		.clk_sys       (clk_sys),
		.commit        (commit),
		.echo          (echo),
		.clear_settings(clear_settings),
		.set           (profile_press),
		.target        (cycle_profile(profile, profile_next_key)),
		.old_value     (stored[PROFILE_LSB +: 3]),
		.new_value     (incoming[PROFILE_LSB +: 3]),
		.value         (selected_profile),
		.pending       (pending[0])
	);

	atari_settings_field #(1 + PROFILE_BITS) custom1_edit (
		.clk_sys       (clk_sys),
		.commit        (commit),
		.echo          (echo),
		.clear_settings(clear_settings),
		.set           (seed || copy_to[0]),
		.target        ({1'b1, copy_to[0] ? selected_settings : custom1_default}),
		.old_value     ({stored[CUSTOM_INIT_BIT], read_custom(stored, 1'b0)}),
		.new_value     ({incoming[CUSTOM_INIT_BIT], read_custom(incoming, 1'b0)}),
		.value         ({slot_valid[0], custom1_status}),
		.pending       (pending[1])
	);

	atari_settings_field #(1 + PROFILE_BITS) custom2_edit (
		.clk_sys       (clk_sys),
		.commit        (commit),
		.echo          (echo),
		.clear_settings(clear_settings),
		.set           (seed || copy_to[1]),
		.target        ({1'b1, copy_to[1] ? selected_settings : custom2_default}),
		.old_value     ({stored[CUSTOM_INIT_BIT], read_custom(stored, 1'b1)}),
		.new_value     ({incoming[CUSTOM_INIT_BIT], read_custom(incoming, 1'b1)}),
		.value         ({slot_valid[1], custom2_status}),
		.pending       (pending[2])
	);
	wire       override_edit_set    = revert_set || clear_120hz;
	wire [3:0] override_edit_target = rescue_trigger ? rescue_target_mode :
	                                  clear_120hz ? preview_ovr : anchor_ovr_q;
	atari_settings_field #(4) override_edit (
		.clk_sys       (clk_sys),
		.commit        (commit),
		.echo          (echo),
		.clear_settings(clear_settings || reset),
		.set           (override_edit_set),
		.target        (override_edit_target),
		.old_value     ({stored[ST_120HZ], stored[VIDEO_OVERRIDE_LSB +: 3]}),
		.new_value     ({incoming[ST_120HZ], incoming[VIDEO_OVERRIDE_LSB +: 3]}),
		.value         (override_setting),
		.pending       (pending[3])
	);
	always_comb begin
		status                             = write_custom(write_custom(stored, 1'b0,
		                                                               custom1_status),
		                                                  1'b1, custom2_status);
		status[PROFILE_LSB +: 3]           = profile;
		status[CUSTOM_INIT_BIT]            = initialized;
		status[ST_VIDEO_KEEP]              = 1'b0;
		status[VIDEO_OVERRIDE_LSB +: 3]    = override_setting[2:0];
		status[ST_120HZ]                   = override_setting[3];
	end
	assign reply_pending   = can_reply_ovr && (|pending);
	assign custom_editable = can_reply && stored[CUSTOM_INIT_BIT];
	// Keep the last stable CRT controls visible during timing changes and override previews.
	wire [2:0] crt_menu_mask = (ovr_state_q != OVR_IDLE || mode_freeze) ? frozen_crt_q
	                                                                    : raw_crt_mask;
	always_comb begin
		menu_mask                        = '0;
		menu_mask[MASK_SUPPORTS_120HZ]   = rate_sync;
		menu_mask[MASK_ACTIVE_480]       = crt_menu_mask[0];
		menu_mask[MASK_CRT_240]          = crt_menu_mask[1];
		menu_mask[MASK_BLOOM_OFF]        = custom_selected &&
		                                   selected_settings.bloom_width == BLOOM_OFF;
		menu_mask[MASK_HALO_OFF]         = custom_selected &&
		                                   selected_settings.halo_filter == HALO_OFF;
		menu_mask[MASK_BYPASS]           = stored[ST_BYPASS];
		menu_mask[MASK_PROFILE_LSB +: 3] = profile;
		menu_mask[MASK_CUSTOM]           = custom_editable && custom_selected;
		menu_mask[MASK_ACTIVE_SD]        = crt_menu_mask[2];
		// Hold the mask high through OVR_REVERT_WAIT so Main redraws P4 after echoing the revert.
		menu_mask[MASK_OVERRIDE_PENDING] = (ovr_state_q == OVR_CONFIRM) ||
		                                   (ovr_state_q == OVR_REVERT_WAIT) || pending[3];
	end

	// Message codes follow the order of the info strings in CONF_STR, starting at one.
	localparam logic [3:0] INFO_COPY_1          =  4'd8,
	                       INFO_COPY_2          =  4'd9,
	                       INFO_OVR_REVERT      = 4'd10,
	                       INFO_OVR_RESCUE_480I = 4'd11,
	                       INFO_OVR_RESCUE_240P = 4'd12,
	                       INFO_REACQUIRE       = 4'd13,
	                       INFO_OVR_RESCUE_480P = 4'd14;

	logic       info_pending = 1'b0;
	logic [3:0] info_code_q  = 4'd0;
	always_ff @(posedge clk_sys) begin
		info_req <= 1'b0;
		if (reset || osd_open || clear_settings) info_pending <= 1'b0;
		else if (rescue_trigger) begin
			info_pending <= 1'b1;
			info_code_q  <= rescue_480p_fire ? INFO_OVR_RESCUE_480P :
			                rescue_240p_fire ? INFO_OVR_RESCUE_240P : INFO_OVR_RESCUE_480I;
		end else if (auto_revert_fire) begin
			info_pending <= 1'b1;
			info_code_q  <= INFO_OVR_REVERT;
		end else if (retry_trigger) begin
			info_pending <= 1'b1;
			info_code_q  <= INFO_REACQUIRE;
		end else if (copy_press) begin
			info_pending <= 1'b1;
			info_code_q  <= copy_to[1] ? INFO_COPY_2 : INFO_COPY_1;
		end else if (profile_press) begin
			info_pending <= 1'b1;
			info_code_q  <= 4'd1 + {1'b0, cycle_profile(profile, profile_next_key)};
		end else if (info_pending && !(|pending) && !seed) begin
			info_pending <= 1'b0;
			info_req     <= 1'b1;
			info         <= {4'd0, info_code_q};
		end
	end
endmodule

// MiSTer Main reprograms the FPGA on each MRA launch, even for a shared RBF.
// Keep a local edit visible across game resets until Main accepts it, replaces it
// or clears settings. A new edit takes priority over an acknowledgement on the same clock.
module atari_settings_field #(parameter WIDTH = 1) (
	input  wire              clk_sys, commit, echo, clear_settings, set,
	input  wire  [WIDTH-1:0] target, old_value, new_value,
	output wire  [WIDTH-1:0] value,
	output logic             pending = 0
);
	logic  [WIDTH-1:0] wanted;
	assign             value = pending ? wanted : old_value;
	always_ff @(posedge clk_sys) begin
		if (clear_settings) pending <= 0;
		else if (set) begin
			wanted  <= target;
			pending <= pending || target != (commit ? new_value : old_value);
		end else if (commit && ((new_value == wanted) || (!echo && new_value != old_value)))
			pending <= 0;
	end
endmodule

`default_nettype wire

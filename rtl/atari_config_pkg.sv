// ============================================================================
// Atari vector status fields, menu masks and fixed CRT profiles.
// Copyright (C) 2026 Videodr0me
// SPDX-License-Identifier: GPL-3.0-or-later
// ============================================================================

`default_nettype none

package atari_config_pkg;
	import vfb_control_pkg::vfb_profile_settings_t;

	localparam int ST_MAIN_RESET = 0;
	localparam int ST_CLEAR_NVRAM = 1, ST_CONFIRM_CLEAR = 2;
	localparam int ST_OSD_PAUSE = 5, ST_DIM = 6, ST_GAME_RESET = 7;
	localparam int ST_AUTOSAVE_OFF = 3, ST_SAVE = 4, ST_P2 = 8;
	localparam int ST_AUDIO_FILTER_OFF = 10;
	localparam int ST_BYPASS = 11, PROFILE_LSB = 12, CUSTOM_INIT_BIT = 15;
	localparam int CUSTOM1_LSB = 16, CUSTOM2_LSB = 80;
	localparam int PROFILE_BITS = $bits(vfb_profile_settings_t);
	localparam int ST_120HZ = 56;
	localparam int CRT_VERTICAL_LSB = 57, CRT_HORIZONTAL_LSB = 60;
	localparam int ZOOM_LSB = 63, ST_GEOMETRIC = 65;
	localparam int ORIENTATION_LSB = 75, ASPECT_LSB = 78;
	localparam int ST_VIDEO_KEEP = 116, VIDEO_OVERRIDE_LSB = 117;
	localparam int BLOOM_EXP_LSB = 122, BUFFER_MODE_LSB = 126;

	localparam int MASK_SUPPORTS_120HZ   =  0;
	localparam int MASK_CONFIRM_CLEAR    =  1;
	localparam int MASK_LUNAR_BATTLE     =  2;
	localparam int MASK_ACTIVE_480       =  3;
	localparam int MASK_CRT_240          =  4;
	localparam int MASK_BLOOM_OFF        =  5;
	localparam int MASK_HALO_OFF         =  6;
	localparam int MASK_BYPASS           =  7;
	localparam int MASK_PROFILE_LSB      =  9;
	localparam int MASK_CUSTOM           = 12;
	localparam int MASK_ACTIVE_SD        = 13;
	localparam int MASK_GAME          = 14;
	localparam int MASK_OVERRIDE_PENDING = 15;

	localparam logic [1:0] GEOM_EQUAL        = 2'b00;
	localparam logic [1:0] GEOM_BLACK_WIDOW  = 2'b01;
	localparam logic [1:0] GEOM_GRAVITAR     = 2'b10;
	localparam logic [1:0] GEOM_LUNAR_BATTLE = 2'b11;

	localparam logic [1:0] RES_240P  = 2'd0;
	localparam logic [1:0] RES_480P  = 2'd1;
	localparam logic [1:0] RES_720P  = 2'd2;
	localparam logic [1:0] RES_1080P = 2'd3;

	// Encodings 6 and 7 are reserved and treated as VIDEO_OVR_AUTO.
	localparam logic [2:0] VIDEO_OVR_AUTO  = 3'd0;
	localparam logic [2:0] VIDEO_OVR_240P  = 3'd1;
	localparam logic [2:0] VIDEO_OVR_480I  = 3'd2;
	localparam logic [2:0] VIDEO_OVR_480P  = 3'd3;
	localparam logic [2:0] VIDEO_OVR_720P  = 3'd4;
	localparam logic [2:0] VIDEO_OVR_1080P = 3'd5;

	localparam logic [2:0] PROFILE_TOUCH       = 3'd6;
	localparam logic [2:0] PROFILE_TYPICAL     = 3'd0;
	localparam logic [2:0] PROFILE_OVERDRIVEN  = 3'd1;
	localparam logic [2:0] PROFILE_NEON        = 3'd2;
	localparam logic [2:0] PROFILE_SIGNATURE   = 3'd3;
	localparam logic [2:0] PROFILE_CUSTOM1     = 3'd4;
	localparam logic [2:0] PROFILE_CUSTOM2     = 3'd5;

	// Keep every Custom choice in scope for preset editing, including values unused by the current presets.
	import vfb_control_pkg::DOT_1X, vfb_control_pkg::DOT_15X, vfb_control_pkg::DOT_2X,
	       vfb_control_pkg::DOT_25X, vfb_control_pkg::DOT_3X, vfb_control_pkg::DOT_4X,
	       vfb_control_pkg::DOT_5X;
	import vfb_control_pkg::TONE_LINEAR1, vfb_control_pkg::TONE_LINEAR2,
	       vfb_control_pkg::TONE_BRIGHT, vfb_control_pkg::TONE_OFF;
	import vfb_control_pkg::BLOOM_OFF, vfb_control_pkg::BLOOM_THIN, vfb_control_pkg::BLOOM_TIGHT,
	       vfb_control_pkg::BLOOM_SOFT, vfb_control_pkg::BLOOM_NORMAL, vfb_control_pkg::BLOOM_BROAD,
	       vfb_control_pkg::BLOOM_WIDE_M, vfb_control_pkg::BLOOM_WIDE;

	// Bloom and Halo share the same curve values.
	import vfb_control_pkg::CURVE_MINIMAL, vfb_control_pkg::CURVE_MIN_PLUS, vfb_control_pkg::CURVE_MILD,
	       vfb_control_pkg::CURVE_MILD_P, vfb_control_pkg::CURVE_MODERATE, vfb_control_pkg::CURVE_MOD_PLUS,
	       vfb_control_pkg::CURVE_STRONG_M, vfb_control_pkg::CURVE_STRONG;

	import vfb_control_pkg::HALO_OFF, vfb_control_pkg::HALO_025X, vfb_control_pkg::HALO_033X,
	       vfb_control_pkg::HALO_050X, vfb_control_pkg::HALO_075X, vfb_control_pkg::HALO_100X,
	       vfb_control_pkg::HALO_125X, vfb_control_pkg::HALO_150X;
	import vfb_control_pkg::SPREAD_ORIGINAL, vfb_control_pkg::SPREAD_WIDE1,
	       vfb_control_pkg::SPREAD_WIDE2, vfb_control_pkg::SPREAD_WIDE3;
	import vfb_control_pkg::KNEE_OFF, vfb_control_pkg::KNEE_2, vfb_control_pkg::KNEE_4,
	       vfb_control_pkg::KNEE_6, vfb_control_pkg::KNEE_8, vfb_control_pkg::KNEE_16,
	       vfb_control_pkg::KNEE_24, vfb_control_pkg::KNEE_32;
	import vfb_control_pkg::HALO_GRID_16, vfb_control_pkg::HALO_GRID_8;

	import vfb_control_pkg::INTER_OFF, vfb_control_pkg::INTER_SHORT,
	       vfb_control_pkg::INTER_MEDIUM, vfb_control_pkg::INTER_LONG;
	import vfb_control_pkg::INTRA_OFF, vfb_control_pkg::INTRA_LUT_A,
	       vfb_control_pkg::INTRA_LUT_B, vfb_control_pkg::INTRA_LUT_C;
	import vfb_control_pkg::COLORSPACE_OFF, vfb_control_pkg::COLORSPACE_AMP709;
	import vfb_control_pkg::CHANNEL_RGB, vfb_control_pkg::CHANNEL_RBG, vfb_control_pkg::CHANNEL_GRB,
	       vfb_control_pkg::CHANNEL_GBR, vfb_control_pkg::CHANNEL_BRG, vfb_control_pkg::CHANNEL_BGR,
	       vfb_control_pkg::CHANNEL_BW, vfb_control_pkg::CHANNEL_TOE;
	import vfb_control_pkg::SLOT_MASK_OFF, vfb_control_pkg::SLOT_MASK_MILD,
	       vfb_control_pkg::SLOT_MASK_MEDIUM, vfb_control_pkg::SLOT_MASK_MAX;

	// Keep separate presets for 240p and 480p so each can be tuned independently.
	// Both 480i fields use the 480p presets.

	function automatic vfb_profile_settings_t preset_240p(input logic [2:0] profile_i);
		case (profile_i)
			PROFILE_TOUCH:      preset_240p = '{  // A Touch of CRT
				dot_mode: DOT_15X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_THIN, bloom_curve: CURVE_MILD_P,
				halo_filter: HALO_025X, halo_curve: CURVE_MILD, halo_grid: HALO_GRID_8,
				halo_spread: SPREAD_WIDE2, halo_knee: KNEE_OFF,
				inter_decay: INTER_OFF, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			default:            preset_240p = '{  // 80s Cruise Control (PROFILE_TYPICAL)
				dot_mode: DOT_15X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_TIGHT, bloom_curve: CURVE_MILD,
				halo_filter: HALO_033X, halo_curve: CURVE_STRONG_M, halo_grid: HALO_GRID_8,
				halo_spread: SPREAD_WIDE2, halo_knee: KNEE_OFF,
				inter_decay: INTER_OFF, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			PROFILE_OVERDRIVEN: preset_240p = '{  // 80s Overdrive
				dot_mode: DOT_15X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_TIGHT, bloom_curve: CURVE_MILD_P,
				halo_filter: HALO_050X, halo_curve: CURVE_MILD_P, halo_grid: HALO_GRID_8,
				halo_spread: SPREAD_WIDE2, halo_knee: KNEE_OFF,
				inter_decay: INTER_SHORT, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			PROFILE_NEON:       preset_240p = '{  // Neon Fever Dream
				dot_mode: DOT_15X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_TIGHT, bloom_curve: CURVE_MODERATE,
				halo_filter: HALO_125X, halo_curve: CURVE_MILD, halo_grid: HALO_GRID_8,
				halo_spread: SPREAD_WIDE2, halo_knee: KNEE_OFF,
				inter_decay: INTER_SHORT, intra_decay: INTRA_LUT_C,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			PROFILE_SIGNATURE:  preset_240p = '{  // Pinktoe Tarantula
				dot_mode: DOT_15X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_SOFT, bloom_curve: CURVE_MILD_P,
				halo_filter: HALO_150X, halo_curve: CURVE_MILD_P, halo_grid: HALO_GRID_8,
				halo_spread: SPREAD_WIDE3, halo_knee: KNEE_OFF,
				inter_decay: INTER_SHORT, intra_decay: INTRA_LUT_B,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_TOE, slot_mask: SLOT_MASK_OFF
			};
		endcase
	endfunction

	function automatic vfb_profile_settings_t preset_480p(input logic [2:0] profile_i);
		case (profile_i)
			PROFILE_TOUCH:      preset_480p = '{  // A Touch of CRT
				dot_mode: DOT_25X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_THIN, bloom_curve: CURVE_MILD_P,
				halo_filter: HALO_025X, halo_curve: CURVE_MILD, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE1, halo_knee: KNEE_OFF,
				inter_decay: INTER_OFF, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			default:            preset_480p = '{  // 80s Cruise Control (PROFILE_TYPICAL)
				dot_mode: DOT_25X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_TIGHT, bloom_curve: CURVE_MILD,
				halo_filter: HALO_050X, halo_curve: CURVE_MILD, halo_grid: HALO_GRID_8,
				halo_spread: SPREAD_WIDE2, halo_knee: KNEE_OFF,
				inter_decay: INTER_SHORT, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			PROFILE_OVERDRIVEN: preset_480p = '{  // 80s Overdrive
				dot_mode: DOT_25X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_TIGHT, bloom_curve: CURVE_MILD_P,
				halo_filter: HALO_075X, halo_curve: CURVE_MIN_PLUS, halo_grid: HALO_GRID_8,
				halo_spread: SPREAD_WIDE2, halo_knee: KNEE_OFF,
				inter_decay: INTER_SHORT, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			PROFILE_NEON:       preset_480p = '{  // Neon Fever Dream
				dot_mode: DOT_25X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_TIGHT, bloom_curve: CURVE_STRONG_M,
				halo_filter: HALO_100X, halo_curve: CURVE_STRONG, halo_grid: HALO_GRID_8,
				halo_spread: SPREAD_WIDE2, halo_knee: KNEE_OFF,
				inter_decay: INTER_MEDIUM, intra_decay: INTRA_LUT_C,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			PROFILE_SIGNATURE:  preset_480p = '{  // Pinktoe Tarantula
				dot_mode: DOT_25X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_SOFT, bloom_curve: CURVE_MOD_PLUS,
				halo_filter: HALO_125X, halo_curve: CURVE_MODERATE, halo_grid: HALO_GRID_8,
				halo_spread: SPREAD_WIDE3, halo_knee: KNEE_OFF,
				inter_decay: INTER_MEDIUM, intra_decay: INTRA_LUT_B,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_TOE, slot_mask: SLOT_MASK_OFF
			};
		endcase
	endfunction

	function automatic vfb_profile_settings_t preset_720p(input logic [2:0] profile_i);
		case (profile_i)
			PROFILE_TOUCH:      preset_720p = '{  // A Touch of CRT
				dot_mode: DOT_3X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_TIGHT, bloom_curve: CURVE_MILD_P,
				halo_filter: HALO_033X, halo_curve: CURVE_MILD_P, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE3, halo_knee: KNEE_OFF,
				inter_decay: INTER_OFF, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			default:            preset_720p = '{  // 80s Cruise Control (PROFILE_TYPICAL)
				dot_mode: DOT_3X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_TIGHT, bloom_curve: CURVE_MODERATE,
				halo_filter: HALO_050X, halo_curve: CURVE_MODERATE, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE1, halo_knee: KNEE_OFF,
				inter_decay: INTER_SHORT, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_AMP709, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_MILD
			};
			PROFILE_OVERDRIVEN: preset_720p = '{  // 80s Overdrive
				dot_mode: DOT_3X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_SOFT, bloom_curve: CURVE_MILD_P,
				halo_filter: HALO_100X, halo_curve: CURVE_MOD_PLUS, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE1, halo_knee: KNEE_24,
				inter_decay: INTER_MEDIUM, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_AMP709, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_MILD
			};
			PROFILE_NEON:       preset_720p = '{  // Neon Fever Dream
				dot_mode: DOT_3X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_SOFT, bloom_curve: CURVE_STRONG_M,
				halo_filter: HALO_100X, halo_curve: CURVE_MIN_PLUS, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE1, halo_knee: KNEE_OFF,
				inter_decay: INTER_MEDIUM, intra_decay: INTRA_LUT_C,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			PROFILE_SIGNATURE:  preset_720p = '{  // Pinktoe Tarantula
				dot_mode: DOT_3X, tone: TONE_BRIGHT,
				bloom_width: BLOOM_NORMAL, bloom_curve: CURVE_STRONG_M,
				halo_filter: HALO_100X, halo_curve: CURVE_STRONG_M, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE1, halo_knee: KNEE_OFF,
				inter_decay: INTER_MEDIUM, intra_decay: INTRA_LUT_B,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_TOE, slot_mask: SLOT_MASK_OFF
			};
		endcase
	endfunction

	function automatic vfb_profile_settings_t preset_1080p(input logic [2:0] profile_i);
		case (profile_i)
			PROFILE_TOUCH:      preset_1080p = '{  // A Touch of CRT
				dot_mode: DOT_4X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_TIGHT, bloom_curve: CURVE_STRONG,
				halo_filter: HALO_025X, halo_curve: CURVE_STRONG, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE1, halo_knee: KNEE_OFF,
				inter_decay: INTER_OFF, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			default:            preset_1080p = '{  // 80s Cruise Control (PROFILE_TYPICAL)
				dot_mode: DOT_4X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_SOFT, bloom_curve: CURVE_MILD,
				halo_filter: HALO_125X, halo_curve: CURVE_MILD, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE1, halo_knee: KNEE_8,
				inter_decay: INTER_SHORT, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_AMP709, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_MILD
			};
			PROFILE_OVERDRIVEN: preset_1080p = '{  // 80s Overdrive
				dot_mode: DOT_4X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_BROAD, bloom_curve: CURVE_MINIMAL,
				halo_filter: HALO_100X, halo_curve: CURVE_MIN_PLUS, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE1, halo_knee: KNEE_32,
				inter_decay: INTER_MEDIUM, intra_decay: INTRA_OFF,
				color_space: COLORSPACE_AMP709, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_MILD
			};
			PROFILE_NEON:       preset_1080p = '{  // Neon Fever Dream
				dot_mode: DOT_4X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_NORMAL, bloom_curve: CURVE_MODERATE,
				halo_filter: HALO_125X, halo_curve: CURVE_MILD_P, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE2, halo_knee: KNEE_OFF,
				inter_decay: INTER_MEDIUM, intra_decay: INTRA_LUT_C,
				color_space: COLORSPACE_AMP709, color_channels: CHANNEL_RGB, slot_mask: SLOT_MASK_OFF
			};
			PROFILE_SIGNATURE:  preset_1080p = '{  // Pinktoe Tarantula
				dot_mode: DOT_4X, tone: TONE_LINEAR2,
				bloom_width: BLOOM_WIDE, bloom_curve: CURVE_STRONG,
				halo_filter: HALO_125X, halo_curve: CURVE_STRONG, halo_grid: HALO_GRID_16,
				halo_spread: SPREAD_WIDE2, halo_knee: KNEE_OFF,
				inter_decay: INTER_MEDIUM, intra_decay: INTRA_LUT_A,
				color_space: COLORSPACE_OFF, color_channels: CHANNEL_TOE, slot_mask: SLOT_MASK_OFF
			};
		endcase
	endfunction

	function automatic vfb_profile_settings_t fixed_profile(
		input logic [2:0] profile_i, input logic [1:0] resolution
	);
		case (resolution)
			RES_240P:  fixed_profile = preset_240p(profile_i);
			RES_480P:  fixed_profile = preset_480p(profile_i);
			RES_720P:  fixed_profile = preset_720p(profile_i);
			RES_1080P: fixed_profile = preset_1080p(profile_i);
			default:   fixed_profile = preset_480p(profile_i);
		endcase
	endfunction
endpackage

`default_nettype wire

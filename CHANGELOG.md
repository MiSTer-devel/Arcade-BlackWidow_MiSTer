# Changelog

All notable changes to this project will be documented in this file.

## Release [20261231]

- **Two additional versions of Gravitar.** Gravitar (Ver 1) and Gravitar
  (Ver 2) join Lunar Battle (Prototype) under **Alternatives > Gravitar**.
- **Higher CRT resolutions.** Increased horizontal resolution from 640 to
  720 pixels. Choose from 720 x 240p, 720 x 480i, 720 x 480p and
  720 x 480p at 120 Hz. New horizontal and vertical CRT position controls
  let you center the picture on your monitor.
- **CRT rescue shortcuts.** Lost sync or facing a black screen? Close the
  OSD and hold `F3` for three seconds for 480i or keep holding for six
  seconds for 240p. For a 31 kHz monitor, hold `F5` for three seconds
  for 480p60. Combo shortcuts are also available via gamepad/controls.
- **New Video Geometry menu.** Choose from eight screen orientations,
  including TATE, 180-degree rotation and mirrored layouts. Three zoom
  levels let you adapt the picture to your display. **Overscan** reduces
  the picture to about 94% of **Normal**, while **Wide** reveals even
  more of the playfield.
- **New Geometry setting.** Play Black Widow and Gravitar with the
  proportions encoded by Atari's programmers. Switch from **Atari
  Calibration** to **Geometric** to keep circles round and objects the
  same size as they rotate. We verified these proportions against the
  original game ROMs and Atari's source code. Geometric works at every
  zoom level. Lunar Battle automatically uses its own geometric calibration.
- **New Service Menu.** Override the render resolution and refresh rate
  independently of your `MiSTer.ini` video mode. Choose **Keep Resolution**
  within ten seconds or the core restores both previous settings. Advanced
  controls include Effects Bypass, Buffer Mode and Bloom Exponent.
- **Enhanced HD vector CRT effects.** Smoother halos with four-tap
  interpolation and a choice of 8x8 or 16x16 halo grids. At 240p,
  half-height grids of 8x4 and 16x8 compensate for the pixel aspect ratio.
  Independent bloom and halo brightness curves and adjustable halo
  compression give you more control over the CRT look.
- **New Inter-Frame Decay and Slot Mask options.** Inter-Frame Decay
  simulates the fading glow that moving objects leave behind on a CRT.
  Two additional Slot Mask settings let you fine-tune the mask strength.
- **Retuned video profiles and new shortcuts.** All five presets have been
  tuned individually for 240p, 480i/p, 720p and 1080p. With the OSD closed,
  use `-` and `=` to cycle through profiles during gameplay. Press `F6`
  or `F7` to copy the current settings into Custom 1 or Custom 2 as a
  starting point for your own creations.
- **New PCB Audio Filter.** Experience the sound of the original arcade
  boards with separately modeled filters for Black Widow and Gravitar,
  including the relative output levels of both POKEYs. Lunar Battle uses
  Gravitar's filter. The filter is on by default. Switch it off in
  **System** to restore the previous digital mix.
- **Improved hardware accuracy.** Updated the 6502 CPU and both POKEYs
  with more accurate branch timing, timer behavior, noise generation and
  volume levels. Improved vector generator timing, normalization and
  memory arbitration. Corrected RAM bank selection and address decoding
  and restored the watchdog reset when leaving hardware diagnostics.
- **Corrected DIP switches and operator controls.** Added a separately
  assignable right coin input. Corrected Gravitar's Easy and Hard settings
  to match the original game program, clarified Black Widow's bonus coin
  settings and corrected Lunar Battle's coin inputs and diagnostic controls.
- **Improved NVRAM saving for high scores and bookkeeping.** All three
  games now use the full 64-byte EAROM to retain the top three scores and
  initials along with operator bookkeeping data, just like the arcade
  machines. The **System** menu groups **Save Now**, **Autosave on Menu**
  and **Clear** under **NVRAM & High Scores**. Autosave is on by default
  and saves pending changes when you open the OSD.
- **Housekeeping.** Updated sys and documentation.

### Important Update Notes

- **Install the updated MRAs.** They are required for the new save format
  and corrected controls.
- **Previously saved high scores will unfortunately be lost.** If you
  want to keep a copy for the previous release, back up your old `.nvm`
  files before first launch. For each game with an old save, open
  **System > Clear > Confirm Erase** once before playing. This erases the
  game's scores and bookkeeping, restarts the game and saves a fresh file
  even with Autosave off. Wait for **Saving...** to disappear.
- **Core settings have been reset.** Reapply your preferred options and
  select **Save Settings** to keep them.

## Release [20260717]

### Fixed
- **Direct Video**: Fixed Direct Video output, which was not working in the previous release.
- **Black Widow Mapping**: Corrected the default Fire Up and Fire Down mappings when loading the RBF without an MRA.
- **Lunar Battle Controls**: Corrected the control wiring for the later prototype, restoring Start 1P/2P and the proper Fire, Thrust, and Shield inputs.
- **Lunar Battle Settings**: Added the correct gameplay DIP switches and defaults, together with the Diagnostic Step control.

### Added
- **Direct Video Scan Rate**: Added explicit selection between 15 kHz (240p) and 31 kHz (480p) output when Direct Video is active.

### Changed
- **Core Name**: Changed the embedded core name to Black Widow, so core-specific `mister.ini` settings now use the `[Black Widow]` header.
- **Fire Option**: Clarified the wording and intended use of both settings.

## Release [20260716]

### Update Notes
- **Config Reset Recommended**: Delete existing MiSTer config files for this core before first launch. Typically these files are found under `/media/fat/config/`, but your setup may vary.
- **SDRAM Requirement**: The CRT-style effects pipeline uses MiSTer SDRAM and requires a 32MB SDRAM module or larger.
- **Updated MRAs Recommended**: Use the included MRAs for the corrected DIP-switch mappings, auxiliary coin input, and diagnostic controls.

### Added
- **Ultra High Performance Renderer**: Replaced the legacy 640x480 rasterizer with a new custom vector renderer designed for CRT-style effects and high-resolution output (1080p recommended!).
- **New CRT Video Pipeline**: Added bloom, halo, phosphor decay, color processing, dot scaling, and an authentic slot mask.
- **Video Profiles**: Added five presets and two independent custom slots exposing the complete advanced control set. Profiles include A Touch of CRT, 80s Cruise Control, 80s Overdrive, Neon Fever Dream, and Pinktoe Tarantula.
- **Phosphor Decay**: Each pixel's draw time is recorded to allow for phosphor decay effects.
- **Toe Color Mode**: Added a color mode that changes the appearance of the spider into a Pinktoe Tarantula.
- **Video Controls**: Added Optimized, Stretched, and Pixel Perfect aspect modes, plus 120Hz output for 720p.
- **Operator Controls**: Added auxiliary coin input and exposed the original diagnostic-step and vector-test controls where supported.

### Changed
- **PROM-Driven Vector Generator**: Replaced the previous behavioral vector generator with an implementation driven by the original AVG state PROM.
- **Original Hardware Timing**: The CPU and vector generator now operate from the original 12.096MHz clock.
- **CPU Core**: Updated the T65 implementation and corrected decimal-mode, reset, and interrupt behavior.
- **Video Defaults**: 80s Cruise Control is now the default profile, and pausing when the OSD opens now defaults to Off.
- **Arcade Configuration**: Corrected and harmonized DIP-switch names, values, defaults, and menu ordering for Black Widow, Gravitar, and Lunar Battle.

# Black Widow, Gravitar and Lunar Battle for MiSTer FPGA

| Black Widow | Gravitar | Lunar Battle (prototype) |
| --- | --- | --- |
| [![The red Black Widow logo above the bonus spider and coin settings.](screenshots/black-widow-title.png)](screenshots/black-widow-title.png) | [![The blue Gravitar logo above a fan of red lines.](screenshots/gravitar-title.png)](screenshots/gravitar-title.png) | [![The blue Lunar and red Battle lettering meeting at the center.](screenshots/lunar-battle-title.png)](screenshots/lunar-battle-title.png) |
| [![The green spider surrounded by colorful bugs on a blue web.](screenshots/black-widow.png)](screenshots/black-widow.png) | [![The ship and the sun among the planets of Gravitar's solar system.](screenshots/gravitar.png)](screenshots/gravitar.png) | [![The ship entering a green spiral with 21 seconds left on the escape timer.](screenshots/lunar-battle.png)](screenshots/lunar-battle.png) |

*Screenshots captured on MiSTer.*

**Black Widow** (Atari, 1983) is an underrated gem from the first wave
of twin-stick shooters. Atari's color vectors are beautiful in motion.
Mosquitoes beat their bright green wings against an electric blue web.
Look closely and you can even see the bugs wriggle inside their eggs
just before they hatch.

Move your spider with the left stick and fire with the right. Each bug
has a personality of its own, and the way they interact gives the game
surprising depth. Let a hornet get to a mosquito you've just shot and
it may lay an egg. Shove the egg off the web while you can. If a Spoiler
hatches, your shots will only knock it back. Try luring it into the
blast of a Grenade Bug.

Every fourth wave, the Thunder Bugs begin their dance. They zigzag and
loop across the web in a formation worthy of a *Galaga* bonus stage.
But beware! As soon as you wing one, it changes color, breaks ranks
and comes straight for you.

**Gravitar** (Atari, 1982) ranks second on Den of Geek's list of the
[15 Most Difficult Arcade Games Ever](https://www.denofgeek.com/games/most-difficult-arcade-games-ever/).
It combines the precision flying of *Lunar Lander* with the combat of
*Asteroids*. Try lining up a shot at a bunker directly below you. Gravity
keeps pulling you down, and to slow your descent you have to turn away
from your target and fire the thruster. Every burst costs fuel. So does
the tractor beam you use to pick up more.

Feeling confident? Head straight for the red planet, navigate its spiral
tunnel, destroy the reactor and race back out before time runs out.
Master all three solar systems and Atari reverses gravity. Survive that
and the landscapes become invisible.

**Lunar Battle** (Atari, 1982) offers a fascinating glimpse into the
development of Gravitar. This rare prototype features two solar systems,
different planet and bunker designs, alternative sound effects and
even stronger gravity. Discover it under **Alternatives > Gravitar**
alongside the first two revisions of Gravitar.

## Support the Project

Bringing Atari's color vector hardware back to life takes months of schematic analysis,
audio modeling, and custom HD vector CRT engineering, all shared
freely for the MiSTer community. If you enjoy playing these games and want to
fuel more hardware-accurate arcade cores, consider dropping a few quarters in
the slot to support Videodr0me's work.

[![Support Videodr0me on Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20A%20Coffee-support-yellow?style=flat-square&logo=buy-me-a-coffee)](https://buymeacoffee.com/Videodr0me)

---

## Original Hardware

The three games share the same core vector platform.

| Subsystem | Shared hardware |
| --- | --- |
| CPU | 6502 at 1.512 MHz (12.096 MHz crystal divided by eight) |
| Work RAM | 2 KiB |
| Vector generator | PROM-sequenced Atari Analog Vector Generator (AVG), vector RAM and ROM, direct RGB selection, DACs and analog integrators |
| Sound | Two Atari POKEYs |
| Non-volatile memory | 64-byte ER2055 EAROM for high scores and bookkeeping |
| Monitor | Horizontal color XY monitor |

Black Widow uses two eight-way joysticks. Gravitar uses five pushbuttons
for rotation, thrust, fire and tractor beam/shield.

## Renderer Features

- **Color vectors.** Fully supports the original Atari color vector generator across multiple target resolutions: 1080p60, 720p (2x at 1440p, 720p120 and 720p60), 480p (480p120 and 480p60), 480i and 240p.
- **Bloom and halo.** Bloom creates a narrow glow around bright strokes, while halo spreads light across a wider area. Both have independently adjustable brightness curves. Additional controls determine the intensity, spread and compression of the halo.
- **Phosphor trails.** Light from one vector frame can persist into the next. Short, Medium and Long decay change how long a moving spider, ship or shot leaves a trace. Intra-Frame Decay lets earlier strokes fade within a single vector frame.
- **CRT color and mask.** Use the original RGB colors or approximate Amplifone blue on a Rec. 709 display. You can change the channel order, switch to black and white, or adjust the slot mask. The mask rotates with the image.
- **Beam dwell.** Strokes that cross build up light. The AVG timer sets how long each vector is drawn. When the beam stays in one place, it forms a dot. **Dot Scale** changes the size of these dots independently of line width.
- **Profiles.** The core provides five presets tailored to each render resolution, ranging from crisp, understated vector clarity to intense CRT glow, wide halos and lingering phosphor trails. Two editable custom slots let you copy a preset, view and tune every effect and save your settings, while keyboard shortcuts switch profiles during play. [OSD options](#video-options)
- **CRT output and cabinet geometry.** Supports native analog CRT output and Direct Video, with horizontal and vertical offset controls to center the picture. Choose from eight orientations (including TATE and mirrored layouts), three zoom levels and two geometry settings. [Video settings](#recommended-mister-video-settings)

## Controls

### Black Widow

[![Black Widow panel showing the two eight-way joysticks for movement and firing, start buttons and MiSTer mappings.](controls/black-widow.svg)](controls/black-widow.svg)

| MiSTer input | Black Widow action |
| --- | --- |
| D-Pad | Move the spider in eight directions. |
| A / Y / X / B | Fire right / left / up / down. Combine adjacent directions to fire diagonally. |
| Start / Select | Start a one-player game with Start or a two-player game with Select. |
| R | Insert a coin in the left slot. |
| L | Pause or resume the game. |
| Coin Right | Insert a coin in the right slot. |
| Aux Coin | Insert a coin or advance diagnostics. |

The **Fire Controls** option lets you use a single controller or a
second controller as the firing stick.

- **Normal** uses four independently assignable inputs on the same controller
  as movement. These may be mapped to a second stick or buttons.
- **P2 Controller** uses the directional inputs of the controller assigned to
  Player 2. This mode is useful for arcade cabinet setups that provide
  separate Player 1 and Player 2 controls.

### Gravitar and Lunar Battle

[![Gravitar controls for rotation, fire, thrust and tractor beam/shield, with MiSTer mappings for both games.](controls/gravitar.svg)](controls/gravitar.svg)

| MiSTer input | Gravitar and Lunar Battle action |
| --- | --- |
| Left / Right | Turn the ship. |
| A | Fire in the direction the ship is pointing. |
| B | Apply thrust in that direction. |
| Y | Raise the shield and operate the tractor beam. |
| Start / Select | Start a one-player game with Start or a two-player game with Select. |
| R | Insert a coin in the left slot. |
| L | Pause or resume the game. |
| Coin Right | Insert a coin in the right slot. |
| Aux Coin | Insert a coin or advance diagnostics. |

### Operator Settings

Open **DIP Switches** in the MiSTer menu to change the operator settings.
The table shows the default settings for each game.

| Setting | Black Widow | Gravitar | Lunar Battle |
| --- | --- | --- | --- |
| Coinage | 1 coin / 1 credit | 1 coin / 1 credit | N/A |
| Coin Left / Right | x1 / x1 | x1 / x1 | N/A |
| Bonus Coins | None (0) | None | N/A |
| Max Start | Level 21 | N/A | N/A |
| Lives | 3 | 4 | N/A |
| Difficulty | Medium | Easy | N/A |
| Bonus Life | 20,000 points | 10,000 points | N/A |
| Service / Diagnostic Step | Off / Off | Off / Off | Off / Off |
| Vector Test | 1 WDDIS | 1 WDDIS | 1 WDDIS |

In Black Widow and Gravitar, the left and right coin multipliers apply
to **Coin** and **Coin Right**. **Aux Coin** always counts as one coin.

Black Widow's **Demo** mode makes play easier with larger shots and immunity
to grenade explosions. To enable it, set **Difficulty** to **Demo**,
**Coinage** to **Free Play** and **Bonus Coins** to **None (0)**. With any
other coin settings, selecting **Demo** starts a regular game on **Hard**.

**Lunar Battle** sets coinage, lives and the bonus interval in the program.

See [Operator settings and self-test](docs/schematics/operator_settings.txt)
for each game's service screens, vector tests and DIP switch combinations.

## Requirements and Installation

Use a DE10-Nano MiSTer with a **32 MB or larger SDRAM module**. The paths
below start at the root of the MiSTer SD card (`/media/fat/`).

1. Copy the latest release RBF from [releases](releases/) (`Arcade-BlackWidow_*.rbf`) into `_Arcade/cores/`. To build from source instead, see [Compilation](#compilation).
2. Copy [Black Widow.mra](releases/Black%20Widow.mra), [Gravitar (Ver 3).mra](releases/Gravitar%20%28Ver%203%29.mra) and the [`_alternatives`](releases/_alternatives/) folder from `releases/` into `_Arcade/`, preserving the directory structure.
3. Copy the `.zip` files listed below to `games/mame/`. Each MRA specifies the filenames and checksums for the MAME 0.228 ROM set.
4. Open **Arcade** in the MiSTer menu. Black Widow and Gravitar (Ver 3) appear in the main list. [**Alternatives > Gravitar**](releases/_alternatives/_Gravitar/) contains Gravitar (Ver 1), Gravitar (Ver 2) and Lunar Battle (Prototype).

| Arcade entry | ROM archive |
| --- | --- |
| Black Widow | `bwidow.zip` |
| Gravitar (Ver 3) | `gravitar.zip` |
| Gravitar (Ver 1) | `gravitar1.zip` |
| Gravitar (Ver 2) | `gravitar2.zip` |
| Lunar Battle (Prototype) | `lunarbat.zip` |

If you use a merged ROM set, `gravitar.zip` can also contain the ROMs for
Gravitar (Ver 1), Gravitar (Ver 2) and Lunar Battle.

ROMs are not included. See the [MiSTer Arcade ROM guide](https://github.com/MiSTer-devel/Main_MiSTer/wiki/Arcade-Roms)
for other supported ROM-folder layouts.

## Recommended MiSTer Video Settings

Unlike conventional raster arcade games from that era, the original Black
Widow, Gravitar and Lunar Battle machines draw vectors directly on an XY
monitor with no fixed raster resolution or scan rate. With **Override** set to
**Auto** and Direct Video off, the core chooses its render resolution and
timing at startup based on the active video mode reported by MiSTer.

### HDMI on Modern Displays

For the best image quality on a 1080p or 4K display, use **1080p60**. A 4K
display can double the image in both directions. Add the following section near
the end of `MiSTer.ini`. This single `[Black Widow]` section applies to all
games the core supports.

```ini
[Black Widow]
video_mode=8      ; 8 for 1080p, or 0 for 720p
direct_video=0    ; use the HDMI scaler
vsync_adjust=0    ; use 1 or 2 for 120 Hz
hdr=0             ; use 1 for HDR on a compatible display
hdmi_limited=0    ; match the display's RGB range

video_mode_ntsc=
video_mode_pal=

vscale_mode=0
vscale_border=0

vfilter_default=
vfilter_vertical_default=
vfilter_scanlines_default=
shmask_default=
shmask_mode_default=0
```

These settings keep MiSTer's filters and shadow mask from altering the core's
glow and slot mask. They also clear the NTSC and PAL video mode overrides and
reset vertical scaling and borders. If your display clips the edges of the
picture, try **Video Geometry > Zoom > Overscan**. Select **Wide** if you need
more room.

For 480p or 720p at **120 Hz**, set `vsync_adjust=1` or `2` with a compatible
480p or 720p `video_mode` and see the [Service Menu](#service-menu) section
to enable **120 Hz**.

### RetroTINK over HDMI

When using a RetroTINK-4K or another HDMI scaler, set `direct_video=0` and
`video_mode=8` in `[Black Widow]`, even if Direct Video is enabled globally.
This allows Black Widow to draw the vectors at 1080p and send the full-resolution
image to the scaler automatically. In Direct Video, **Auto** selects 480i
or 480p60. Rendering the vectors at 1080p preserves more detail than
upscaling either mode. You can also keep Direct Video enabled and select
**1080p** in the [Service Menu](#service-menu).

### CRT and Direct Video Output

For a **15 kHz CRT** on the native analog output, the 240-line 15 kHz startup
mode below selects **480i** automatically.

```ini
[Black Widow]
video_mode=720,240,60 ; set 720,480,60 for 31 kHz monitors (480p)
direct_video=0
video_mode_ntsc=
video_mode_pal=
vsync_adjust=0
vga_scaler=0
vscale_mode=0
vscale_border=0
forced_scandoubler=0
```

For a **31 kHz CRT** on the native analog output, change `video_mode` to
`720,480,60` in the snippet above.

For **Direct Video** through an HDMI-to-analog adapter, set `direct_video=1`.
With the default settings, the core starts in **480i at 15 kHz**. If your
display won't sync, use the rescue shortcuts below to restore the picture. Once
you can see the menu, choose your preferred resolution under
[**Service Menu**](#service-menu) **> Override**.

### Video Rescue Shortcuts

If your display loses sync after a resolution change, wait 10 seconds for the
core to restore the previous settings. Use the shortcuts below if you
accidentally selected **Keep Resolution (10s)** during the preview or if you
have no picture at startup.

**Rescue shortcuts do not replace the recommended `MiSTer.ini` settings.** For
the best picture, add the section above that matches your setup.

**First close the MiSTer menu**, then hold the indicated key or both buttons
on one controller for the time shown.

| Display | Resolution | Keyboard | Black Widow | Gravitar and Lunar Battle |
|---|---|---|---|---|
| 15 kHz CRT | **480i** | `F3` (**3 s**) | Coin + Fire Left (`R + Y`) | Coin + Thrust (`R + B`) |
| 15 kHz CRT | **240p** | `F3` (**6 s**) | Coin + Fire Left (`R + Y`) | Coin + Thrust (`R + B`) |
| 31 kHz CRT | **480p60** | `F5` (**3 s**) | Coin + Fire Right (`R + A`) | Coin + Fire (`R + A`) |

For **240p**, keep holding through the switch to **480i** for a total of 6
seconds.

**Scaled HDMI.** `F3` and `F5` change the core's resolution. MiSTer still
controls the HDMI output resolution. Hold `F4` for **3 seconds** to read the
display size again. With **Override** set to **Auto**, the core may choose a
new render resolution. With a fixed override, only the framing can change.

## Video Options

### Video Profiles & Effects

All three games offer **A Touch of CRT**, **80s Cruise Control** (default),
**80s Overdrive**, **Neon Fever Dream** and **Pinktoe Tarantula**.
Pinktoe Tarantula uses the **Toe** setting under **Color Channels** for the
spider's distinctive coloring.

> **Warning:** Neon Fever Dream and Pinktoe Tarantula contain bright, rapidly flashing effects.

Two additional **Custom** slots let you create your own profiles.

Custom 1 starts with **80s Cruise Control** and Custom 2 with **80s Overdrive**,
using the presets for the current resolution. You can copy any profile
into a custom slot (or between custom slots) to view and edit its controls. Use
**Save Settings** in MiSTer to retain your edits for the next launch.
[Profile shortcuts](#profile-shortcuts)

| Custom control | What it changes |
| --- | --- |
| Dot Scale | Sets the size of stationary dots. Choose 1x, 1.5x, 2x, 2.5x, 3x, 4x or 5x. |
| Tone Mapping | Selects how the original vector intensity is mapped to the digital output range. Choose Linear 1, Linear 2, Bright or Off. |
| Bloom Width / Bloom Curve | Width sets how far the bloom extends on each side of a vector. Curve sets how strongly the bloom reacts to vector brightness. |
| Halo / Halo Curve | Set the amount of the wider glow and how it responds as the source gets brighter. |
| Halo Spread / Halo Compression | Original, Wide 1, Wide 2 and Wide 3 determine the halo spread. Compression softens the brightest parts of the halo while preserving the fainter glow. |
| Halo Grid | Sets the reach of the halo effect. Use **16x16** for a broader, more diffuse glow, or **8x8** for a tighter, more localized halo. |
| Inter-Frame Decay | Off disables phosphor trails. Short, Medium and Long leave increasingly persistent phosphor trails. |
| Intra-Frame Decay | Fades vectors according to when they were drawn within the frame. Choose Off, LUT A, LUT B or LUT C. |
| Color Space | Off uses the native RGB colors. Amp709 approximates Amplifone blue on a Rec. 709 display. |
| Color Channels | Choose different RGB channel orders and effects for unconventional looks. |
| Slot Mask | Adds a CRT slot mask pattern at Mild, Medium or Max strength. Off removes it. |

### Profile Shortcuts

| Shortcut (OSD closed) | Action |
| --- | --- |
| `-` / `=` (`+` key) | Previous / next profile. These are the two keys to the right of zero on a US keyboard. |
| `F6` | Copy the current look into Custom 1. |
| `F7` | Copy the current look into Custom 2. |

After copying a look, select the destination slot to view and edit it. Use MiSTer's
**Save Settings** to keep your changes. Once a custom slot is saved, it persists across resolutions, unlike the preset profiles, which adapt to the current resolution.

### Video Geometry

| Option | What it changes |
| --- | --- |
| Orientation | Choose normal, 90 degrees in either direction, 180 degrees, a horizontal or vertical mirror, or a mirror combined with a quarter-turn. |
| Zoom | **Normal** is the standard framing. **Overscan** reduces the picture to about 94% of its normal width and height. **Wide** leaves the most room around the edges. |
| Geometry | **Atari Calibration** (default) frames Black Widow and Gravitar using the test grids as described in Atari's service manuals. **Geometric** preserves the programmers' intent by scaling both axes equally. Circles stay round at every zoom level, and objects keep their shape as they rotate. In **Lunar Battle**, following Atari's calibration procedure already gives geometric proportions, so the core uses **Geometric** and hides this option. |
| CRT H-Offset / CRT V-Offset | Shown in SD modes (240p, 480i and 480p) to center the picture. Each horizontal step moves it four pixels, up to 12 in either direction; vertical steps depend on the scan format. Both controls default to zero. |

### System

**PCB Audio Filter** (default On) models the two POKEY signal paths and
their relative levels on the game board. Black Widow uses the component
values from Atari's conversion kit. Gravitar uses the original circuit.
Lunar Battle uses the Gravitar circuit as an approximation. Off restores the original core's digital mix.

**Pause when OSD is open** (default Off) automatically pauses the game while
you use the menu. Changing the orientation, zoom, geometry or render resolution
resumes play even if you paused manually. This lets the game redraw the scene
so you can see the new framing immediately.

**Dim video after 60s** (default On) halves the picture brightness after one
minute while paused.

### High Scores and Bookkeeping

Black Widow, Gravitar and Lunar Battle use the original 64-byte ER2055 EAROM.
Each game keeps the **top three scores and initials** along with its operator
bookkeeping data. The game resets the other entries when it starts.

Let each player finish entering initials before you open the MiSTer menu to
save. Pausing may be delayed while the game finishes saving scores or
bookkeeping data.

With **Autosave on Menu** off, choose **System** > **Save Now**. Wait for
**Saving...** to disappear before switching cores.

MiSTer loads the game's `.nvm` file automatically at startup. It uses the MRA's
base filename in `/media/fat/config/nvram/`.

The **System** menu groups these options under **NVRAM & High Scores**.

- **Save Now** writes the latest complete record to the SD card.
- **Autosave on Menu** is on by default. Opening the OSD saves
  pending changes. Use **Save Settings** to remember your preference.
- Select **Clear** to display **Clear: Cancel Erase**. Move down to
  **Confirm Erase** and select it to erase the current game's scores,
  initials and bookkeeping.
  The game restarts and MiSTer saves the cleared data to the SD card
  even with **Autosave on Menu** off.

## Service Menu

**Advanced use only:** The **Service Menu** provides wide-ranging diagnostic and video
controls for expert users, but suboptimal settings can reduce
image quality substantially. If unsure, leave all options at their defaults for
normal play (use **Reset Settings**).

Add the `MiSTer.ini` configuration from
[Recommended MiSTer Video Settings](#recommended-mister-video-settings)
regardless of Service Menu settings, and always verify that your display
(especially a CRT) supports the chosen scan rate before changing **Override**
or **120 Hz**.

To enable **120 Hz** on a compatible 480p or 720p setup (with `vsync_adjust=1`
or `2` in `MiSTer.ini`), open **Service Menu** in the OSD and turn **120 Hz**
on. Choose **Keep Resolution (10s)** within 10 seconds to confirm the new
resolution and refresh rate. Otherwise the core restores both previous
settings. Use **Save Settings** to keep confirmed changes.

Selecting a different **Override** clears **120 Hz**. Enable it again if you
want it at the new resolution.

**Aspect Ratio** defaults to **Auto**, which uses native size or integer
doubling where practical and may crop the edges to avoid scaling. On displays
with 720 lines or more, **Scale AR** scales the game to fit the screen while
preserving its 4:3 aspect ratio. Below 720 lines, both **Auto** and **Scale AR**
fill the screen. **Stretched** always fills the screen and may distort the
picture. **Pixel Perfect** centers the image at 1:1 and crops it to fit if
necessary. Direct Video always uses the full raster, regardless of the aspect
ratio setting.

**Effects Bypass** displays the raw framebuffer image without bloom, halo or
the slot mask. It also bypasses **Color Space** and **Color Channels**. The
active profile's **Dot Scale**, **Tone Mapping**, **Inter-Frame Decay** and
**Intra-Frame Decay** settings still apply.

**Buffer Mode** and **Bloom Exponent** are intended for diagnostic use only.

Typical use cases for the Service Menu are:

- **1280 x 1024 display with Pixel Perfect 1080p:** Set **Override** to
  **1080p** and **Aspect Ratio** to **Pixel Perfect** to display a sharp 1:1
  centered crop of the 1440 x 1080 render. This trims 80 pixels on each side
  and 28 lines at the top and bottom. Try **Overscan** or **Wide** under
  **Video Geometry > Zoom** if any part of the game is cut off.
- **2048 x 1536 display.** Auto doubles the 960 x 720 image to 1920 x 1440,
  leaving 64 pixels on each side and 48 lines above and below. With
  **Override** set to **1080p**, **Auto** and **Scale AR** fill the screen.

## Compilation

Open the **[Black Widow Quartus project](Arcade-BlackWidow.qpf)** in **Quartus Prime
Lite 17.0.2** and select **Processing > Start Compilation**. Quartus generates
`output_files/Arcade-BlackWidow.rbf`, which supports all three games.

## Hardware Reference and Verification

The core models the Atari vector board from the Black Widow and Gravitar
schematics (SP-234 and SP-206). The original ROMs were used to check the
operator settings, diagnostics and EAROM transactions. See the notes on the
[CPU, inputs and sound](docs/schematics/cpu_io_audio_sp234.txt) and the
[analog vector generator](docs/schematics/avg_vector_sp234.txt) for
circuit details and differences between boards.

- **Vector timing.** The AVG follows Atari's state PROM. Unlike MAME, which completes normalization in a single STROBE 0 call, the core shifts the X and Y displacements once per 12.096 MHz master clock, as shown on sheets 8A and 9A of the SP-234 schematic. Each shift doubles the deflection rate and halves the remaining draw time. When the binary scale is zero, normalization can continue past STROBE 1.
- **Vector memory.** MAME does not model the bus arbitration shown on the SP-234 schematic (sheet 8B). While the 6502 uses vector memory, the AVG can act on instructions it has already fetched but must wait to read the next byte.
- **Address decoding.** P3 on the SP-234 schematic (sheet 6A) selects vector start, vector reset and interrupt acknowledge from address bits A8..A6 on writes to `$8800..$8FFF`. Unlike MAME's fixed addresses, the board also accepts the mirrored writes.
- **Watchdog.** MAME ignores writes to `$8980`, which clear watchdog counter H4 on the SP-234 schematic (sheets 5B and 6A). When hardware diagnostics stop clearing H4, the watchdog resets the CPU so the game can restart after you leave the test.
- **Gravitar difficulty.** All three Gravitar revisions read the difficulty switch through POKEY. Bit 4 selects Easy when set and Hard when clear. Atari's manual (TM-206, Table 1-3) and the game's own program agree on these settings, which differ from MAME's [reversed switch labels](https://github.com/mamedev/mame/blob/043dda967f580d5d926124c2f866b9e5ce46f663/src/mame/atari/bwidow.cpp#L574-L576).
- **EAROM.** The game programs the ER2055 at M2 a byte at a time. The core keeps a complete copy for MiSTer while the chip is being updated. All three original programs restore their own top three scores and initials from the chip.

## Credits and Acknowledgments

- **Atari** designed Black Widow, Gravitar and Lunar Battle.
- **Videodr0me** rewrote the MiSTer integration in 2026, replaced the behavioral AVG with a PROM-driven implementation and added native EAROM support.
- **Videodr0me** developed the sparse vector framebuffer and HD vector video effects pipeline, including bloom, halo, phosphor decay, color-space mapping and the CRT slot mask.
- **Jeroen Domburg** developed the [original Black Widow FPGA implementation](http://spritesmods.com/?art=bwidow_fpga) with help from **james10952001**. **Alan Steremberg** made the first MiSTer port in 2020.
- **Dave Woo** and **FPGAArcade** developed the original rasterizer.
- The POKEY implementation is based on work by **MikeJ** and the **FPGAArcade** contributors.
- The SDRAM controller is based on work by **Ultra-Embedded.com**.
- **Daniel Wallner** and subsequent maintainers developed the T65 CPU core.
- Special thanks to **Alexey Melnikov (Sorgelig)** and the **MiSTer community** for developing and maintaining the [MiSTer FPGA platform](https://github.com/MiSTer-devel/Main_MiSTer).

## License

The core is distributed under the GNU General Public License, version 3.
See [COPYING](COPYING), [LICENSES](LICENSES) and the individual source files
for the terms that apply to incorporated components.

# Core PLL outputs are used as separate clock domains.
# The system SDC groups them together because they come from the same PLL, so
# explicitly declare them asynchronous to match the renderer CDC structure.

set emu_clk_50  [get_clocks {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}]
set emu_clk_12  [get_clocks {emu|pll|pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}]
set emu_clk_125 [get_clocks {emu|pll|pll_inst|altera_pll_i|general[3].gpll~PLL_OUTPUT_COUNTER|divclk}]

set_clock_groups -asynchronous \
   -group $emu_clk_50 \
   -group $emu_clk_12 \
   -group $emu_clk_125

# Bound the Gray-coded FIFO pointers crossing between the AVG and renderer clocks.
set_net_delay -max 16.000 \
	-from [get_registers {*|rasterizer_inst|wr_ptr_g[*]}] \
	-to   [get_registers {*|rasterizer_inst|wr_ptr_g_sync1[*]}]
set_net_delay -max 6.400 \
	-from [get_registers {*|rasterizer_inst|rd_ptr_g[*]}] \
	-to   [get_registers {*|rasterizer_inst|rd_ptr_g_sync1_src[*]}]

# Geometry is held from the mode commit through the source acknowledgement.
# Allow up to 16 ns for the payload before the AVG acknowledges it.
set_net_delay -max 16.000 \
	-from [get_registers {*|video|mode_q.fb_*[*]}] \
	-to   [get_registers {*|video|geometry_src[*]}]

# Bound the 125 MHz video controls to 6.4 ns and profile feedback to 16 ns.
# Mode requests and profile selection require matching synchronized samples.
set_net_delay -max 6.400 \
	-from [get_registers {*|video|control_src_q.*}] \
	-to   [get_registers {*|video|control_meta.*}]
set_net_delay -max 6.400 \
	-from [get_registers {*|profile_control|resolved_settings.*}] \
	-to   [get_registers {*|framebuffer|osd_control_meta.*}]
set_net_delay -max 6.400 \
	-from [get_registers {*|status_guard|stored[*]}] \
	-to   [get_registers {*|framebuffer|osd_control_meta.*}]
set_net_delay -max 6.400 \
	-from [get_registers {*|video|slot_mask_rows_src_q*}] \
	-to   [get_registers {*|framebuffer|osd_control_meta.slot_mask_rows}]
set_net_delay -max 16.000 \
	-from [get_registers {emu|menu_resolution_q[*] emu|menu_freeze_q emu|menu_auto_resolution_q[*] emu|menu_auto_valid_q}] \
	-to   [get_registers {*|profile_control|mode_meta[*]}]
set_net_delay -max 16.000 \
	-from [get_registers {emu|menu_120hz_q}] \
	-to   [get_registers {*|profile_control|rate_meta}]

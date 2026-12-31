--
-- Black Widow machine wrapper for MiSTer.
-- Reworked by Videodr0me in 2026 for synchronous reset, machine pause,
-- signed vector coordinates, EAROM access and separate POKEY outputs.
--
-- Derived from MikeJ's Asteroids Deluxe model.
-- Copyright (c) MikeJ - May 2004
--
-- All rights reserved
--
-- Redistribution and use in source and synthezised forms, with or without
-- modification, are permitted provided that the following conditions are met:
--
-- Redistributions of source code must retain the above copyright notice,
-- this list of conditions and the following disclaimer.
--
-- Redistributions in synthesized form must reproduce the above copyright
-- notice, this list of conditions and the following disclaimer in the
-- documentation and/or other materials provided with the distribution.
--
-- Neither the name of the author nor the names of other contributors may
-- be used to endorse or promote products derived from this software without
-- specific prior written permission.
--
-- THIS CODE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
-- AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
-- THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
-- PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE
-- LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
-- CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
-- SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
-- INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
-- CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
-- ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
-- POSSIBILITY OF SUCH DAMAGE.
--
-- You are responsible for any legal issues arising from your use of this code.
--
-- Email support@fpgaarcade.com
--

library ieee;
  use ieee.std_logic_1164.all;
  use ieee.std_logic_arith.all;
  use ieee.std_logic_unsigned.all;

entity BWIDOW_TOP is
  port (
    SW_B4				 : in std_logic_vector(7 downto 0);
    SW_D4				 : in std_logic_vector(7 downto 0);
	 
    input_0           : in  std_logic_vector( 7 downto 0);
    input_3           : in  std_logic_vector( 7 downto 0);
    input_4           : in  std_logic_vector( 7 downto 0);

    POKEYA_AUDIO      : out   std_logic_vector(7 downto 0);
    POKEYB_AUDIO      : out   std_logic_vector(7 downto 0);

    dn_addr           : in std_logic_vector(15 downto 0);
    dn_data           : in std_logic_vector(7 downto 0);
    dn_wr					: in std_logic;
    
    AVG_X_OUT         : out std_logic_vector(15 downto 0);
    AVG_Y_OUT         : out std_logic_vector(15 downto 0);
    AVG_Z_OUT         : out std_logic_vector(7 downto 0);
    AVG_RGB_OUT       : out std_logic_vector(2 downto 0);
    AVG_IS_DOT_OUT    : out std_logic;
    AVG_HALTED_OUT    : out std_logic;
    AVG_SOURCE_TICK : out std_logic;

	RESET_L           : in    std_logic;
	NVRAM_LOADING     : in    std_logic;

	pause_h				: in    std_logic;

    clk_12            :  in  std_logic;

	page_write    : out std_logic;
	page_addr     : out std_logic_vector(7 downto 0);
	write_zero    : out std_logic;
	cpu_pc        : out std_logic_vector(15 downto 0);
	cpu_acc       : out std_logic_vector(4 downto 0);
	ram_swap      : out std_logic;
	ram_addr      : in  std_logic_vector(10 downto 0);
	ram_data      : out std_logic_vector(7 downto 0);
	earom_addr    : out std_logic_vector(5 downto 0);
	earom_din     : out std_logic_vector(7 downto 0);
	earom_wr      : out std_logic;
	earom_ctrl_wr : out std_logic;
	earom_dout    : in  std_logic_vector(7 downto 0);
	earom_reset   : out std_logic

    );
end;

architecture RTL of BWIDOW_TOP is
  signal delay_count          : std_logic_vector(8 downto 0) := (others => '0');
  signal reset_12_l           : std_logic := '0';
  signal wd_reset             : std_logic;

  signal x_vector             : std_logic_vector(15 downto 0);
  signal y_vector             : std_logic_vector(15 downto 0);
  signal z_vector             : std_logic_vector(7 downto 0);
  signal avg_is_dot           : std_logic;
  signal avg_halted           : std_logic;

  signal rgb	:			STD_LOGIC_VECTOR(2 downto 0);

begin

  -- Hold reset for 512 clocks after an external reset or NVRAM load.
  -- An EAROM restore during watchdog reset must let the watchdog finish counting.
  p_delay : process(clk_12)
  begin
    if rising_edge(clk_12) then
      if RESET_L = '0' or (NVRAM_LOADING = '1' and wd_reset = '0') then
        delay_count <= (others => '0');
        reset_12_l <= '0';
      elsif delay_count = "111111111" then
        reset_12_l <= '1';
      else
        delay_count <= delay_count + 1;
        reset_12_l <= '0';
      end if;
    end if;
  end process;

  mybwidow: entity work.bwidow port map (
		clk              => clk_12,
		reset_h          => not reset_12_l,
		nvram_loading    => NVRAM_LOADING,
		wd_reset         => wd_reset,
		pause_h 			  => pause_h,
		pokeya_audio     => POKEYA_AUDIO,
		pokeyb_audio     => POKEYB_AUDIO,
		analog_x_out     => x_vector,
		analog_y_out     => y_vector,
		analog_z_out     => z_vector,
		rgb_out          => rgb,
		is_dot_out       => avg_is_dot,
		avg_halted_out   => avg_halted,
		avg_source_tick => AVG_SOURCE_TICK,
		dbg              => open,
		SW_B4            => SW_B4,
		SW_D4            => SW_D4,
		input_0          => input_0,
		input_3          => input_3,
		input_4          => input_4,
		dn_addr          =>dn_addr,
		dn_data          =>dn_data,
		dn_wr            =>dn_wr,
		page_write        => page_write,
		page_addr         => page_addr,
		write_zero        => write_zero,
		cpu_pc            => cpu_pc,
		cpu_acc           => cpu_acc,
		ram_addr          => ram_addr,
		ram_data          => ram_data,
		ram_swap          => ram_swap,
		earom_addr       => earom_addr,
		earom_din        => earom_din,
		earom_wr         => earom_wr,
		earom_ctrl_wr    => earom_ctrl_wr,
		earom_dout       => earom_dout,
		earom_reset      => earom_reset
	);

  AVG_X_OUT      <= x_vector;
  AVG_Y_OUT      <= y_vector;
  AVG_Z_OUT      <= z_vector;
  AVG_RGB_OUT    <= rgb;
  AVG_IS_DOT_OUT <= avg_is_dot;
  AVG_HALTED_OUT <= avg_halted;

end RTL;

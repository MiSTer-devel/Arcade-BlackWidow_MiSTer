-- Black Widow, Gravitar and Lunar Battle CPU, memory, POKEYs and AVG.
-- Videodr0me added the watchdog and revised the address decoder,
-- POKEY inputs and EAROM interface in 2026.
-- (C) 2012 Jeroen Domburg (jeroen AT spritesmods.com)
-- 
-- This program is free software: you can redistribute it and/or modify
-- it under the terms of the GNU General Public License as published by
-- the Free Software Foundation, either version 3 of the License, or
-- (at your option) any later version.
-- 
-- This program is distributed in the hope that it will be useful,
-- but WITHOUT ANY WARRANTY; without even the implied warranty of
-- MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
-- GNU General Public License for more details.
-- 
-- You should have received a copy of the GNU General Public License
-- along with this program.  If not, see <http://www.gnu.org/licenses/>.

library ieee;
   use ieee.std_logic_1164.all;
   use IEEE.STD_LOGIC_ARITH.ALL;
   use IEEE.STD_LOGIC_UNSIGNED.ALL;
   use ieee.numeric_std.all;
	
use work.pkg_bwidow.all;

entity bwidow is
  port(
		reset_h   : in    std_logic;
		nvram_loading : in  std_logic;
		wd_reset      : out std_logic;
		clk			: in    std_logic; -- 12.096 MHz
		pause_h   : in    std_logic;
		pokeya_audio    : out std_logic_vector(7 downto 0);
		pokeyb_audio    : out std_logic_vector(7 downto 0);
		analog_x_out    : out std_logic_vector(15 downto 0);
		analog_y_out    : out std_logic_vector(15 downto 0);
		analog_z_out    : out std_logic_vector(7 downto 0);
		rgb_out    : out std_logic_vector(2 downto 0);
		is_dot_out : out std_logic;
		avg_halted_out : out std_logic;
		avg_source_tick : out std_logic;
		SW_B4				 : in std_logic_vector(7 downto 0);
		SW_D4				 : in std_logic_vector(7 downto 0);
		dn_addr           : in 	std_logic_vector(15 downto 0);
		dn_data         	 : in 	std_logic_vector(7 downto 0);
		dn_wr				 : in 	std_logic	;
		input_0        : in  std_logic_vector( 7 downto 0);
		input_3        : in  std_logic_vector( 7 downto 0);
		input_4        : in  std_logic_vector( 7 downto 0);

		dbg				 : out std_logic_vector(15 downto 0);
		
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
end bwidow;

architecture Behaviour of bwidow is
	signal cpu_regs : std_logic_vector(63 downto 0);
	signal c_addr			: std_logic_vector(23 downto 0);
	signal c_din			: std_logic_vector(7 downto 0);
	signal c_dout			: std_logic_vector(7 downto 0);
	signal c_rw_l			: std_logic;
	signal c_irq_l			: std_logic;
	signal avg_dout		: std_logic_vector(7 downto 0);
	signal pgmrom_dout	: std_logic_vector(7 downto 0);
	signal pgmram_dout	: std_logic_vector(7 downto 0);
	signal pgmrom_addr	: std_logic_vector(15 downto 0);
	signal pgmram_addr	: std_logic_vector(10 downto 0);
	signal avgmem_addr	: std_logic_vector(15 downto 0);
	signal pokeya_dout	: std_logic_vector(7 downto 0);
	signal pokeyb_dout	: std_logic_vector(7 downto 0);
	signal pokeya_pins	: std_logic_vector(7 downto 0);
	signal pokeyb_pins	: std_logic_vector(7 downto 0);
	signal pokeya_cs_l	: std_logic;
	signal pokeyb_cs_l	: std_logic;
	signal pgmram_cs_l	: std_logic;
	signal avgmem_cs_l	: std_logic;
	signal earom_select : std_logic;
	signal latchin_a		: std_logic_vector(7 downto 0);
	signal latchin_b		: std_logic_vector(7 downto 0);
	signal latchin_c		: std_logic_vector(7 downto 0);
	signal latchout		: std_logic_vector(7 downto 0) := (others => '0');
	signal cnt_3khz		: std_logic_vector(8 downto 0) := (others => '0');
	signal ena_1_5M		: std_logic := '0';
	signal master_ce, cpu_ce : std_logic;
	signal reset_l			: std_logic;
	signal watchdog_count	: std_logic_vector(7 downto 0) := (others => '0');
	signal watchdog_reset	: std_logic := '0';
	signal p3_write		: std_logic;
	signal avg_rst			: std_logic;
	signal avg_go			: std_logic;
	signal avg_halted		: std_logic;
	signal avg_dbg			: std_logic_vector(15 downto 0);
	signal clkdiv			: std_logic_vector(2 downto 0) := (others => '0');
	signal irqctr			: std_logic_vector(3 downto 0) := (others => '0');
	signal intack_l		: std_logic;
begin
	-- ALLPOT inverts the input pins. The MRA supplies the bytes the CPU reads.
	pokeya_pins <= not SW_D4;
	pokeyb_pins <= not SW_B4;

	-- Finish the current 6502 write sequence before stopping on a read cycle.
	master_ce <= not pause_h or reset_h or not c_rw_l;
	cpu_ce <= ena_1_5M and master_ce;
	avg_source_tick <= master_ce;

	pokeya: pokey port map (
		ADDR      => c_addr(3 downto 0),
		DIN       => c_dout,
		DOUT      => pokeya_dout,
		DOUT_OE_L => open,
		RW_L      => c_rw_l,
		CS        => '1',
		CS_L      => pokeya_cs_l,
		AUDIO_OUT => pokeya_audio,
		PIN       => pokeya_pins,
		ENA       => cpu_ce,
		CLK       => clk
	);

	pokeyb: pokey port map (
		ADDR      => c_addr(3 downto 0),
		DIN       => c_dout,
		DOUT      => pokeyb_dout,
		DOUT_OE_L => open,
		RW_L      => c_rw_l,
		CS        => '1',
		CS_L      => pokeyb_cs_l,
		AUDIO_OUT => pokeyb_audio,
		PIN       => pokeyb_pins,
		ENA       => cpu_ce,
		CLK       => clk
	);

	cpu: entity work.T65 port map (
		Mode    => "00",
		BCD_en  => '1',
		Res_n   => reset_l,
		Enable  => cpu_ce,
		Clk     => clk,
		Rdy     => '1',
		Abort_n => '1',
		IRQ_n   => c_irq_l,
		NMI_n   => '1',
		SO_n    => '1',
		R_W_n   => c_rw_l,
		Sync    => open,
		EF      => open,
		MF      => open,
		XF      => open,
		ML_n    => open,
		VP_n    => open,
		VDA     => open,
		VPA     => open,
		A       => c_addr,
		DI      => c_din,
		DO      => c_dout,
		Regs    => cpu_regs,
		DEBUG   => open,
		NMI_ack => open
	);
	
	mypgmrom: pgmrom port map (
		addr		=> pgmrom_addr(14 downto 0),
		data		=> pgmrom_dout,
		clk		=> clk,
		dn_addr =>dn_addr,
		dn_data =>dn_data,
		dn_wr =>dn_wr
	);
	
	mypgmram: entity work.dpram generic map (11, 8) port map (
		clock_a   => clk,
		address_a => pgmram_addr,
		data_a    => c_dout,
		wren_a    => not pgmram_cs_l and not c_rw_l,
		q_a       => pgmram_dout,
		clock_b   => clk,
		address_b => ram_addr,
		enable_b  => '1',
		q_b       => ram_data
	);

	myavg: avg port map (
		master_ce => master_ce,
		clk => clk,
		clken => cpu_ce,
		cpu_data_in => avg_dout,
		cpu_data_out => c_dout,
		cpu_addr => avgmem_addr(13 downto 0),
		cpu_cs_l => avgmem_cs_l,
		cpu_rw_l => c_rw_l,
		vgrst => not reset_l or avg_rst,
		vggo => avg_go,
		halted => avg_halted,
		xout => analog_x_out,
		yout => analog_y_out,
		zout => analog_z_out,
		rgbout => rgb_out,
		is_dot_out => is_dot_out,
		dbg => avg_dbg,
		dn_addr =>dn_addr,
		dn_data =>dn_data,
		dn_wr =>dn_wr
		
	);

	-- Memory decoding: CPU read
	c_din <= latchin_a	when c_addr(15 downto 11)="10001" else
				latchin_b	when c_addr(15 downto 11)="10000" else
				latchin_c	when c_addr(15 downto 11)="01111" else
				earom_dout	when c_addr(15 downto 11)="01110" else
				pokeyb_dout	when c_addr(15 downto 11)="01101" else
				pokeya_dout	when c_addr(15 downto 11)="01100" else
				avg_dout		when c_addr(15 downto 12)="0101" else
				avg_dout		when c_addr(15 downto 12)="0100" else
				avg_dout		when c_addr(15 downto 12)="0011" else
				avg_dout		when c_addr(15 downto 11)="00101" else
				avg_dout		when c_addr(15 downto 11)="00100" else
				pgmram_dout	when c_addr(15 downto 11)="00000" else
				pgmrom_dout	when c_addr(15)='1' else
				"00000000";

	-- Memory-mapped selects and write strobes
	pokeya_cs_l <= '0' when c_addr(15 downto 11)="01100" else '1';
	pokeyb_cs_l <= '0' when c_addr(15 downto 11)="01101" else '1';
	pgmram_cs_l <= '0' when c_addr(15 downto 11)="00000" else '1';
	avgmem_cs_l <= '0' when c_addr(15 downto 12)="0101" else
						'0' when c_addr(15 downto 12)="0100" else
						'0' when c_addr(15 downto 12)="0011" else
						'0' when c_addr(15 downto 11)="00101" else
						'0' when c_addr(15 downto 11)="00100" else '1';

	-- SP-234, sheets 6A and 6B. P3 ignores A10 and A9. Writes to $8900
	-- latch control at K2 and $8940-$897F latch the address and data at P2 and J2.
	-- Writes always finish before pause. Decode them from the 1.5 MHz enable
	-- so the EAROM save request is independent of the pause decision.
	page_write <= ena_1_5M and reset_l and not c_rw_l when c_addr(15 downto 8) = x"01" else '0';
	page_addr  <= c_addr(7 downto 0);
	write_zero <= '1' when c_dout = x"00" else '0';
	cpu_pc     <= cpu_regs(63 downto 48);
	cpu_acc    <= cpu_regs(4 downto 0);
	ram_swap   <= latchout(2);

	earom_reset   <= not reset_l;
	earom_addr    <= c_addr(5 downto 0);
	earom_din     <= c_dout;
	earom_select  <= ena_1_5M and reset_l and not c_rw_l when c_addr(15 downto 11)="10001" else '0';
	earom_ctrl_wr <= earom_select when c_addr(8 downto 6)="100" else '0';
	earom_wr      <= earom_select when c_addr(8 downto 6)="101" else '0';

	-- Unlike MAME's fixed addresses, P3 on the SP-234 schematic (sheet 6A)
	-- selects GO, RESET and INTACK from A8..A6 on writes to $8800..$8FFF.
	p3_write <= '1' when c_rw_l='0' and c_addr(15 downto 11)="10001" else '0';
	avg_go   <= p3_write when c_addr(8 downto 6)="001" else '0';
	avg_rst  <= p3_write when c_addr(8 downto 6)="010" else '0';
	intack_l <= not p3_write when c_addr(8 downto 6)="011" else '1';
	
	process(clk) begin
		if clk'EVENT and clk='1' then
			if reset_l='0' then
				latchout <= (others => '0');
			elsif cpu_ce = '1' and c_rw_l = '0' and
			      c_addr(15 downto 11) = "10001" and c_addr(8 downto 6) = "000" then
				latchout <= c_dout;
			end if;
		end if;
	end process;

	dbg<=avg_dbg;
	
	-- CPU-to-local address mapping
	pgmrom_addr<=c_addr(15 downto 0);
	avgmem_addr<= c_addr(15 downto 0)-"10000000000000"; -- $2000-based AVG window
	-- On SP-234 sheets 6B and 7A, B6 XORs A10 with bit 2 of R9.
	pgmram_addr(10)<=c_addr(10) xor latchout(2);
	pgmram_addr(9 downto 0)<=c_addr(9 downto 0);
	
	-- SP-234, sheets 5B and 6A. H4 counts falling edges of the 3 kHz
	-- clock. Its high bit clocks K3 on tick 128 and every 256 ticks after.
	-- The CPU waits for this reset when leaving self-test.
	process(clk) begin
		if rising_edge(clk) then
			if reset_h='1' then
				watchdog_count <= (others => '0');
				watchdog_reset <= '0';
			elsif cpu_ce='1' then
				-- MAME ignores writes to $8980, which clear H4 through WDCLR on the
				-- SP-234 schematic (sheet 5B). P3 ignores A10, A9 and A5..A0.
				if c_rw_l='0' and c_addr(15 downto 11)="10001" and c_addr(8 downto 6)="110" then
					watchdog_count <= (others => '0');
				elsif cnt_3khz="000000000" then
					watchdog_count <= watchdog_count + 1;
					if watchdog_count=x"7F" then
						watchdog_reset <= not watchdog_reset;
					end if;
				end if;
			end if;
		end if;
	end process;
	wd_reset <= watchdog_reset;
	reset_l  <= not (reset_h or watchdog_reset or nvram_loading);

	-- CPU input latches
	latchin_c(7)<=cnt_3khz(8);
	latchin_c(6)<=avg_halted;
	latchin_c(5 downto 0)<=input_0(5 downto 0);
	latchin_b(7 downto 0)<=input_3(7 downto 0);
	latchin_a(7 downto 0)<=input_4(7 downto 0);
		

	c_irq_l<=not(irqctr(3) and irqctr(2)); -- Active-low divider IRQ.

	-- Generate the 1.512 MHz CPU enable and service timer/IRQ counters.
	process(clk) begin
		if rising_edge(clk) then
			if master_ce='1' then
				clkdiv<=clkdiv+"001";
				if (clkdiv="000") then
					ena_1_5M<='1';
					cnt_3khz<=cnt_3khz+"000000001";
					if cnt_3KHz="000000000" and intack_l='1' and c_irq_l='1' then
						irqctr<=irqctr+"0001";
					end if;
				else
					ena_1_5M<='0';
				end if;
				if intack_l='0' then
					irqctr<="0000";
				end if;
			end if;
		end if;
	end process;

	  avg_halted_out <= avg_halted;

end Behaviour;


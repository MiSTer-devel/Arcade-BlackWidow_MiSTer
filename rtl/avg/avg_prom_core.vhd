-- Atari Analog Vector Generator (AVG)
-- Original AVG implementation (C) 2012 Jeroen Domburg
-- PROM state machine (C) 2026 Videodr0me
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- The MRA supplies the state PROM. At 1.512 MHz, byte latches and wait
-- states require the matching vector memory response. ST2 marks register strobes.
-- Normalization and binary scaling run on the 12.096 MHz AVG clock.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

entity avg_prom_core is
    Port (  cpu_data_in : out  STD_LOGIC_VECTOR (7 downto 0);
        	cpu_data_out : in  STD_LOGIC_VECTOR (7 downto 0);
        	cpu_addr : in  STD_LOGIC_VECTOR (13 downto 0);
            avg_data_valid : in STD_LOGIC;
        	cpu_rw_l : in  STD_LOGIC;
			vgrst : in STD_LOGIC;
			vggo : in STD_LOGIC;
			halted : out STD_LOGIC;
			xout : out  STD_LOGIC_VECTOR (15 downto 0);
			yout : out  STD_LOGIC_VECTOR (15 downto 0);
        	zout : out  STD_LOGIC_VECTOR (7 downto 0);
        	rgbout : out  STD_LOGIC_VECTOR (2 downto 0);
        	is_dot : out STD_LOGIC;
			clken: in STD_LOGIC;
			master_ce: in STD_LOGIC;
        	clk : in  STD_LOGIC;

			avg_addr_out : out STD_LOGIC_VECTOR(15 downto 0);
			avg_data_in  : in  STD_LOGIC_VECTOR(7 downto 0);

			dn_addr   : in std_logic_vector(7 downto 0);
			dn_data   : in std_logic_vector(7 downto 0);
			dn_wr     : in std_logic
		);
end avg_prom_core;

-- The wrapper inverts A0 for AVG reads of little-endian CPU words.
-- First read:  LATCH 1 takes bits 7..0 as D15..D8, opcode in D15..D13.
-- Second read: LATCH 0 takes bits 7..0 as D7..D0. SVEC uses LATCH 3
-- instead, with intensity in bits 7..5 and X in bits 4..0.
--
-- U is bit D12 of the STAT/SCALE word.
--  Opcode                     Hex      Binary (high byte, low byte)
--    VCTR  (draw long)         0x00     000YYYYY YYYYYYYY  IIIXXXXX XXXXXXXX
--    HALT                      0x20     00100000 00000000
--    SVEC  (draw short)        0x40     010YYYYY IIIXXXXX
--    STAT  (color, U=0)        0x60     0110____ ZZZZ0RGB
--    SCALE (U=1)               0x70     0111_SSS LLLLLLLL
--    CENTER                    0x80     10000000 01000000  (CNTR macro in VGMC16.MAC)
--    JSRL  (call subroutine)   0xA0     101AAAAA AAAAAAAA
--    RTSL  (return)            0xC0     11000000 00000000
--    JMPL  (jump)              0xE0     111AAAAA AAAAAAAA

architecture Behavioral of avg_prom_core is
	type stackarraytype is array (natural range <>) of std_logic_vector(13 downto 0);

	-- ================================================================
	-- State PROM 136002-125 at N4 (SP-234 sheet 8B), 256 x 4 bits.
	--
	-- With HALT and GO low, A7 is high and selects the action page.
	-- A6..A4 carry OP2..OP0 and A3..A0 carry the previous state F3..F0.
	-- Q4..Q1 give the next state. With Q4 high, Q3..Q1 select a latch or strobe.
	--
	--   $8 = LATCH 0  (load DVY low byte)
	--   $9 = LATCH 1  (load DVY high byte + opcode)
	--   $A = LATCH 2  (load DVX low byte)
	--   $B = LATCH 3  (load DVX high byte + intensity)
	--   $C = STROBE 0 (normalize / push PC)
	--   $D = STROBE 1 (scale / SP adjust)
	--   $E = STROBE 2 (load STAT or SCALE, or update PC)
	--   $F = STROBE 3 (GO draw / HALT / CENTER)
	--
	-- VCTR follows $9 $8 $B $A $C $D $F. SVEC skips $8 and $A.
	-- ================================================================
	type prom_array_t is array (0 to 255) of std_logic_vector(3 downto 0);
	signal avg_prom : prom_array_t;

	signal pc: STD_LOGIC_VECTOR(13 downto 0);
	signal instruction: STD_LOGIC_VECTOR(15 downto 0);
	signal operand: STD_LOGIC_VECTOR(15 downto 0);
	signal stack: stackarraytype(3 downto 0);
	signal sp: STD_LOGIC_VECTOR(1 downto 0);
	signal memory_din: STD_LOGIC_VECTOR(7 downto 0);
	signal memory_addr: STD_LOGIC_VECTOR(13 downto 0);

	signal vec_dx: STD_LOGIC_VECTOR(12 downto 0);
	signal vec_dy: STD_LOGIC_VECTOR(12 downto 0);
	signal vec_zero: STD_LOGIC;
	signal vec_draw: STD_LOGIC;
	signal vec_done: STD_LOGIC;
	signal intensity: STD_LOGIC_VECTOR(7 downto 0);
	signal intens_mod: STD_LOGIC_VECTOR(2 downto 0);
	signal rgb: STD_LOGIC_VECTOR(2 downto 0);
	-- E8 latches the linear scale for DAC-08 D9 (SP-234 sheet 10A).
	-- It sets the X and Y reference currents. The vector timer sets the duration.
	signal linear_scale_reg: STD_LOGIC_VECTOR(7 downto 0);
	-- D7 (74LS175) latches DVY10..DVY8 from SCALE. STROBE 1 loads C7
	-- (74LS191) with this count of 0 to 7 extra timer shifts (SP-234 sheet 9A).
	signal bin_scale: STD_LOGIC_VECTOR(2 downto 0);

	signal prom_state: STD_LOGIC_VECTOR(3 downto 0); -- latched feedback F3..F0
	signal op: STD_LOGIC_VECTOR(2 downto 0);          -- current opcode OP2..OP0
	signal halt_flag: STD_LOGIC;
	-- SP-234 sheet 9A. /STOP clears VCTR and CNTR independently of vector
	-- memory access. The drawer's completion releases GO.
	signal go_flag: STD_LOGIC;

	-- STROBE 0 starts normalization. A nonzero binary scale takes over at STROBE 1.
	signal norm_active: STD_LOGIC;
	signal norm_count: STD_LOGIC_VECTOR(3 downto 0);
	-- Four 74LS161 counters time the draw at 12.096 MHz (SP-234 sheet 9A).
	-- Long vectors (VCTR) and CENTER use 15-bit overflow. Short vectors
	-- (SVEC) use low-byte overflow.
	signal hw_timer: STD_LOGIC_VECTOR(14 downto 0);
	signal is_svec: STD_LOGIC;                          -- OP1: '1' for SVEC, '0' for VCTR
	signal binscale_active: STD_LOGIC;
	signal binscale_count: STD_LOGIC_VECTOR(2 downto 0);

	signal prom_addr : std_logic_vector(7 downto 0);
	signal next_state : std_logic_vector(3 downto 0);
begin
	-- All 128 entries on the idle PROM page return zero.
	prom_addr <= (not (halt_flag or go_flag)) & op & prom_state;

	avg_addr_out <= "00" & memory_addr;
	memory_din <= avg_data_in;

	process (clk) begin
		if rising_edge(clk) then
			if dn_wr='1' then
				avg_prom(conv_integer(dn_addr)) <= dn_data(3 downto 0);
			end if;
			next_state <= avg_prom(conv_integer(prom_addr));
		end if;
	end process;

	vectordrawer: entity work.vector_drawer port map (
		clk => clk,
		master_ce => master_ce,
		hw_timer => hw_timer,
		is_svec => is_svec,
		linear_scale => linear_scale_reg,
		rel_x => vec_dx,
		rel_y => vec_dy,
		zero => vec_zero,
		draw => vec_draw,
		done => vec_done,
		is_dot => is_dot,
		xout => xout,
		yout => yout
	);

	-- VGRST halts the sequencer. It accepts VGGO only while halted.
	process (clk)
		variable shift_enable : boolean;
	begin
		if rising_edge(clk) then
			if master_ce='1' then
				vec_zero<='0';
				vec_draw<='0';

				-- The previous done level is still high when a new draw starts.
				if go_flag='1' and vec_done='1' and vec_draw='0' then
					go_flag <= '0';
				end if;
			end if;

			if clken='1' then
				if vgrst='1' then
					pc<="00000000000000";
					instruction<=x"0000";
					operand<=x"0000";
					prom_state<=x"0";
					op<="000";
					halt_flag<='1';
					go_flag<='0';
					norm_active<='0';
					norm_count<="0000";
					sp<="00";
					rgb<="000";
					intensity<=(others=>'0');
					intens_mod<=(others=>'0');
					linear_scale_reg<=(others=>'0');
					bin_scale<="000";
					vec_dx<=(others=>'0');
					vec_dy<=(others=>'0');
					hw_timer<=(others=>'0');
					is_svec<='0';
					binscale_active<='0';
					binscale_count<="000";
					vec_zero<='1';
					vec_draw<='0';
				elsif halt_flag='1' then
					pc<=(others=>'0');
					rgb<="000";
					vec_zero<='1';
					if vggo='1' then
						halt_flag<='0';
						prom_state<=x"0";
						sp<="00";
					end if;

				elsif avg_data_valid='0' and next_state(2)='0' then
					-- SP-234 sheet 8B. ST2 lets register strobes $C..$F run during CPU access.
					null;

				else
					-- The new state selects the action and feeds back on the next lookup.
					if next_state(3)='1' then
						case next_state(2 downto 0) is

							when "001" =>
								-- $9 LATCH 1 loads OP2..OP0 and DVY12..DVY8. It clears the low Y
								-- byte, the X displacement and the intensity modifier.
								instruction(15 downto 8) <= memory_din;
								op <= memory_din(7 downto 5);
								instruction(7 downto 0) <= (others => '0');
								operand(11 downto 0) <= (others => '0');
								operand(12) <= '0';
								intens_mod <= "000";
								pc <= pc + "00000000000001";

							when "000" =>
								-- $8 LATCH 0 loads DVY7..DVY0.
								instruction(7 downto 0) <= memory_din;
								pc <= pc + "00000000000001";

							when "011" =>
								-- $B LATCH 3 loads DVX12..DVX8 and the intensity modifier.
								operand(15 downto 8) <= memory_din;
								pc <= pc + "00000000000001";

							when "010" =>
								-- $A LATCH 2 loads DVX7..DVX0.
								operand(7 downto 0) <= memory_din;
								pc <= pc + "00000000000001";

							when "100" =>
								-- $C STROBE 0 saves the JSRL return address or starts normalization
								-- for VCTR, SVEC and CENTER.
								if op="101" then
									if (sp="00") then stack(0)<=pc; end if;
									if (sp="01") then stack(1)<=pc; end if;
									if (sp="10") then stack(2)<=pc; end if;
									if (sp="11") then stack(3)<=pc; end if;
								else
									if op="000" or op="010" or op="100" then
										norm_active <= '1';
										norm_count <= "0000";
										hw_timer <= (others => '0');
										is_svec <= op(1);
									end if;
								end if;

							when "101" =>
								-- $D STROBE 1 increments SP for JSRL and decrements it for RTSL.
								-- A zero load leaves SCALE inactive. NORM can continue until
								-- either axis reaches its sign limit or $F starts the draw.
								if op="101" then
									sp <= sp + "01";
								elsif op="110" then
									sp <= sp - "01";
								elsif op="000" or op="010" then
									if bin_scale /= "000" then
										norm_active <= '0';
										binscale_active <= '1';
										binscale_count <= "000";
									end if;
								end if;

							when "110" =>
								-- $E STROBE 2 loads STAT or SCALE, or updates the program counter.
								if op="011" then
									if instruction(12)='0' then
										-- STAT uses D7..D4 for intensity and D2..D0 for RGB.
										intensity <= instruction(7 downto 4) & "0000";
										rgb <= instruction(2 downto 0);
									else
										linear_scale_reg <= instruction(7 downto 0);
										bin_scale <= instruction(10 downto 8);
									end if;

								elsif op="101" or op="111" then
									-- JSRL and JMPL convert the 13-bit word address to a byte address by appending zero.
									pc(13 downto 1) <= instruction(12 downto 0);
									pc(0) <= '0';
								elsif op="110" then
									-- RTSL reads the entry selected after STROBE 1 decremented SP.
									if (sp="00") then pc<=stack(0); end if;
									if (sp="01") then pc<=stack(1); end if;
									if (sp="10") then pc<=stack(2); end if;
									if (sp="11") then pc<=stack(3); end if;
								end if;

							when "111" =>
								-- $F STROBE 3 starts a vector, halts the AVG or centers the beam.
								if op="000" or op="010" then
									norm_active <= '0';
									vec_dy <= instruction(12 downto 0);
									vec_dx <= operand(12 downto 0);
									intens_mod <= operand(15 downto 13);
									vec_draw <= '1';
									go_flag <= '1';
								elsif op="001" then
									halt_flag <= '1';
								elsif op="100" then
									-- CENTER follows $9 $8 $C $F, skipping binary scaling.
									-- $C starts normalizing DVY to preload the 15-bit timer.
									-- $F starts a blank draw at the origin with zero displacement.
									-- CNTR ($8040) reaches the sign limit after five shifts,
									-- leaving 1024 draw clocks.
									-- For $8000, the eight master clocks from $C to $F leave
									-- 128 draw clocks. ST2 allows both strobes during CPU access.
									norm_active <= '0';
									vec_dx <= (others => '0');
									vec_dy <= (others => '0');
									intens_mod <= "000";
									vec_zero <= '1';
									vec_draw <= '1';
									go_flag <= '1';
								end if;

							when others => null;
						end case;
					end if;

					prom_state <= next_state;

				end if;
			end if;

			-- A sampled reset takes priority over both timer shifts.
			shift_enable := master_ce='1' and not (clken='1' and vgrst='1');

			-- Normalization timing on the SP-234 schematic (sheets 8A and 9A) differs
			-- from MAME's STROBE 0 loop. Each master clock shifts X and Y left
			-- and shifts a one into the high end of the timer. The shorter
			-- draw compensates for the doubled deflection rate.
			if shift_enable and norm_active='1' then
				-- If bits 12 and 11 differ, the next shift would change the sign.
				-- The 15-shift limit also bounds normalization of zero vectors.
				if instruction(12) /= instruction(11)
				   or operand(12) /= operand(11)
				   or norm_count >= "1111" then
					norm_active <= '0';
					-- SVEC retains only the low eight timer bits.
					if is_svec='1' then
						hw_timer(14 downto 8) <= (others => '0');
					end if;
				else
					instruction(12 downto 1) <= instruction(11 downto 0);
					instruction(0) <= '0';
					operand(12 downto 1) <= operand(11 downto 0);
					operand(0) <= '0';
					-- SVEC shifts a one directly into bit 7 of its eight-bit timer.
					hw_timer(14) <= '1';
					hw_timer(13 downto 8) <= hw_timer(14 downto 9);
					if is_svec='1' then
						hw_timer(7) <= '1';
					else
						hw_timer(7) <= hw_timer(8);
					end if;
					hw_timer(6 downto 0) <= hw_timer(7 downto 1);
					norm_count <= norm_count + "0001";
				end if;
			end if;

			-- Unlike MAME's STROBE 1 loop, the 74LS191 on the SP-234 schematic
			-- (sheet 9A) counts one shift per master clock. Up to seven shifts
			-- fit between $D and $F. Each halves the remaining draw time,
			-- rounding up, with X and Y held fixed.
			if shift_enable and binscale_active='1' then
				if binscale_count >= bin_scale then
					binscale_active <= '0';
					if is_svec='1' then
						hw_timer(14 downto 8) <= (others => '0');
					end if;
				else
					hw_timer(14) <= '1';
					hw_timer(13 downto 8) <= hw_timer(14 downto 9);
					if is_svec='1' then
						hw_timer(7) <= '1';
					else
						hw_timer(7) <= hw_timer(8);
					end if;
					hw_timer(6 downto 0) <= hw_timer(7 downto 1);
					binscale_count <= binscale_count + "001";
				end if;
			end if;

		end if;
	end process;

	process (clk) begin
		if clk'event and clk='1' then
			memory_addr <= pc;
			cpu_data_in <= x"00";
		end if;
	end process;

	halted <= halt_flag;

	-- Modifier 1 selects STAT intensity. Other values select multiples of 32.
	zout <= intensity when intens_mod="001" else intens_mod & "00000";

	rgbout <= rgb;
end Behavioral;

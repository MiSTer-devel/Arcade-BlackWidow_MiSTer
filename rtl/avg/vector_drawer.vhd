-- Atari AVG vector drawer.
-- Beam timing and X/Y integration rewritten by Videodr0me, 2026.
-- (C) 2012 Jeroen Domburg (jeroen AT spritesmods.com)
--
-- Receives normalized DVX/DVY, timer state, and linear scale from
-- avg_prom_core, then emits signed 16-bit coordinates and a dot tag.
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





library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

entity vector_drawer is
    Port ( clk : in  STD_LOGIC;
           master_ce: in STD_LOGIC;
           hw_timer : in  STD_LOGIC_VECTOR (14 downto 0);
           is_svec : in STD_LOGIC;
           linear_scale : in STD_LOGIC_VECTOR (7 downto 0);
           rel_x : in  STD_LOGIC_VECTOR (12 downto 0);
           rel_y : in  STD_LOGIC_VECTOR (12 downto 0);
           zero: in STD_LOGIC;
           draw : in  STD_LOGIC;
           done : out STD_LOGIC;
           is_dot : out STD_LOGIC;
           xout: out STD_LOGIC_VECTOR(15 downto 0);
           yout: out STD_LOGIC_VECTOR(15 downto 0)
     );
end vector_drawer;

architecture Behavioral of vector_drawer is
    -- The upper 16 bits give signed eighths of a deflection unit.
    signal xpos: STD_LOGIC_VECTOR(33 downto 0);
    signal ypos: STD_LOGIC_VECTOR(33 downto 0);
    signal normrel_x : STD_LOGIC_VECTOR (12 downto 0);
    signal normrel_y : STD_LOGIC_VECTOR (12 downto 0);
    -- Draw duration in 12.096 MHz master-clock cycles.
    -- VCTR (OP1=0): (0x8000 - hw_timer), up to 32768 master clocks
    -- SVEC (OP1=1): (0x100 - hw_timer[7:0]), up to 256 master clocks
    signal draw_target : STD_LOGIC_VECTOR (15 downto 0);
    signal itsdone: std_logic;
    signal draw_counter: STD_LOGIC_VECTOR(15 downto 0);
    -- Unlike MAME's endpoint calculation, the drawer adds one step per
    -- draw clock to model the X and Y integrators (SP-234 schematic, sheets 10A and 10B).
    signal scale_factor : STD_LOGIC_VECTOR(8 downto 0);

    signal step_x_full : STD_LOGIC_VECTOR(22 downto 0);
    signal step_y_full : STD_LOGIC_VECTOR(22 downto 0);
begin

    is_dot <= '1' when (rel_x = "0000000000000" and rel_y = "0000000000000") else '0';

    -- The fixed-point step is (256 - linear_scale)/256 of full speed.
    -- At $FF the beam still moves at 1/256 speed.
    scale_factor <= (('0' & (linear_scale xor x"FF")) + 1);

    step_x_full <= SIGNED(normrel_x) * UNSIGNED(scale_factor);
    step_y_full <= SIGNED(normrel_y) * UNSIGNED(scale_factor);

    process(clk)
    begin
        if rising_edge(clk) then
            if master_ce='1' then
                -- CENTER asserts both zero and draw to start the timer at the origin.
                if zero='1' then
                    xpos<=(others=>'0');
                    ypos<=(others=>'0');
                    if draw='1' then
                        normrel_x<=rel_x;
                        normrel_y<=rel_y;
                        if is_svec='1' then
                            draw_target <= x"0100" - (x"00" & hw_timer(7 downto 0));
                        else
                            draw_target <= x"8000" - ('0' & hw_timer);
                        end if;
                        draw_counter<=(others=>'0');
                        itsdone<='0';
                    else
                        normrel_x<=(others=>'0');
                        normrel_y<=(others=>'0');
                        draw_counter<=(others=>'0');
                        draw_target<=(others=>'0');
                        itsdone<='0';
                    end if;

                elsif itsdone='1' then
                    if draw='1' then
                        itsdone<='0';
                        normrel_x<=rel_x;
                        normrel_y<=rel_y;
                        if is_svec='1' then
                            draw_target <= x"0100" - (x"00" & hw_timer(7 downto 0));
                        else
                            draw_target <= x"8000" - ('0' & hw_timer);
                        end if;
                        draw_counter<=(others=>'0');
                    end if;
                else
                    if draw_counter >= draw_target then
                        itsdone<='1';
                    else
                        xpos<=xpos+sxt(step_x_full, xpos'length);
                        ypos<=ypos+sxt(step_y_full, ypos'length);
                    end if;
                    draw_counter <= draw_counter + 1;
                end if;
            end if;
        end if;
    end process;
    done <= itsdone;

    -- Keep the full excursion through zoom and rotation. The framebuffer
    -- bounds check discards offscreen samples without drawing an edge.
    xout <= xpos(33 downto 18);
    yout <= ypos(33 downto 18);
end Behavioral;

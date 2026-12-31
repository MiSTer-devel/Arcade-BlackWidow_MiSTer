-- Black Widow arcade hardware implemented in an FPGA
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


library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

use work.pkg_bwidow.all;

entity vecrom is
    Port ( addr : in  STD_LOGIC_VECTOR (13 downto 0);
           data : out  STD_LOGIC_VECTOR (7 downto 0);
           clk : in  STD_LOGIC;
			  dn_addr           : in 	std_logic_vector(15 downto 0);
			  dn_data         	 : in 	std_logic_vector(7 downto 0);
			  dn_wr				 : in 	std_logic			  
			  );
end vecrom;

architecture Behavioral of vecrom is
	signal dataa: 		std_logic_vector(7 downto 0);
	signal datab: 		std_logic_vector(7 downto 0);
	signal datac: 		std_logic_vector(7 downto 0);
	signal datad: 		std_logic_vector(7 downto 0);
	
	signal rom_va_cs: std_logic;
   signal rom_vb_cs: std_logic;
   signal rom_vc_cs: std_logic;
   signal rom_vd_cs: std_logic;

begin

-- The MRA repeats the first 2 KiB ROM in the $6000 download slot.
-- CPU addresses $2000-$27FF select vector RAM. ROM starts at $2800.


rom_va_cs <= '1' when dn_addr(15 downto 12) = "0110"     else '0';
rom_vb_cs <= '1' when dn_addr(15 downto 12) = "0111"     else '0';
rom_vc_cs <= '1' when dn_addr(15 downto 12) = "1000"     else '0';
rom_vd_cs <= '1' when dn_addr(15 downto 12) = "1001"     else '0';

roma : entity work.dpram generic map (12,8)
port map
(
	clock_a   => clk,
	wren_a    => dn_wr and rom_va_cs,
	address_a => dn_addr(11 downto 0),
	data_a    => dn_data,

	clock_b   => clk,
	address_b => addr(11 downto 0),
	q_b       => dataa
);	  
romb : entity work.dpram generic map (12,8)
port map
(
	clock_a   => clk,
	wren_a    => dn_wr and rom_vb_cs,
	address_a => dn_addr(11 downto 0),
	data_a    => dn_data,

	clock_b   => clk,
	address_b => addr(11 downto 0),
	q_b       => datab
);	  
romc : entity work.dpram generic map (12,8)
port map
(
	clock_a   => clk,
	wren_a    => dn_wr and rom_vc_cs,
	address_a => dn_addr(11 downto 0),
	data_a    => dn_data,

	clock_b   => clk,
	address_b => addr(11 downto 0),
	q_b       => datac
);	  
romd : entity work.dpram generic map (12,8)
port map
(
	clock_a   => clk,
	wren_a    => dn_wr and rom_vd_cs,
	address_a => dn_addr(11 downto 0),
	data_a    => dn_data,

	clock_b   => clk,
	address_b => addr(11 downto 0),
	q_b       => datad
);	  

	data <=	dataa	when addr(13 downto 12)="00" else
				datab when addr(13 downto 12)="01" else 
				datac when addr(13 downto 12)="10" else 
				datad when addr(13 downto 12)="11"
				else "00000000";
end Behavioral;


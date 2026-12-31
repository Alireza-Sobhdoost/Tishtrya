-- Copyright 2026 Alireza Sobhdoost
-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity memory_debug is
    port (
        CLOCK_50 : in std_logic;
        KEY      : in std_logic_vector(0 downto 0);
        SW       : in std_logic_vector(7 downto 0);
        LEDR     : out std_logic_vector(7 downto 0);
        data_out : out std_logic_vector(15 downto 0);
        tag_out  : out std_logic_vector(8 downto 0)
    );
end entity;

architecture rtl of memory_debug is
    type data_ram_t is array (0 to 255) of std_logic_vector(15 downto 0);
    type tag_ram_t is array (0 to 15) of std_logic_vector(8 downto 0);
    signal data_ram : data_ram_t := (
        0 => x"CAFE", 1 => x"1234", 2 => x"BEEF", 3 => x"0042",
        16#40# => x"ABCD", 16#A5# => x"F00D", 16#FF# => x"55AA",
        others => x"0000"
    );
    -- A second memory shows how tag/valid bits can be stored in a separate array.
    signal tag_ram : tag_ram_t := (
        0 => '1' & x"2C", 1 => '0' & x"7E", others => (others => '0')
    );
    signal write_meta, write_sync, write_prev : std_logic := '0';
    signal data_q : std_logic_vector(15 downto 0) := (others => '0');
    signal tag_q : std_logic_vector(8 downto 0) := (others => '0');
begin
    process (CLOCK_50)
        variable address : natural range 0 to 255;
        variable tag_address : natural range 0 to 15;
    begin
        if rising_edge(CLOCK_50) then
            write_meta <= not KEY(0);
            write_sync <= write_meta;
            write_prev <= write_sync;
            address := to_integer(unsigned(SW));
            tag_address := to_integer(unsigned(SW(3 downto 0)));
            if write_sync = '1' and write_prev = '0' then
                data_ram(address) <= x"A5" & SW;
                tag_ram(tag_address) <= '1' & SW;
            end if;
            data_q <= data_ram(address);
            tag_q <= tag_ram(tag_address);
        end if;
    end process;
    data_out <= data_q;
    tag_out <= tag_q;
    LEDR <= data_q(7 downto 0);
end architecture;

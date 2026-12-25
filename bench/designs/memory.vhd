-- 1024 x 32 memory with one write port and one registered read port.
-- Reading the address being written returns the old value.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dut is
  port (
    clk  : in  std_logic;
    rst  : in  std_logic;
    stim : in  std_logic_vector(31 downto 0);
    q    : out std_logic_vector(31 downto 0)
  );
end entity;

architecture rtl of dut is
  type ram_t is array (0 to 1023) of std_logic_vector(31 downto 0);
  signal ram   : ram_t := (others => (others => '0'));
  signal rdata : std_logic_vector(31 downto 0) := (others => '0');
begin
  process (clk)
  begin
    if rising_edge(clk) then
      if stim(31) = '1' then
        ram(to_integer(unsigned(stim(9 downto 0)))) <= stim;
      end if;
      rdata <= ram(to_integer(unsigned(stim(19 downto 10))));
    end if;
  end process;
  q <= rdata;
end architecture;

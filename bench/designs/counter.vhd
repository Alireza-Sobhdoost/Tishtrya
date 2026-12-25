-- Counter with enable and load.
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
  signal count : unsigned(31 downto 0);
begin
  process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        count <= (others => '0');
      elsif stim(7 downto 0) = x"5A" then
        count <= unsigned(stim);
      elsif stim(0) = '1' then
        count <= count + 1;
      end if;
    end if;
  end process;
  q <= std_logic_vector(count);
end architecture;

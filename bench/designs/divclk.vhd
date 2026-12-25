-- A clock made by logic: clk / 2 drives a second counter, and data crosses
-- from one clock to the other in both directions.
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
  signal clk2         : std_logic := '0';
  signal fast, back   : unsigned(15 downto 0);
  signal slow, sample : unsigned(15 downto 0);
begin
  process (clk)
  begin
    if rising_edge(clk) then
      clk2 <= not clk2;
      if rst = '1' then
        fast <= (others => '0');
        back <= (others => '0');
      else
        fast <= fast + unsigned(stim(3 downto 0));
        back <= slow;
      end if;
    end if;
  end process;

  process (clk2, rst)
  begin
    if rst = '1' then
      slow   <= (others => '0');
      sample <= (others => '0');
    elsif rising_edge(clk2) then
      slow   <= slow + 1;
      sample <= fast;
    end if;
  end process;

  q <= std_logic_vector(sample xor slow) & std_logic_vector(back);
end architecture;

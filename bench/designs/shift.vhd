-- The same chain twice: as wires (no delay) and as registers (one clock each).
-- An engine that updates registers in place gets the second one wrong.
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
  signal w1, w2, w3, w4 : std_logic_vector(15 downto 0);
  signal r1, r2, r3, r4 : std_logic_vector(15 downto 0);
begin
  -- Written backwards on purpose: the order must not matter.
  w4 <= w3;
  w3 <= w2;
  w2 <= w1;
  w1 <= stim(15 downto 0);

  process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        r1 <= (others => '0');
        r2 <= (others => '0');
        r3 <= (others => '0');
        r4 <= (others => '0');
      else
        r1 <= stim(15 downto 0);
        r2 <= r1;
        r3 <= r2;
        r4 <= r3;
      end if;
    end if;
  end process;

  q <= r4 & w4;
end architecture;

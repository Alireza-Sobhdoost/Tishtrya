-- Registers that load a value without waiting for a clock: with a clock made by logic,
-- with an enable, from each other, and without any clock (a latch).  Their start values
-- must arrive too.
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
  signal clk2    : std_logic := '0';
  signal steps   : unsigned(7 downto 0) := x"00";
  signal slow    : unsigned(7 downto 0) := x"A5";
  signal chosen  : unsigned(7 downto 0) := x"3C";
  signal kept    : unsigned(7 downto 0) := x"0F";
  signal chained : unsigned(7 downto 0) := x"96";
begin
  process (clk)
  begin
    if rising_edge(clk) then
      clk2 <= not clk2;
      if rst = '1' then
        steps <= (others => '0');
      else
        steps <= steps + 1;
      end if;
    end if;
  end process;

  process (clk2, stim, steps)
  begin
    if stim(1 downto 0) = "00" then
      slow <= unsigned(stim(9 downto 2)) xor steps;
    elsif rising_edge(clk2) then
      slow <= slow + 3;
    end if;
  end process;

  process (clk, stim)
  begin
    if stim(10) = '0' then
      chosen <= unsigned(stim(18 downto 11));
    elsif rising_edge(clk) then
      if stim(19) = '1' then
        chosen <= chosen - 1;
      end if;
    end if;
  end process;

  -- Loads from another one that loads.
  process (clk, stim, slow)
  begin
    if stim(21 downto 20) = "11" then
      chained <= slow;
    elsif rising_edge(clk) then
      chained <= chained + chosen;
    end if;
  end process;

  -- A latch: a load without any clock.
  process (stim)
  begin
    if stim(23 downto 22) = "10" then
      kept <= unsigned(stim(31 downto 24));
    end if;
  end process;

  -- With "not", every register keeps its own name and start value in Verilog.
  q <= not std_logic_vector(steps & slow & (chosen xor kept) & chained);
end architecture;

-- Eight 18x18 multiply-accumulate units: DSP block candidates.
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
  constant N : positive := 8;
  type coef_t is array (0 to N - 1) of signed(17 downto 0);
  type acc_t is array (0 to N - 1) of signed(47 downto 0);
  signal x   : coef_t;
  signal acc : acc_t;
begin
  process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        x   <= (others => (others => '0'));
        acc <= (others => (others => '0'));
      else
        x(0) <= signed(stim(17 downto 0));
        for i in 1 to N - 1 loop
          x(i) <= x(i - 1);
        end loop;
        for i in 0 to N - 1 loop
          acc(i) <= acc(i) + x(i) * signed(stim(31 downto 14));
        end loop;
      end if;
    end if;
  end process;

  process (acc)
    variable v : std_logic_vector(31 downto 0);
  begin
    v := (others => '0');
    for i in 0 to N - 1 loop
      v := v xor std_logic_vector(acc(i)(47 downto 16)) xor std_logic_vector(acc(i)(31 downto 0));
    end loop;
    q <= v;
  end process;
end architecture;

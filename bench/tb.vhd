-- Runs any design in designs/ for CYCLES clocks with a fixed pseudo-random
-- stimulus and prints a hash of its output on every clock.  verilator_main.cpp
-- does exactly the same, so equal hashes mean equal outputs on every clock.
--
-- With TRACE set, every output is also written to that file, one per line.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb is
  generic (
    CYCLES : natural := 1000;
    TRACE  : string  := ""
  );
end entity;

architecture sim of tb is
  signal clk  : std_logic := '0';
  signal rst  : std_logic := '1';
  signal stim : std_logic_vector(31 downto 0) := x"00000001";
  signal q    : std_logic_vector(31 downto 0);
begin
  dut : entity work.dut port map (clk => clk, rst => rst, stim => stim, q => q);

  process
    variable s : unsigned(31 downto 0) := x"00000001";
    variable h : unsigned(31 downto 0) := (others => '0');
    file f     : text;
    variable l : line;
  begin
    if TRACE /= "" then
      file_open(f, TRACE, write_mode);
    end if;
    for i in 0 to CYCLES - 1 loop
      -- inputs change while the clock is low
      if i < 4 then
        rst <= '1';
      else
        rst <= '0';
      end if;
      stim <= std_logic_vector(s);
      wait for 10 ns;
      -- outputs are read just before the rising edge; the first 4 clocks are
      -- reset, where registers may still be undefined
      if i >= 4 then
        assert not is_x(q) report "undefined output in clock " & integer'image(i) severity failure;
        h := rotate_left(h, 5) xor unsigned(q);
        if TRACE /= "" then
          hwrite(l, q);
          writeline(f, l);
        end if;
      end if;
      clk <= '1';
      wait for 10 ns;
      clk <= '0';
      -- xorshift32
      s := s xor shift_left(s, 13);
      s := s xor shift_right(s, 17);
      s := s xor shift_left(s, 5);
    end loop;
    write(l, string'("hash "));
    hwrite(l, std_logic_vector(h));
    writeline(output, l);
    wait;
  end process;
end architecture;

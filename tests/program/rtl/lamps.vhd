-- Shows the four lines of program.data on eight lights, one after the other.  The file is
-- not in this folder but in the one above, as in many projects with a processor.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity lamps is
  port (clk : in std_logic; led : out std_logic_vector(7 downto 0));
end entity;

architecture rtl of lamps is
  type program_t is array (0 to 3) of bit_vector(7 downto 0);

  impure function load(name : string) return program_t is
    file from : text open read_mode is name;
    variable l : line;
    variable p : program_t;
  begin
    for i in program_t'range loop
      readline(from, l);
      read(l, p(i));
    end loop;
    return p;
  end function;

  signal program : program_t := load("program.data");
  signal at : unsigned(1 downto 0) := "00";
begin
  process (clk)
  begin
    if rising_edge(clk) then
      at <= at + 1;
      led <= to_stdlogicvector(program(to_integer(at)));
    end if;
  end process;
end architecture;

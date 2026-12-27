-- Logic that feeds itself without a clock while `go` is 1.  There is no right answer, so
-- scripts/netlist.sh must refuse it and say where it is.
library ieee;
use ieee.std_logic_1164.all;

entity dut is
    port (go, a : in std_logic; q : out std_logic);
end;

architecture rtl of dut is
    signal x : std_logic;
begin
    x <= not x when go = '1' else a;
    q <= x;
end;

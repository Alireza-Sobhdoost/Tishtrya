-- A register that feeds itself without a clock while `go` is 0, as some games do to get
-- a random number.  Tishtrya makes one step per clock of the board.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dut is
    port (clk, go : in std_logic; q : out unsigned(7 downto 0));
end;

architecture rtl of dut is
    signal x : unsigned(7 downto 0) := x"00";
begin
    process (clk, go, x) begin
        if go = '0' then
            x <= x + 1;
        elsif rising_edge(clk) then
            x <= x + 16;
        end if;
    end process;
    q <= x;
end;

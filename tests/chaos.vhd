-- Its register `s` changes on every clock, and there is no formula for it.  Predictions
-- that jump over clocks are wrong here, and tishtrya must notice that and stop jumping.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dut is
    port (clk : in std_logic; q : out unsigned(63 downto 0));
end;

architecture rtl of dut is
    signal s : unsigned(63 downto 0) := x"0000000000000001";
begin
    process (clk) begin
        if rising_edge(clk) then
            s <= resize(s * s + (s srl 23) + 12345, 64);
        end if;
    end process;
    q <= s;
end;

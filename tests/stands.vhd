-- "count" never counts: an edge of "tick" is never in the same moment as an edge of "clk".
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity stands is
    port (clk : in std_logic; led : out std_logic_vector(3 downto 0));
end;

architecture rtl of stands is
    signal tick : std_logic := '0';
    signal count : unsigned(3 downto 0) := "0000";
begin
    process (clk)
    begin
        if rising_edge(clk) then
            tick <= not tick;
            if rising_edge(tick) then
                count <= count + 1;
            end if;
        end if;
    end process;
    led <= std_logic_vector(count);
end;

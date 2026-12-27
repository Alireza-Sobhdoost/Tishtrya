library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.lamp_types.all;

entity counter is
    port (clk : in std_logic; stop : in std_logic; number : out count_t);
end;

architecture rtl of counter is
    signal n : count_t := (others => '0');
begin
    process (clk) begin
        if rising_edge(clk) and stop = '0' then
            n <= n + 1;
        end if;
    end process;
    number <= n;
end;

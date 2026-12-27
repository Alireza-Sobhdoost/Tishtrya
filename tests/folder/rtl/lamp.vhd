-- A design whose parts lie in other folders than itself, for the test of the window.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.lamp_types.all;

entity Lamp is
    port (clk : in std_logic; btn : in std_logic; led : out std_logic_vector(3 downto 0));
end;

architecture rtl of Lamp is
    signal number : count_t;
begin
    c : entity work.counter port map (clk => clk, stop => btn, number => number);
    led <= std_logic_vector(number(count_t'high downto count_t'high - 3));
end;

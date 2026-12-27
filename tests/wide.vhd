-- A counter, a flag and a wide register that all depend on each other, like the clock of
-- a game, "game over" and the array of balls.  Together they are too wide for a formula,
-- but the counter alone has one.  `dice` depends on all of them.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dut is
    port (clk : in std_logic; q : out std_logic_vector(7 downto 0));
end;

architecture rtl of dut is
    signal beat  : unsigned(19 downto 0) := (others => '0');
    signal balls : std_logic_vector(69 downto 0) := (0 => '1', others => '0');
    signal over  : std_logic := '0';
    signal dice  : std_logic_vector(7 downto 0) := "11010011";
begin
    process (clk)
    begin
        if rising_edge(clk) then
            if over = '0' then
                beat <= beat + 1;
                dice <= dice(6 downto 0) & (dice(7) xor dice(5));
                if beat = 1000000 then
                    beat <= (others => '0');
                    balls <= balls(68 downto 0) & dice(0);
                    -- never in this test, but nobody can know that
                    if unsigned(balls) = 0 then over <= '1'; end if;
                end if;
            end if;
        end if;
    end process;
    q <= dice xor balls(7 downto 0) xor std_logic_vector(beat(19 downto 12));
end;

-- A register whose old value never matters (dx), next to three that look alike but
-- matter: `last` is drawn where there is no ball, `sum` adds to itself, and `keep` goes
-- to an output.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dut is
    port (clk : in std_logic; stop : in std_logic; colour : out unsigned(7 downto 0); shown : out unsigned(9 downto 0));
end;

architecture rtl of dut is
    type places is array (0 to 3) of unsigned(9 downto 0);
    signal ball  : places := (to_unsigned(20, 10), to_unsigned(300, 10), to_unsigned(310, 10), to_unsigned(700, 10));
    signal there : std_logic_vector(0 to 3) := "1011";
    signal x     : unsigned(9 downto 0) := (others => '0');
    signal slow  : unsigned(15 downto 0) := (others => '0');
    signal keep  : unsigned(9 downto 0) := (others => '0');
    signal total : unsigned(7 downto 0) := (others => '0');
begin
    process (clk)
        variable dx, last : unsigned(9 downto 0) := (others => '0');
        variable sum      : unsigned(7 downto 0) := (others => '0');
    begin
        if rising_edge(clk) then
            x <= x + 1;
            slow <= slow + 1;
            if slow = 0 and stop = '0' then
                ball(1) <= ball(1) + 7;
                there <= there(1 to 3) & there(0);
            end if;
            colour <= last(7 downto 0);
            for i in ball'range loop
                if there(i) = '1' and x >= ball(i) and x < 900 then
                    dx := x - ball(i);
                    if dx < 16 then
                        colour <= dx(3 downto 0) & to_unsigned(i, 4);
                        last := dx + ball(i);
                        sum := sum + dx(7 downto 0);
                        exit;
                    end if;
                end if;
            end loop;
            total <= sum;
            if x = 5 then
                keep <= x + slow(9 downto 0);
            end if;
        end if;
    end process;
    shown <= keep + total;
end;

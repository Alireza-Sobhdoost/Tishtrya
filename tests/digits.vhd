-- Four digits that share their wires.  To make it hard, all digits are dark between two
-- turns, and the segments change one clock after the digit.  Shows "-C0n", where n counts
-- the first four presses of `btn`.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dut is
    port (
        clk : in std_logic;
        btn : in std_logic;
        seg : out std_logic_vector(7 downto 0);
        an : out std_logic_vector(3 downto 0));
end;

architecture rtl of dut is
    signal time : unsigned(9 downto 0) := (others => '0');
    signal presses : unsigned(1 downto 0) := "00";
    signal old : std_logic := '0';
    signal turn : unsigned(1 downto 0);
begin
    turn <= time(9 downto 8);
    process (clk)
    begin
        if rising_edge(clk) then
            time <= time + 1;
            old <= btn;
            if btn = '1' and old = '0' then
                presses <= presses + 1;
            end if;
            an <= "1111";
            if time(7 downto 0) < 200 then
                an(to_integer(turn)) <= '0';
            end if;
            case turn is
                when "00" =>
                    case presses is
                        when "00" => seg <= "11000000";
                        when "01" => seg <= "11111001";
                        when "10" => seg <= "10100100";
                        when others => seg <= "10110000";
                    end case;
                when "01" => seg <= "11000000";
                when "10" => seg <= "01000110"; -- with the point
                when others => seg <= "10111111";
            end case;
            if time(7 downto 0) = 0 then
                seg <= x"00"; -- wrong for one clock, which nobody sees
            end if;
        end if;
    end process;
end;

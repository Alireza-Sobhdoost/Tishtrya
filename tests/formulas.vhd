-- One register for every kind of formula in src/formulas.zig, and some that make
-- it hard: a wrap in the middle of a jump, counting down, one waiting for another.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dut is
    port (clk, rst, fast : in std_logic;
          q : out std_logic_vector(31 downto 0));
end entity;

architecture rtl of dut is
    signal half   : std_logic;
    signal column : unsigned(9 downto 0);
    signal line   : unsigned(8 downto 0);
    signal ball   : unsigned(9 downto 0);
    signal right  : std_logic;
    signal random : std_logic_vector(31 downto 0);
    signal short  : std_logic_vector(6 downto 0);
    signal timer  : unsigned(23 downto 0);
    signal ticks  : unsigned(7 downto 0);
    signal down   : unsigned(26 downto 0);
    signal free   : unsigned(24 downto 0);
    signal steps  : unsigned(5 downto 0);
    signal slow   : unsigned(23 downto 0);
    signal dice   : std_logic_vector(22 downto 0);
    signal coin   : std_logic_vector(4 downto 0);
begin
    process (clk)
    begin
        if rising_edge(clk) then
            half <= not half;
            random <= random(30 downto 0) & not (random(31) xor random(21) xor random(1) xor random(0));
            short <= short(5 downto 0) & (short(6) xor short(5));
            -- a timer, and a counter that waits for it
            if timer >= 99999 then
                timer <= (others => '0');
                ticks <= ticks + 1;
            else
                timer <= timer + 1;
            end if;
            -- moves in every clock, but stops now and then because of another one
            if ticks(1 downto 0) /= 3 then
                coin <= coin(3 downto 0) & (coin(4) xor coin(2));
            end if;
            -- counts down; the button changes how fast
            if down < 7 then
                down <= to_unsigned(1234567, 27);
            elsif fast = '1' then
                down <= down - 7;
            else
                down <= down - 1;
            end if;
            -- one bit of a counter decides about another one
            free <= free + 1;
            if free(16 downto 0) = 5 then
                steps <= steps + 3;
            end if;
            -- a screen of 250 x 100, and something that moves once per picture
            if half = '1' then
                -- a timer and a random generator at half the speed
                if slow = 77776 then slow <= (others => '0'); else slow <= slow + 1; end if;
                dice <= dice(21 downto 0) & (dice(22) xor dice(17));
                if column = 249 then
                    column <= (others => '0');
                    if line = 99 then
                        line <= (others => '0');
                        if ball = 500 then right <= '0'; end if;
                        if ball = 1 then right <= '1'; end if;
                        if right = '1' then ball <= ball + 1; else ball <= ball - 1; end if;
                    else
                        line <= line + 1;
                    end if;
                else
                    column <= column + 1;
                end if;
            end if;
            if rst = '1' then
                half <= '0'; right <= '1';
                column <= (others => '0'); line <= (others => '0');
                ball <= to_unsigned(10, 10);
                random <= x"DACA2AFB"; short <= "0000001";
                timer <= (others => '0'); ticks <= (others => '0');
                down <= to_unsigned(1000, 27);
                free <= (others => '0'); steps <= (others => '0');
                slow <= (others => '0'); dice <= (0 => '1', others => '0');
                coin <= "00001";
            end if;
        end if;
    end process;

    q <= random xor std_logic_vector(resize(timer & ticks, 32)) xor std_logic_vector(resize(down & "00000", 32))
         xor std_logic_vector(ball & line & column & "000") xor std_logic_vector(steps & free & half)
         xor std_logic_vector(resize(slow, 32)) xor (dice & "000000000")
         xor std_logic_vector(resize(unsigned(coin & "00000000"), 32))
         xor (short & "0000000000000000000000000");
end architecture;

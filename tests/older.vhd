-- What many projects contain and FPGA tools accept: old packages, code that is only
-- right in VHDL-93, a latch that does nothing, x**2, two-way ports that are not used,
-- and segments with pins of their own.
library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_unsigned.all;
use ieee.numeric_std.all;

entity dut is
    port (
        clk   : in std_logic;
        rst_n : in std_logic;
        sda   : inout std_logic;
        an    : out std_logic_vector(1 downto 0);
        seg_a, seg_b, seg_c, seg_d, seg_e, seg_f, seg_g : out std_logic
    );
end;

architecture rtl of dut is
    type rows is array (0 to 1) of std_logic_vector(0 to 7);
    constant row : rows := ("0000" & "0111", "0100" & "1111"); -- 7 and 3
    signal count : std_logic_vector(3 downto 0) := "0000";
    signal x : integer range 0 to 15 := 0;
    signal forgotten : std_logic; -- nothing reads it
    signal lit : std_logic_vector(0 to 7);
begin
    process (clk, rst_n)
        variable flag : bit := '0';
    begin
        if rst_n = '0' then
            count <= "0000";
            flag := '1';
        elsif rising_edge(clk) then
            if flag = '1' then
                count <= count + 1;
            end if;
        end if;
    end process;
    x <= to_integer(unsigned(count));
    forgotten <= count(0);
    an <= "10" when count(3) = '0' else "01";
    -- Always true: (x - 7)**2 is at most 64.
    lit <= row(to_integer(unsigned(count(3 downto 3)))) when (x - 7) ** 2 <= 64 else x"00";
    seg_a <= not lit(7);
    seg_b <= not lit(6);
    seg_c <= not lit(5);
    seg_d <= not lit(4);
    seg_e <= not lit(3);
    seg_f <= not lit(2);
    seg_g <= not lit(1);
end;

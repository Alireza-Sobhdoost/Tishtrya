-- A design that rests most of the time.  Now and then it opens one of three groups of
-- registers, each register with a condition of its own behind that: see src/gates.zig.
-- The groups share logic with each other and with a register that never rests.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dut is
  port (
    clk  : in  std_logic;
    rst  : in  std_logic;
    stim : in  std_logic_vector(31 downto 0);
    q    : out std_logic_vector(31 downto 0)
  );
end entity;

architecture rtl of dut is
  type levels_t is array (0 to 15) of unsigned(7 downto 0);
  signal ticks  : unsigned(15 downto 0);
  signal random : std_logic_vector(31 downto 0) := x"2545F491";
  signal maze   : std_logic_vector(0 to 63);
  signal levels : levels_t;
  signal marks  : levels_t := (others => (others => '0'));
  signal last   : unsigned(5 downto 0);
  signal place  : unsigned(5 downto 0);
  signal beside : unsigned(5 downto 0);
  signal seen   : std_logic_vector(31 downto 0);
begin
  place  <= unsigned(random(5 downto 0)) + (unsigned(random(13 downto 8)) xor "101101");
  beside <= place + unsigned(random(21 downto 20)) + 1;

  process (clk)
  begin
    if rising_edge(clk) then
      random <= random(30 downto 0) & (random(31) xor random(21) xor random(1) xor random(0));
      last   <= place;
      seen   <= stim;
      if rst = '1' then
        ticks <= (others => '0');
        maze  <= (others => '0');
      else
        ticks <= ticks + 1;
        if ticks(9 downto 7) = 3 then
          if maze(to_integer(beside)) = '0' or random(25) = '1' then
            maze(to_integer(place)) <= not maze(to_integer(place));
          end if;
        end if;
      end if;
    end if;
  end process;

  -- no reset while it rests
  process (clk)
  begin
    if rising_edge(clk) then
      if ticks(9 downto 7) = 5 then
        if maze(to_integer(place)) = '1' then
          if random(30 downto 26) = "00000" then
            marks <= (others => x"5A");
          else
            marks(to_integer(beside(3 downto 0))) <= marks(to_integer(beside(5 downto 2))) + last;
          end if;
        end if;
      end if;
    end if;
  end process;

  process (clk, rst)
  begin
    if rst = '1' then
      levels <= (others => (others => '0'));
    elsif falling_edge(clk) then
      if ticks(9 downto 7) = 6 and ticks(1) = '1' then
        if maze(to_integer(beside)) = '1' and random(2) = '0' then
          levels(to_integer(place(3 downto 0))) <= levels(to_integer(last(3 downto 0))) + place;
        end if;
      end if;
    end if;
  end process;

  q <= (std_logic_vector(levels(to_integer(ticks(3 downto 0)))) & std_logic_vector(marks(to_integer(ticks(3 downto 0))))
       & maze(to_integer(ticks(5 downto 0))) & std_logic_vector(last) & '0' & x"00") xor seen;
end architecture;

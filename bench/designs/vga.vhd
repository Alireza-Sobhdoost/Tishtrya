-- 640x480 VGA from a 50 MHz clock (pixel enable every second clock): a ball
-- that bounces over a checkerboard.
-- q: 0 hsync, 1 vsync, 2 visible, 7..4 blue, 11..8 green, 15..12 red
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
  constant RADIUS : integer := 40;
  signal pixel_en : std_logic;
  signal x        : unsigned(9 downto 0);
  signal y        : unsigned(9 downto 0);
  signal ball_x   : unsigned(9 downto 0);
  signal ball_y   : unsigned(9 downto 0);
  signal right    : std_logic;
  signal down     : std_logic;
  signal hs, vs   : std_logic;
  signal visible  : std_logic;
  signal rgb      : std_logic_vector(11 downto 0);
begin
  process (clk)
    variable dx, dy : signed(10 downto 0);
    variable dist   : signed(22 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        pixel_en <= '0';
        x        <= (others => '0');
        y        <= (others => '0');
        ball_x   <= to_unsigned(100, 10);
        ball_y   <= to_unsigned(100, 10);
        right    <= '1';
        down     <= '1';
        hs       <= '1';
        vs       <= '1';
        visible  <= '0';
        rgb      <= (others => '0');
      else
        pixel_en <= not pixel_en;
        if pixel_en = '1' then
          -- position counters
          if x = 799 then
            x <= (others => '0');
            if y = 524 then
              y <= (others => '0');
            else
              y <= y + 1;
            end if;
          else
            x <= x + 1;
          end if;

          -- move the ball once per frame
          if x = 0 and y = 480 then
            if right = '1' then
              ball_x <= ball_x + 3;
              if ball_x > 590 then
                right <= '0';
              end if;
            else
              ball_x <= ball_x - 3;
              if ball_x < 50 then
                right <= '1';
              end if;
            end if;
            if down = '1' then
              ball_y <= ball_y + 2;
              if ball_y > 430 then
                down <= '0';
              end if;
            else
              ball_y <= ball_y - 2;
              if ball_y < 50 then
                down <= '1';
              end if;
            end if;
          end if;

          -- registered outputs
          if x >= 656 and x < 752 then
            hs <= '0';
          else
            hs <= '1';
          end if;
          if y >= 490 and y < 492 then
            vs <= '0';
          else
            vs <= '1';
          end if;
          if x < 640 and y < 480 then
            visible <= '1';
            dx   := signed('0' & x) - signed('0' & ball_x);
            dy   := signed('0' & y) - signed('0' & ball_y);
            dist := resize(dx * dx, 23) + resize(dy * dy, 23);
            if dist < RADIUS * RADIUS then
              rgb <= x"FC2";
            elsif (x(5) xor y(5)) = '1' then
              rgb <= x"13B";
            else
              rgb <= x"016";
            end if;
          else
            visible <= '0';
            rgb     <= (others => '0');
          end if;
        end if;
      end if;
    end if;
  end process;

  q <= x"0000" & rgb & '0' & visible & vs & hs;
end architecture;

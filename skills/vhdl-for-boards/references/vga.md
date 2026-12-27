# Pictures on a VGA screen

640 x 480 at 60 pictures per second needs 25 million pixels per second. At 50 MHz, one pixel
takes two clocks: use an enable, not a second clock.

| | Sync (0) | Black | Visible | Black | Together |
| --- | --- | --- | --- | --- | --- |
| A line, in pixels | 96 | 48 | 640 | 16 | 800 |
| A picture, in lines | 2 | 33 | 480 | 10 | 525 |

With counters that begin at the sync, the visible part is `x` from 144 to 783 and `y` from 35
to 514. Colours must be 0 everywhere else.

```vhdl
signal pixel : std_logic := '0';           -- 1 in every second clock, at 50 MHz
signal x : integer range 0 to 799 := 0;
signal y : integer range 0 to 524 := 0;
signal new_picture : std_logic;            -- 1 for one clock, after the last pixel
...
pixel <= not pixel when rising_edge(clk);

process (clk) is
begin
    if rising_edge(clk) then
        if pixel = '1' then
            if x /= 799 then
                x <= x + 1;
            else
                x <= 0;
                if y /= 524 then y <= y + 1; else y <= 0; end if;
            end if;
        end if;
    end if;
end process;

new_picture <= '1' when pixel = '1' and x = 799 and y = 524 else '0';
VGA_HS <= '0' when x < 96 else '1';
VGA_VS <= '0' when y < 2 else '1';
visible <= x >= 144 and x < 784 and y >= 35 and y < 515;
column <= x - 144 when visible else 0;     -- 0 to 639
row <= y - 35 when visible else 0;         -- 0 to 479
```

## Draw

There is no memory for the picture. For every pixel, decide which object is there. The first
that matches is in front:

```vhdl
on_ball   <= column >= ball_x and column < ball_x + 16 and row >= ball_y and row < ball_y + 16;
on_paddle <= column >= paddle_x and column < paddle_x + 80 and row >= 450 and row < 458;

colour <= x"000" when not visible else     -- red, green, blue: 4 bits each
          x"FFF" when on_ball else
          x"4AF" when on_paddle else
          x"013";
VGA_R <= colour(11 downto 8);
VGA_G <= colour(7 downto 4);
VGA_B <= colour(3 downto 0);
```

- **Squares in a grid** (a maze, bricks): with sizes of 16 or 32 the place is only some bits
  of `column`, for example `to_unsigned(column, 10)(9 downto 5)`. No division.
- **Little pictures and letters**: a constant array of rows, `rom(row - top)(column - left)`.
- **Round things**: compare `dx*dx + dy*dy` with `r*r`. Each multiplication is one DSP.
- If the longest path becomes slow, put the colour in a register, and `VGA_HS` and `VGA_VS`
  too, so that they stay together.

## Move

Everything that moves changes once per picture, after the last pixel. Then nothing is torn,
and speeds are pixels per 1/60 second:

```vhdl
if new_picture = '1' then
    if left = '1' and paddle_x >= 6 then
        paddle_x <= paddle_x - 6;
    elsif right = '1' and paddle_x <= 640 - 80 - 6 then
        paddle_x <= paddle_x + 6;
    end if;

    if going_right then
        if ball_x >= 640 - 16 - 3 then going_right <= false; else ball_x <= ball_x + 3; end if;
    else
        if ball_x < 3 then going_right <= true; else ball_x <= ball_x - 3; end if;
    end if;
end if;
```

Compare before you add or subtract, because a number that leaves its range is a mistake on the
board.

## Collide

Two boxes touch if each begins before the other ends:

```vhdl
hit <= ball_x < paddle_x + 80 and paddle_x < ball_x + 16 and
       ball_y < 458 and 450 < ball_y + 16;
```

Calculate it from the positions, once per picture. Do not look for two objects at the same
pixel: that comes at different times, and can be missed.

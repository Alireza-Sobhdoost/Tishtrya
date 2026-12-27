---
name: vhdl-for-boards
description: Write VHDL that works on real FPGA boards and on Tishtrya - one clock, clock enables, registers without latches, buttons, digits, VGA pictures, memories and random numbers. Use it when writing or reviewing synthesizable VHDL, for example a game, a counter, a display or a state machine.
license: Apache-2.0
---

# VHDL that works on a board

VHDL describes hardware that is there all the time, not steps that run. Everything outside a
clocked process is wires, everything assigned in one is a register.

## Rules

1. **One clock.** Use `rising_edge(clk)` with the clock of the board only. For slower things
   use an enable that is 1 for one clock:

   ```vhdl
   tick <= '1' when count = 49_999 else '0';   -- 1 ms at 50 MHz
   ...
   if rising_edge(clk) then
       if tick = '1' then count <= 0; else count <= count + 1; end if;
       if tick = '1' then position <= position + 1; end if;
   end if;
   ```
2. **No latches.** Outside the clock, give every signal a value in every case: a default at
   the top of the process, `else`, `when others`.
3. **Start values and one reset.** `signal lives : integer range 0 to 3 := 3;` and a reset
   inside `rising_edge` that sets the same.
4. **`integer range`** for counters and positions, `unsigned` for bit tricks, both from
   `ieee.numeric_std`. Not `std_logic_arith` or `std_logic_unsigned`.
5. **A signal changes at the end of the process.** Reading it after assigning gives the old
   value. For a value that is needed at once, use a variable.
6. **No `/` and `mod` by something that is not a power of two** in every clock. Count along
   instead. For digits, count in decimal.
7. **No `wait for`, `after`, files or `real`** in the design. They are for simulation only.
8. **Read what you write.** An unused signal is often a forgotten connection.

## Buttons

Levels differ: on Terasic boards a pressed `KEY` is 0. Make a signal that is 1 when pressed,
then keep its last value to act once per press. Real buttons bounce, so look at them only every
few milliseconds, or once per picture:

```vhdl
if new_picture = '1' then
    fire_before <= fire;
    fire <= not KEY(0);
    if fire = '1' and fire_before = '0' then
        shots <= shots + 1;
    end if;
end if;
```

## Pictures

Timing, drawing, movement and collisions for VGA are in
[references/vga.md](references/vga.md). Read it before writing anything with a screen.

## State machines

```vhdl
type state_t is (title, playing, over);
signal state : state_t := title;
...
case state is
    when title   => if start = '1' then state <= playing; end if;
    when playing => if lives = 0 then state <= over; end if;
    when over    => if start = '1' then state <= title; end if;
end case;
```

Make sure every state has a way out, and that it is reached.

## Random numbers

```vhdl
signal random : std_logic_vector(15 downto 0) := x"ACE1";   -- never 0
...
random <= random(14 downto 0) & (random(15) xor random(13) xor random(12) xor random(10));
```

It is the same sequence after every start. To make games differ, let it run in every clock and
take its value when the person presses start.

## Memories

An array that is written and read inside `rising_edge`, one address each, becomes a block RAM.
Reading outside the clock costs a lot of logic if it is big. The value comes one clock later:
calculate the address one pixel ahead.

## Digits

Segments are a to g from bit 0 on, and 0 is lit on most boards:

```vhdl
with digit select HEX0 <=
    "1000000" when 0, "1111001" when 1, "0100100" when 2, "0110000" when 3, "0011001" when 4,
    "0010010" when 5, "0000010" when 6, "1111000" when 7, "0000000" when 8, "0010000" when 9,
    "1111111" when others;
```

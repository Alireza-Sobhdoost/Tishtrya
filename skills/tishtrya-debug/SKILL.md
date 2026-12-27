---
name: tishtrya-debug
description: Find out why a VHDL design behaves wrongly, on the virtual FPGA board Tishtrya. Use it when a game or circuit freezes, flickers, shows nothing or a wrong picture, ignores a button, counts wrong, resets by itself, or behaves differently from what its code seems to say.
license: Apache-2.0
compatibility: Needs the program tishtrya, as an MCP server (tishtrya mcp) or on PATH.
---

# Finding a mistake with Tishtrya

A design on Tishtrya hides nothing. Every signal in every clock can be seen afterwards,
without recording anything before. So do not guess and rebuild. Find the first clock where
something is wrong, and read the code only then.

## 1. Make it happen again

Find the shortest list of commands that shows the mistake, from clock 0 on. `build` starts at
clock 0 and stays there (on the command line: `build --paused`). The same commands always give the same clocks, so later you can check the repair with
the same list.

```json
{"lines": ["build", "run 3 pictures", "press KEY1 --for 100ms", "run 10 pictures", "picture", "read state lives"]}
```

## 2. Stop at the moment

| What is wrong | Stop there |
| --- | --- |
| A value is wrong at some time | `until lives=0` |
| Something changes that must not | `until score` (its next change) |
| It never happens | `until hit=1 --within 3s` says so. Then look at the parts of its condition |
| The picture is wrong at one place | Read the counters: `until x=144`, then read the colour and what it is made of |
| A button does nothing | `press KEY1` (it stays pressed), `read KEY`, then the signals behind it, one by one |

After `until`, the clock is the one right after the change.

## 3. Look back from there

`waves` with `before` shows `clock:value` at each change. Ask for the signal that is wrong and
everything that decides about it:

```json
{"signals": ["lives", "hit", "ball_y", "state"], "before": 40, "after": 5}
```

Then take the first signal in that list that is wrong, and ask again for what decides about
that one. After two or three rounds you have the line of code. `back 1` goes one clock back,
`remember` and `go-back` let you try two ways from one moment.

`?` as a value means: it does not matter to the design here, so it was not calculated. Look a
few clocks later.

## 4. Check the usual suspects

| Seen | Usual reason |
| --- | --- |
| Reacts one clock late | A signal gets its new value only at the end of the process. Use a variable, or the next value |
| One press counts as many | The button is read in every clock. Act only at its change: `if key_before = '1' and key = '0'` |
| Pressed and not pressed are swapped | The buttons of many boards give 0 when pressed |
| Black screen | Colour is not 0 outside the visible part, or the syncs have a wrong length. `state` and `picture` tell if there are pictures at all |
| The picture is shifted or tilted | The counters wrap at the wrong number: 800 clocks of a pixel and 525 lines |
| Torn or flickering objects | Positions change while the picture is drawn. Change them once, after the last line |
| A value jumps to its other end | Unsigned below 0 or over the maximum. Compare before you subtract |
| Works, then a random freeze | A `case` without `others`, or a state that nothing leaves. `read state` and look for the way out |
| Signals are missing in `signals` | Nothing used them, so the synthesis removed them. That is often the mistake itself |
| Very slow | See `advice`: logic that works in every clock for nothing, divisions, long loops |

`advice` lists latches, unread signals and logic that feeds itself, with their lines. Look at
it early: they are mistakes more often than not.

## 5. Repair and prove it

Change one thing, `build`, and run the same list as in step 1. Then also run what worked
before. Tell the person which signal was wrong at which clock, and why.

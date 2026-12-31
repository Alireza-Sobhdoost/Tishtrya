# Memory debugger sample

Open this folder in Tishtrya, or run these commands from the repository root with a Tishtrya window open:

```sh
tishtrya open tests/memory-debug --paused
tishtrya show memory
```

The **Memory** tab (`Ctrl+5`) lists `data_ram` (256 words × 16 bits) and `tag_ram` (16 words × 9 bits). At clock 0, `data_ram[0x00]` is `CAFE`, `data_ram[0xA5]` is `F00D`, and `tag_ram[0x05]` is `000`. Enter `0xA5` in the address field to jump directly to that word.

To write once while paused:

```sh
tishtrya set SW 0xA5
tishtrya press KEY
tishtrya run 5
tishtrya release KEY
```

`data_ram[0xA5]` now reads `A5A5`; select `tag_ram` to see `1A5` in word `0x05`. `tishtrya back 4` goes to clock 1, before the write, and restores both old values. On the running virtual board you can also turn on **SW7**, **SW5**, **SW2**, and **SW0**, and click **KEY**. The tag array is a second example bank, not a complete cache controller.

Tishtrya invokes GHDL and Yosys itself when opening this folder. To check the VHDL separately, run `ghdl -a --std=08 --ieee=synopsys -fexplicit rtl/memory_debug.vhd` from this folder.

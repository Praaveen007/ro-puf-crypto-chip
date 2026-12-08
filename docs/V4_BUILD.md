# Building and testing v4 (identical ring oscillators)

This is the guide for the Vivado build of v4 and the two-board test that follows.
Do the steps in order. Each step says what you should see.

## Why v4

With the v3 bitstream, two PYNQ-Z2 boards gave almost the same PUF bits:

| Measurement (board 1 vs board 2, same v3 bitstream) | Value | Good PUF |
|---|---|---|
| Correlation of the pair gaps | 0.96 | close to 0 |
| Inter-board Hamming distance, all 512 pairs | 26.2 % | about 50 % |
| Board 2's key bits that board 1 reproduces | 203 of 210 | about 105 |
| Clone test, board 1 given board 2's helper data | **accepted** (5 corrected blocks) | refused |
| Clone test, board 2 given board 1's helper data | refused (ID_MISMATCH) | refused |

The pair gaps were set mainly by the layout (shared part 2.99 %, board-specific part
0.44 %). Placement was already matched in v3, so the cause is the wiring: every loop
had its own routing, and the loop also drove a long wire to the measurement
multiplexer. Details and the analysis script: `hardware/README.md`,
`scripts/uniq_boards.py`.

v4 makes every ring oscillator a copy of the same small circuit:

| Change | File |
|---|---|
| Loop = NAND + 2 buffers (was NAND + 3) | `rtl/ro_cell.v`, `STAGES = 3` |
| A divide-by-2 flip-flop in the **same slice** drives the long wire, so the loop only drives cells inside its own slice | `rtl/ro_cell.v`, `DIV2 = 1` |
| Same slice, same LUTs, same pins for every RO (D6LUT NAND, C6LUT and B6LUT buffers, A6LUT inverter, AFF flip-flop) | `vivado/ro_place.tcl` -> `ro_loc.xdc` |
| Same loop routing for every RO: one reference RO is routed, its route is copied to all the others and fixed | `vivado/ro_fixed_route.tcl` |
| A check that prints how many ROs are identical | `vivado/ro_route_check.tcl` |
| Tamper sensor: symmetric rounding of the baseline update, default window 1,024 cycles (removes the rare false alarms seen on board 2) | `rtl/ro_sensor.v`, `rtl/puf_sec_core.v` |

All simulations pass with these changes (`bash scripts/run_all.sh`).

## Part A. Build the bitstream

Use Vivado 2020.2 or newer. There are two ways. Way 1 is a single command, and way 2
uses your own Vivado project.

### Way 1: script (new project, everything automatic)

```bash
cd vivado
vivado -mode batch -source build_pynq_z2.tcl
```

It synthesizes, runs `ro_place.tcl`, adds `ro_loc.xdc`, sets `ro_fixed_route.tcl` as
the route pre-hook, implements, writes `out/puf_sec.bit` and `out/puf_sec.hwh`, and at
the end runs `ro_route_check.tcl`. Look at the last lines of the log (step A9 below says
what they should be).

Note: this script sets the PL clock FCLK_CLK0 to 100 MHz. Our boards measured
**62.5 MHz** with the v3 project (step A8). To compare v4 with v3, use the same clock
as v3: either use Way 2 with your v3 project, or change `{100}` to `{62.5}` in
`PCW_FPGA0_PERIPHERAL_FREQMHZ` in `build_pynq_z2.tcl`.

### Way 2: your own v3 project, in the GUI

**A1. Replace the files.** Copy these from the repository into your project, over the
old ones:

- `rtl/ro_cell.v`, `rtl/ro_array.v`, `rtl/ro_sensor.v`, `rtl/puf_sec_core.v`
- `vivado/ro_place.tcl`, `vivado/ro_fixed_route.tcl`, `vivado/ro_route_check.tcl`

**A2. Remove the old `ro_loc.xdc`.** In Sources > Constraints, right-click the v3
`ro_loc.xdc` > Remove File from Project. It places three buffers, and v4 has two
buffers plus a flip-flop, so it must go. Keep `puf_sec_ro.xdc` and the pin file.

**A3. Synthesize.** Flow Navigator > Run Synthesis. Wait for "Synthesis successfully
completed".

**A4. Make the placement file.** Open Synthesized Design. In the Tcl Console:

```tcl
source <your path>/vivado/ro_place.tcl
```

You should see:

```
ROs found: 1026
site pairs available: ..., needed: 513
written: <your path>/vivado/ro_loc.xdc
```

If it says `expected 2 buffers + 1 inverter + 1 flip-flop`, the old `ro_cell.v` is
still in the project: repeat A1 and A3.

**A5. Add the new `ro_loc.xdc`.** Sources > Add Sources > Add or create constraints >
Add Files > `vivado/ro_loc.xdc`. Then in the Tcl Console:

```tcl
set_property USED_IN_SYNTHESIS false [get_files ro_loc.xdc]
```

Close the synthesized design (if Vivado asks to save constraints, choose Don't Save).

**A6. Set the route pre-hook.** Flow Navigator > Settings > Implementation > Route
Design > `tcl.pre` > click `...` > choose `vivado/ro_fixed_route.tcl`. Or in the Tcl
Console:

```tcl
set_property STEPS.ROUTE_DESIGN.TCL.PRE [file normalize <your path>/vivado/ro_fixed_route.tcl] [get_runs impl_1]
```

**A7. Implement.** Run Implementation, then Generate Bitstream. During routing the log
shows lines starting with `ro_fixed_route:`. The same lines are saved in
`<project>.runs/impl_1/ro_fixed_route.log`. The important line is:

```
ro_fixed_route: fixed routing applied to 1026 of 1026 ROs
```

A few failures are acceptable (those ROs are routed normally). If more than about 50
fail, send the log.

**A8. Check the clock.** Open the block design, double-click the ZYNQ7 Processing
System > Clock Configuration > PL Fabric Clocks > FCLK_CLK0. Write down the
"Actual Frequency". Keep it the same as in v3 (our boards ran at 62.5 MHz). Then in
the implemented design's timing summary, WNS must be 0 or more.

**A9. Check that every RO is identical.** Open Implemented Design. In the Tcl Console:

```tcl
cd <a folder you can find>
source <your path>/vivado/ro_route_check.tcl
```

Expected:

```
ROs found: 1026
ROs identical (same BELs, same slice, same loop routing as the first RO of their tile type): 1026 / 1026
  tile type CLBLL_L
  tile type CLBLL_R
  ...
written: .../ro_route_check.csv
```

Send `ro_route_check.csv` and `ro_fixed_route.log` with the bitstream.

**A10. Export.** The two files the board needs, renamed to the same base name:

| File | Where Vivado puts it | Rename to |
|---|---|---|
| bitstream | `<project>.runs/impl_1/<top>.bit` | `puf_sec.bit` |
| hardware handoff | `<project>.gen/sources_1/bd/<bd>/hw_handoff/<bd>.hwh` (Vivado older than 2020.2: `.srcs` instead of `.gen`) | `puf_sec.hwh` |

### Warnings you can expect

These are normal for this design and are not errors:

- combinational loop warnings on the `u_nand` nets (allowed by `puf_sec_ro.xdc`);
- "gated clock" or "LUT drives clock pin" on `g_div.u_div`: the divider flip-flop is
  clocked by its own ring oscillator, on purpose;
- unconstrained clock / no clock warnings for the RO-clocked counters.

An **error** in `ro_place.tcl` or a placement error about `ro_loc.xdc` is not normal:
send the message.

## Part B. Test on the two boards

Copy `puf_sec.bit`, `puf_sec.hwh` and the files in `pynq/` (from this branch) to each
board. Use a new output folder, `v4`, so the v3 data stays as it is. SW0 up.

**B1. Clock and one pair.** In a notebook cell:

```python
from puf_pynq import PufChip
from pynq.ps import Clocks
c = PufChip("puf_sec.bit")
print(Clocks.fclk0_mhz, c.char_pair(0, 1))
```

Expected: the same FCLK as v3 (62.5) and two counts close to each other. With the
divider and the shorter loop the counts are about two thirds of v3 (v3 gave about
12,850 per pair). Anything from about 5,000 to 15,000 is fine. If the two numbers differ
by thousands, stop and send a screenshot.

**B2. Enrol, measure, boot** (each board, with its own board number N):

```
!python3 puf_campaign.py --board N --out v4 enroll
!python3 puf_campaign.py --board N --out v4 puf --cond ref --reps 100
!python3 puf_campaign.py --board N --out v4 boot --n 200
```

The tamper sensor stays on now (`nosensor.py` is no longer needed). Expected: no
TAMPER errors, 200 / 200 BOOTs.

**B3. Clone test, both directions.** Copy `v4/helper_board1.json` to board 2 and
`v4/helper_board2.json` to board 1. Never copy `factory_secret_board*.json`: it holds
the debug key. On each board:

```python
import json
c = PufChip("puf_sec.bit")
hp = json.load(open("helper_boardX.json"))     # X = the OTHER board
try:
    c.boot(hp["helper"]); print("ACCEPTED", c.status())
except Exception as e:
    print("refused:", e)
```

Expected on both boards: `refused: BOOT failed: ID_MISMATCH (9)`.

**B4. Download** the `v4` folder from each board as a zip (without
`factory_secret_board*.json`).

**B5. Uniqueness**, on a PC:

```bash
python3 scripts/uniq_boards.py board1/v4/puf_raw.csv board2/v4/puf_raw.csv \
    --helpers board1/v4/helper_board1.json board2/v4/helper_board2.json -o fig_v4.png
```

| Line | v3 result | v4 target |
|---|---|---|
| gap correlation | 0.959 | well below 0.5 |
| shared / specific spread | 2.99 % / 0.44 % | specific part larger than shared part |
| inter-board HD, all | 0.262 | 0.40 or more (ideal 0.50) |
| clone lines (predicted) | one direction ACCEPTED | refused both ways |

If the correlation is still high, keep the data and the two `.csv` files from A7 and A9
together: they show whether the layout or something else is the remaining cause.

**B6. TRNG check.** The TRNG uses the same 16 ROs, now through the divider. Each
divided output still carries all of the loop's timing jitter, but the sampled signal is
half as fast, so the raw entropy per sample may be lower than v2's 0.73 bit / sample.
Run on one board:

```
!python3 puf_campaign.py --board 1 --out v4 trng --blocks 4
!python3 puf_campaign.py --board 1 --out v4 restart --restarts 1000
```

and run the entropy estimate (`docs/STATISTICS.md`). The health tests and conditioning
are unchanged.

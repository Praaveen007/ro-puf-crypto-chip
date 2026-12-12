# Hardware results (PYNQ-Z2, xc7z020)

Measured data from the board campaigns, the Jupyter logs that produced it, and the
ring-oscillator placement fix. Everything here was recorded with `pynq/puf_campaign.py`
(and, on board 2, `pynq/nosensor.py`) and can be re-analysed with
`scripts/puf_analysis.py`.

Private files are **not** in this repository: `factory_secret_board*.json` (debug key
K_dbg), `factory_db_board*.json` and CRP/session-key tables. Keep them off GitHub
(they are listed in `.gitignore`).

**Clock.** The PL clock FCLK0 on both boards measured **62.5 MHz**
(`pynq.ps.Clocks.fclk0_mhz`), not the 100 MHz assumed in the first version of these
notes. Cycle counts are unchanged; times and RO frequencies below are given at 62.5 MHz.

## Folder contents

| Folder | Bitstream | What it holds |
|---|---|---|
| `board1_v2_original_placement/` | v2, Vivado's own RO placement | full campaign (`nist/` = official NIST SP 800-90B and SP 800-22 results): PUF counts (`puf_raw.csv.gz`, 999 + 300 reps), 1,000 BOOTs, TRNG raw captures (4 x 1,048,576 samples), restart matrix, 100 Mbit conditioned output, sensor clock and idle tests, timing; `report/` = statistical report; `notebook/` = the Jupyter session with outputs |
| `board1_v3_matched_placement/` | v3, `vivado/ro_place.tcl` placement | PUF counts (300 reps), 200 BOOTs, timing, helper data, Jupyter run log, placement reports before/after (`ro_placement_*.csv`) and figures; `screenshots/` = reverse clone test (board 2's helper data on board 1) |
| `board2/` | v3 (same `.bit` as board 1) | Jupyter logs and screenshots: enrolment, 100 PUF reps, 200 BOOTs, clone test, sensor diagnostic; `uniq/` = the data (PUF counts, BOOTs, helper data, timing); two-board uniqueness figure |

## Board 1, v2 (original placement)

| Measurement | Result |
|---|---|
| BOOT | 1,000 / 1,000, 0 corrected blocks |
| Tamper sensor, clock steps 83.3 / 90.9 / 111.1 / 125 MHz | 80 / 80 detected, keys wiped every time; 0 / 20 alarms at the 100 MHz control steps |
| Raw TRNG (official NIST SP 800-90B, `nist/`) | 39.8 % ones; min-entropy **0.519 bit/sample** (lowest of 4 captures, compression estimator); restart sanity check and validation **passed** |
| Conditioned TRNG, 100 x 1 Mbit (official NIST SP 800-22, `nist/`) | 187 of 188 results at or above the minimum; Serial (second statistic) 95 / 100, just under 96 (see `nist/NIST_RESULTS.md`) |
| **Problem found** | RO frequencies formed separate clusters set by placement: 156 of the 210 key bits were decided by layout, not silicon (see `report/report.md`) |

## Placement fix (v3)

`vivado/ro_placement_report.tcl` exported the placement (`ro_placement_before.csv`):
ROs in odd-X slices ran faster than ROs in even-X slices, and many pairs mixed the two.
`vivado/ro_place.tcl` now writes `ro_loc.xdc`, which puts every RO in an odd-X SLICEL
(NAND in D6LUT with `LOCK_PINS {I0:A2 I1:A1}`, buffers in A6/B6/C6LUT with
`LOCK_PINS {I0:A1}`), the two ROs of a pair in vertically adjacent slices, with the
A/B orientation alternating from pair to pair. `vivado/puf_sec_ro.xdc` drops the old pblock.

A second issue on the first fixed build: with the fastest LUT pins the ROs ran near
590 MHz and counter B missed pulses (false threshold 33,270). A swap test
(`char_pair(1, 0)`) showed the fault followed the counter; the slower pins above bring
the ROs to about 200 MHz.

![before/after](board1_v3_matched_placement/fig_layout_fix_before_after.png)

## Board 1, v3 (matched placement)

| Measurement | Result |
|---|---|
| RO frequency | about 12,850 counts per 4,096-cycle window (about 196 MHz at FCLK0 = 62.5 MHz) |
| RO spread | 6.3 % before, 2.3 % after; one population |
| Threshold / stable pairs | 152 counts / 226 (210 needed) |
| Uniformity | 49.0 % ones (all 512 pairs), 47.3 % (key pairs) |
| BOOT | 200 / 200, 0 corrected blocks (43.4 to 44.9 C) |
| Key-bit errors | 0 / 63,000 (95 % bound 4.8e-5 per bit) |
| Device ID | `7210dcb3a3b29ce5651aa97e7d1484a1` |
| BOOT time | 2.1 M cycles = about 34 ms |
| Reverse clone test: board 1 booted with board 2's helper data | **accepted** (5 corrected blocks), see the uniqueness section below and `screenshots/` |

## Board 2, v3 (same bitstream), 8 Dec 2026

| Step | Result |
|---|---|
| RO pair 0/1 counts | 13,603 / 13,590 (about 207 MHz) |
| ENROLL | threshold 167 counts, 227 stable pairs, ID `11cce7a04a6760b1feec9be5ed09e656` (a first enrolment gave 165 / 226 / `c3e48b42...`, then replaced) |
| PUF, 100 reps, sensor off | 100 / 100 complete; 52.8 to 56.9 C; VCCINT 1.019 to 1.022 V |
| BOOT, 200 reps, sensor off after load | 190 OK, 10 TAMPER, 0 ID mismatch: every BOOT that was not stopped by the sensor rebuilt the key |
| Clone test: board 2 booted with board 1's helper data | refused, ID_MISMATCH (9) |
| Sensor diagnostic, 40 bitstream loads | FCLK0 62.5 MHz before and after; 1 alarm in 40 loads; 0.5 s after each load the baseline (855 to 859) sat below the readings (862 to 864) |
| Sensor at 100 MHz, window 256 | still one false alarm after about 42 s |
| Sensor at 62.5 MHz, window 1,024 | 0 alarms in 120 s (baseline about 2,150, readings 2,153 to 2,157) |

See `board2/session_log.md` for the commands and outputs in order.

### Sensor false alarms on board 2: cause

The sensor tracks slow drift with `base += (reading - base) >>> 4` (arithmetic shift).
For a negative difference this rounds down to at least -1; for a positive difference
smaller than 16 it rounds to 0. Measurement noise therefore only ever pulls the
baseline **down**, and it settles a few counts under the readings. With the 256-cycle
window the alarm threshold (base / 32) is only about 26 counts, so the lost margin plus
a rare outlier gives a false alarm. Board 1 has the same effect with less noise and
showed no alarms. Fix in v4 (`rtl/ro_sensor.v`): the step is computed from the absolute
difference and applied with its sign (symmetric rounding), and the default window is
1,024 cycles. On the v3 hardware, `sensor(window=1024)` is the workaround (now the
default in `pynq/puf_pynq.py`).

## Two-board uniqueness (v3): the PUF follows the layout

Both boards ran the same v3 bitstream. `scripts/uniq_boards.py` compares the measured
pair gaps g = (cntA - cntB) / mean(cntA, cntB), averaged over the repetitions:

```bash
python3 scripts/uniq_boards.py hardware/board1_v3_matched_placement/puf_raw.csv.gz \
    hardware/board2/uniq/puf_raw.csv.gz \
    --helpers hardware/board1_v3_matched_placement/helper_board1.json \
              hardware/board2/uniq/helper_board2.json \
    -o hardware/board2/fig_uniqueness_v3_two_boards.png
```

| Measurement | Result | Good PUF |
|---|---|---|
| Correlation of the pair gaps, board 1 vs board 2 | **0.959** | close to 0 |
| Spread of the shared part (g1 + g2) / 2 | 2.99 % | small |
| Spread of the board-specific part (g1 - g2) / 2 | 0.44 % | large |
| Inter-board Hamming distance, all 512 pairs | **26.2 %** | about 50 % |
| Board 2's 210 key bits, measured on board 1 | 203 the same, 7 different, at most 1 per block | about 105 different |
| Board 1's 210 key bits, measured on board 2 | 203 the same, 7 different, 2 in one block | about 105 different |
| Clone test, board 2 with board 1's helper data | refused (ID_MISMATCH), as the 2-error block predicts | refused |
| Clone test, board 1 with board 2's helper data | **accepted** (5 corrected blocks; the averaged data predicts 7 blocks with 1 error each, all correctable) | refused |

![two boards](board2/fig_uniqueness_v3_two_boards.png)

What this means: the board-specific (silicon) part of each pair gap is about 0.44 %,
below the enrolment threshold of about 1.2 %, while the layout adds 2.99 % that is the
same on every board. The stable pairs chosen at enrolment are therefore mostly pairs
with a large **layout** difference, so a second board with the same bitstream
reproduces most of the key. The single-board results above (BOOT, 0 / 63,000 bit
errors) are correct, but uniqueness, the main property of a PUF, fails with v3.

Placement was already matched in v3, and a smooth fit over the RO positions explains
only 18 % of the shared part, so it is not a temperature or supply gradient across the
die. What remains is per-RO wiring: each loop had its own routing, and each loop also
drove a long wire to the measurement multiplexer.

**v4** (`docs/V4_BUILD.md`): every RO is the same hard macro (NAND + 2 buffers + a
divide-by-2 flip-flop in one slice, so the loop drives only cells inside its slice), its
loop routing is copied from one reference RO and fixed (`vivado/ro_fixed_route.tcl`),
and `vivado/ro_route_check.tcl` confirms that all ROs are identical before the
bitstream is used. The two-board test is then repeated.

## v4 on two boards (9 Dec 2026)

Full results: [`v4_two_boards/RESULTS.md`](v4_two_boards/RESULTS.md).

| | v3 | v4 |
|---|---|---|
| Pair-gap correlation, board 1 vs board 2 | 0.959 | 0.325 |
| Inter-board Hamming distance | 26.2 % | 40.8 % |
| Clone test, board 1 given board 2's helper | accepted | refused, 10 / 10 |
| Clone test, board 2 given board 1's helper | refused | refused, 10 / 10 |
| BOOT, each board | 200 / 200 (board 1), 190 / 200 (board 2) | 200 / 200 on both, sensor on |

| Raw TRNG, official NIST SP 800-90B (board 2) | 39.8 % ones, H = 0.519 (v2, board 1) | 46.6 % ones, **H = 0.733 bit/sample**; restart test passed |
| Conditioned TRNG, official NIST SP 800-22, 100 x 1 Mbit | 187 / 188 (v2, board 1) | 187 / 188; Serial 100 / 100 |

TRNG data and NIST outputs: [`v4_two_boards/board2/trng/`](v4_two_boards/board2/trng/),
[`v4_two_boards/board2/nist/NIST_RESULTS.md`](v4_two_boards/board2/nist/NIST_RESULTS.md).

Remaining: two ROs (242, 484) kept free routing and give the same key bit on both
boards; a smaller shared part (0.67 %) remains next to the silicon part (0.54 %).

## Reproduce

```bash
# on the board (SW0 up)
python3 puf_campaign.py --board N --out uniq enroll
python3 puf_campaign.py --board N --out uniq puf --cond ref --reps 100
python3 puf_campaign.py --board N --out uniq boot --n 200
# on a PC
gunzip -k hardware/*/puf_raw.csv.gz
python3 scripts/puf_analysis.py <campaign folders> -o report
```

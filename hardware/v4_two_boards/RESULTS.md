# v4 on two PYNQ-Z2 boards, 9 Dec 2026

Same v4 bitstream on both boards (built with `docs/V4_BUILD.md`): every ring
oscillator is NAND + 2 buffers + divide-by-2 flip-flop in one slice, with the loop
routing copied from one reference RO. Build checks: `ro_fixed_route.tcl` fixed the
routing of 1,024 of 1,026 ROs (RO 242 and RO 484 clashed with a neighbour and were
routed freely); `ro_route_check.tcl` found 1,024 / 1,026 identical; timing met
(WNS +0.088 ns). FCLK0 = 62.5 MHz on both boards.

Board 1 runs were made by Rahul Sivesh, board 2 runs by Praaveen Hari G S.

## Each board

| Measurement | Board 1 | Board 2 |
|---|---|---|
| Counts per 4,096-cycle window (RO divided by 2) | about 9,800 | about 10,400 |
| ENROLL | threshold 71 counts, 229 stable pairs | threshold 70 counts, 230 stable pairs |
| Device ID | `44ab45a12bc1098f6471efa2afb8c6d6` | `5cd8aa69705dd36e2bd8694dbf792ab0` |
| Spread of the pair gaps | 0.98 % | 0.86 % |
| Uniformity (all 512 pairs) | 50.8 % | 51.8 % |
| PUF, 100 repetitions, tamper sensor on | 100 / 100, no alarm | 100 / 100, no alarm |
| Key-bit errors over 100 repetitions | 0 of 21,000 | 0 of 21,000 |
| BOOT, 200 power-ups | 200 / 200, all with 0 corrected blocks | 200 / 200, all with 0 corrected blocks |
| Temperature during the runs | 44.8 to 46.5 C | 49.6 to 51.2 C |

With v3, board 2 needed the sensor switched off and still lost 10 of 200 BOOTs to false
TAMPER alarms; the v4 sensor rounding fix removed them.

## Board 1 vs board 2 (uniqueness)

`python3 scripts/uniq_boards.py board1/puf_raw.csv.gz board2/puf_raw.csv.gz --helpers board1/helper_board1.json board2/helper_board2.json`

| Measurement | v3 | **v4** | Good PUF |
|---|---|---|---|
| Correlation of the pair gaps | 0.959 | **0.325** (0.219 without pairs 121 and 242) | close to 0 |
| Shared (layout) / board-specific (silicon) spread | 2.99 % / 0.44 % | **0.75 % / 0.54 %** | specific larger |
| Inter-board Hamming distance, all 512 pairs | 26.2 % | **40.8 %** | about 50 % |
| Board 1's 210 key bits measured on board 2 | 7 differ | **78 differ**, up to 10 in one block | about 105 |
| Board 2's 210 key bits measured on board 1 | 7 differ | **82 differ**, up to 8 in one block | about 105 |
| Clone test, board 2 given board 1's helper | refused | **refused, 10 of 10** | refused |
| Clone test, board 1 given board 2's helper | **accepted** | **refused, 10 of 10** | refused |
| Own helper, after the clone tests | – | accepted on both boards, 0 corrected blocks | accepted |

![v4 two boards](fig_uniqueness_v4_two_boards.png)

Screenshots of both clone tests are in `screenshots/`.

A second check uses the fact that v3 and v4 place each RO in the same slice: board 2's
v4 pair gaps correlate 0.42 with the board-2-specific part of its v3 gaps, and 0.01
with the v3 shared (layout) part. The v4 bits follow the board's own silicon.

## TRNG on v4, official NIST tools (board 2, 10 Dec 2026)

Captures in `board2/trng/` (recorded with the same bitstream as the runs above), tool
outputs and the summary in `board2/nist/` ([`NIST_RESULTS.md`](board2/nist/NIST_RESULTS.md)).

| | v2 (board 1) | v4 (board 2) |
|---|---|---|
| Ones in the raw samples | 39.8 % | 46.6 % |
| SP 800-90B assessed min-entropy H (lowest of 4 files) | 0.519 | **0.733** |
| Restart sanity check and validation | passed | passed |
| SP 800-22, results at or above the minimum | 187 / 188 (Serial 95 / 100) | 187 / 188 (one template 95 / 100; Serial 100 / 100) |

The divide-by-2 flip-flop did not lower the assessed entropy: v4 gives 0.733, above the
0.5 the health-test cutoffs were designed for and the 0.31 the conditioner needs. The two
runs are on different boards, so the difference is not assigned to the design alone.

## What is left

- **Pairs 121 and 242** contain RO 242 and RO 484, whose loops were routed freely. Their
  gaps are about -5 % to -6 % on both boards, so both pairs became key bits on both
  boards with the same value. Fix (v4.1): move these two ROs to free slices, or exclude
  pairs whose routing was not fixed.
- A smaller shared part remains (spread 0.67 % shared vs 0.54 % specific without those
  two pairs). The build records in `build/` (`ro_route_check.csv`, `ro_fixed_route.log`)
  rule out the layout causes we can see: every fixed RO has the same route with the
  same number of PIPs (10 / 5 / 3 for its three loop nets), both ROs of every pair are
  in the same CLB tile type, and tile type, A-above-B orientation, row parity and Y
  position each explain 0 % of the shared part (X column 5 %). The remaining candidate
  is systematic within-die process variation, which is the same pattern on every die
  of the same process; separating it needs more boards.
- TRNG assessed on one board (board 2) at room temperature.
- Two boards only, room temperature. More boards and hot/cold runs are needed for
  population statistics.

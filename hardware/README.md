# Hardware results (PYNQ-Z2, xc7z020)

Measured data from the board campaigns, the Jupyter logs that produced it, and the
ring-oscillator placement fix. Everything here was recorded with `pynq/puf_campaign.py`
(and, on board 2, `pynq/nosensor.py`) and can be re-analysed with
`scripts/puf_analysis.py`.

Private files are **not** in this repository: `factory_secret_board*.json` (debug key
K_dbg), `factory_db_board*.json` and CRP/session-key tables. Keep them off GitHub
(they are listed in `.gitignore`).

## Folder contents

| Folder | Bitstream | What it holds |
|---|---|---|
| `board1_v2_original_placement/` | v2, Vivado's own RO placement | full campaign: PUF counts (`puf_raw.csv.gz`, 999 + 300 reps), 1,000 BOOTs, TRNG raw captures (4 x 1,048,576 samples), restart matrix, 100 Mbit conditioned output, sensor clock and idle tests, timing; `report/` = statistical report; `notebook/` = the Jupyter session with outputs |
| `board1_v3_matched_placement/` | v3, `vivado/ro_place.tcl` placement | PUF counts (300 reps), 200 BOOTs, timing, helper data, Jupyter run log, placement reports before/after (`ro_placement_*.csv`) and figures |
| `board2/` | v3 (same `.bit` as board 1) | Jupyter logs and screenshots: enrolment, 100 PUF reps, 200 BOOTs, clone test |

## Board 1, v2 (original placement)

| Measurement | Result |
|---|---|
| BOOT | 1,000 / 1,000, 0 corrected blocks |
| Tamper sensor, clock steps 83.3 / 90.9 / 111.1 / 125 MHz | 80 / 80 detected, keys wiped every time; 0 / 20 alarms at the 100 MHz control steps |
| Raw TRNG | 39.8 % ones; MCV and Markov estimates 0.73 bit/sample (Python); restart test PASS |
| Conditioned TRNG, 100 x 1 Mbit | SP 800-22 subset (frequency, block frequency, runs, longest run, cusum, approximate entropy) PASS |
| **Problem found** | RO frequencies formed separate clusters set by placement: 156 of the 210 key bits were decided by layout, not silicon (see `report/report.md`) |

## Placement fix (v3)

`vivado/ro_placement_report.tcl` exported the placement (`ro_placement_before.csv`):
ROs in odd-X slices ran faster than ROs in even-X slices, and many pairs mixed the two.
`vivado/ro_place.tcl` now writes `ro_loc.xdc`, which puts every RO in an odd-X SLICEL
(NAND in D6LUT with `LOCK_PINS {I0:A2 I1:A1}`, buffers in A6/B6/C6LUT with
`LOCK_PINS {I0:A1}`), the two ROs of a pair in vertically adjacent slices, with the
A/B orientation alternating from pair to pair. `vivado/puf_sec_ro.xdc` drops the old pblock.

A second issue on the first fixed build: with the fastest LUT pins the ROs ran near
950 MHz and counter B missed pulses (false threshold 33,270). A swap test
(`char_pair(1, 0)`) showed the fault followed the counter; the slower pins above bring
the ROs to about 320 MHz.

![before/after](board1_v3_matched_placement/fig_layout_fix_before_after.png)

## Board 1, v3 (matched placement)

| Measurement | Result |
|---|---|
| RO frequency | about 13,000 counts per 4,096-cycle window (about 320 MHz) |
| RO spread | 6.3 % before, 2.3 % after; one population |
| Threshold / stable pairs | 152 counts / 226 (210 needed) |
| Uniformity | 49.0 % ones (all 512 pairs), 47.3 % (key pairs) |
| BOOT | 200 / 200, 0 corrected blocks (43.4 to 44.9 C) |
| Key-bit errors | 0 / 63,000 (95 % bound 4.8e-5 per bit) |
| Device ID | `7210dcb3a3b29ce5651aa97e7d1484a1` |

## Board 2, v3 (same bitstream), 8 Dec 2026

| Step | Result |
|---|---|
| RO pair 0/1 counts | 13,603 / 13,590 |
| ENROLL | threshold 167 counts, 227 stable pairs, ID `11cce7a04a6760b1feec9be5ed09e656` (a first enrolment gave 165 / 226 / `c3e48b42...`, then replaced) |
| PUF, 100 reps, sensor off | 100 / 100 complete; 52.8 to 56.9 C; VCCINT 1.019 to 1.022 V |
| BOOT, 200 reps, sensor off after load | 190 OK, 10 TAMPER, 0 ID mismatch: every BOOT that was not stopped by the sensor rebuilt the key |
| **Clone test**: board 2 booted with board 1's helper data | **refused, ID_MISMATCH (9)** |
| Open | tamper alarms on board 2 right after bitstream load (diagnostic running); reverse clone test (board 1 with board 2's helper); `uniq/` data folder to download; uniqueness board 1 vs board 2 |

See `board2/session_log.md` for the commands and outputs in order.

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

# Board 2 session log, 8 Dec 2026

> This log is the **v3** session. v4 was built afterwards and run on both boards: see
> [`../v4_two_boards/RESULTS.md`](../v4_two_boards/RESULTS.md) (board 2's v4 data,
> including the TRNG captures and NIST results, is in `../v4_two_boards/board2/`).

Same `puf_sec.bit` / `puf_sec.hwh` as board 1 (v3, matched placement), SW0 up.
Screenshots of every step are in `screenshots/`.

## 1. First attempt (`screenshots/01_enroll_first_then_tamper.jpg`)

```
>>> c = PufChip("puf_sec.bit"); print(c.char_pair(0, 1))
(13605, 13598)
!python3 puf_campaign.py --board 2 --out uniq enroll
enrolled board 2: threshold 165 counts, 226 stable pairs, ID c3e48b42351bda8597f0a5528237a074
!python3 puf_campaign.py --board 2 --out uniq puf --cond ref --reps 100
puf_pynq.PufError: CHAR failed: TAMPER (5)          # before rep 1 finished
```

## 2. Second attempt (`screenshots/02_reenroll_then_tamper_rep2.jpg`)

Board re-enrolled (this enrolment is the one in use):

```
(13603, 13590)
enrolled board 2: threshold 167 counts, 227 stable pairs, ID 11cce7a04a6760b1feec9be5ed09e656
  ref rep 1/100  T = 48.8 C  VCCINT = 1.020 V
puf_pynq.PufError: CHAR failed: TAMPER (5)          # during rep 2
```

## 3. PUF data with the sensor off (`puf_run_log_nosensor.txt`, `screenshots/03_...`)

`pynq/nosensor.py` runs the same campaign but disables the sensor right after the
bitstream loads (the sensor only uses the measurement engine between pairs, so the
PUF counts are unaffected).

```
!python3 nosensor.py --board 2 --out uniq puf --cond ref --reps 100
  ref rep 1/100  T = 56.9 C  VCCINT = 1.021 V
  ...
  ref rep 100/100  T = 53.3 C  VCCINT = 1.020 V
```

## 4. 200 BOOTs (`screenshots/04_boot_200_nosensor.png`)

```
!python3 nosensor.py --board 2 --out uniq boot --n 200
boot 20/200: 19 ok    FAILED: BOOT failed: TAMPER (5)
boot 50/200: 49 ok
boot 62/200: 60 ok    FAILED: BOOT failed: TAMPER (5)
boot 67/200: 64 ok    FAILED: BOOT failed: TAMPER (5)
boot 72/200: 68 ok    FAILED: BOOT failed: TAMPER (5)
boot 100/200: 96 ok
boot 128/200: 123 ok  FAILED: BOOT failed: TAMPER (5)
boot 132/200: 126 ok  FAILED: BOOT failed: TAMPER (5)
boot 144/200: 137 ok  FAILED: BOOT failed: TAMPER (5)
boot 150/200: 143 ok
boot 171/200: 163 ok  FAILED: BOOT failed: TAMPER (5)
boot 172/200: 163 ok  FAILED: BOOT failed: TAMPER (5)
boot 188/200: 178 ok  FAILED: BOOT failed: TAMPER (5)
boot 200/200: 190 ok
```

All 10 failures are TAMPER; none is ID_MISMATCH. Each BOOT reloads the bitstream and
the sensor is switched off a few milliseconds later, so these alarms happen right after
loading. Board 1 gave 200 / 200 with the sensor on. The cause is in steps 6 to 8.

## 5. Clone test (`screenshots/05_clone_test_board1_helper_refused.png`)

Board 2 given board 1's genuine helper data (`helper_board1.json`, ID `7210dcb3...`):

```
c = PufChip("puf_sec.bit")
hp = json.load(open("helper_board1.json"))
c.boot(hp["helper"])
refused: BOOT failed: ID_MISMATCH (9)
```

Board 1's helper data does not work on board 2: one Hamming block has 2 bit errors,
decoding gives a different secret, and the ID check rejects it. The reverse direction
was accepted (step 10).

## 6. Sensor diagnostic (`screenshots/06_sensor_diagnostic_40_loads.png`)

40 bitstream loads in a loop; sensor state read right after each load and 0.5 s later:

```
FCLK0 before load: 62.5
0 | right after load: tamper False n 643 base 861 861 last 864 | 0.5 s later: tamper False alarms 0 base 858 858 last 864
4 | right after load: tamper False n 681 base 861 862 last 863 | 0.5 s later: tamper True  alarms 1 base 857 855 last 864
...
39 | right after load: tamper False n 708 base 861 860 last 863 | 0.5 s later: tamper False alarms 0 base 858 858 last 863
FCLK0 after: 62.5
```

1 alarm in 40 loads. The clock is 62.5 MHz (not 100 MHz), and it does not change
on reload. After 0.5 s the baselines (855 to 859) sit below the readings (862 to 864):
the baseline update rounds every negative step to at least -1 count but every small
positive step to 0, so noise pulls it down (see `hardware/README.md`).

## 7. Sensor at 100 MHz (`screenshots/07_sensor_at_100MHz_window256.png`)

```
FCLK0 after load: 62.5
pair 0/1 at this clock: (13611, 13602)
FCLK0 now: 100.0
pair 0/1 at 100 MHz: (8494, 8489)
0  tamper False ... base 535 535 last 541
42 tamper True  ... base 534 534 last 540
```

Counts scale with the clock as expected (8,494 / 13,611 = 0.624 = 62.5 / 100). With
the 256-cycle window there was still one false alarm after about 42 s, so the clock is
not the cause.

## 8. Sensor window 1,024 (`screenshots/08_sensor_window1024_no_alarms.png`)

```
c.sensor(enable=True, period=4096, shift=5, window=1024); c.clear_tamper()
0  tamper False alarms 4615 base 2149 2147 last 2156
...
59 tamper False alarms 4615 base 2150 2149 last 2156
```

No new alarm in 120 s: with the longer window the threshold (base / 32, about 67
counts) is well above the baseline offset. This is the v4 default.

## 9. Data download

`shutil.make_archive("board2_uniq", "zip", "uniq")`. In this repository:
`uniq/puf_raw.csv.gz` (100 reps), `uniq/boot.csv`, `uniq/helper_board2.json`,
`uniq/timing.csv`. `factory_secret_board2.json` was removed (private debug key).
The board's calendar clock was not set, so the timestamps in these files read 2025.

## 10. Reverse clone test, on board 1 (`../board1_v3_matched_placement/screenshots/`)

Board 1 given board 2's helper data (`helper_board2.json`, ID `11cce7a0...`):

```
FCLK0 after load: 62.5
pair 0/1: (12856, 12841)
BOOT OK -> clone ACCEPTED (bad)
helper file ID: 11cce7a04a6760b1feec9be5ed09e656
{'id': '11cce7a04a6760b1feec9be5ed09e656', 'corrected_blocks': 5}
```

Board 1 rebuilt **board 2's** key with 5 corrected blocks. The clone test fails in this
direction. The cause is in `hardware/README.md` (two-board uniqueness: the pair gaps
are 96 % set by the layout); the fix is v4 (`docs/V4_BUILD.md`).

## Status

1. Sensor false alarms: cause found (baseline rounding), fixed in v4; window 1,024 is
   the workaround on v3.
2. Data downloaded and added (`uniq/`).
3. Reverse clone test: **accepted**, the PUF is not unique with v3.
4. Uniqueness: gap correlation 0.959, inter-board Hamming distance 26.2 %.
5. Next: build v4, check `ro_route_check.tcl`, repeat steps 1 to 10 on both boards.

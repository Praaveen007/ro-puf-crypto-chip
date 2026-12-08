# Board 2 session log, 8 Dec 2026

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
loading. Board 1 gave 200 / 200 with the sensor on, so this is specific to board 2 and
is being diagnosed (sensor baselines and clock frequency after each load).

## 5. Clone test (`screenshots/05_clone_test_board1_helper_refused.png`)

Board 2 given board 1's genuine helper data (`helper_board1.json`, ID `7210dcb3...`):

```
c = PufChip("puf_sec.bit")
hp = json.load(open("helper_board1.json"))
c.boot(hp["helper"])
refused: BOOT failed: ID_MISMATCH (9)
```

Board 1's helper data does not work on board 2: its PUF bits differ, decoding gives a
different secret, and the ID check rejects it.

## Still to do

1. Sensor diagnostic (40 bitstream loads, baselines and FCLK0 after each).
2. Download `uniq/` from board 2 (enrolment, `puf_raw.csv`, `boot.csv`) and add it here.
3. Reverse clone test on board 1 with `helper_board2.json`.
4. Uniqueness: board 1 vs board 2 response bits.

# v4 TRNG captures, board 2 (10 Dec 2026)

Recorded on PYNQ-Z2 board 2 running the v4 bitstream, in the same board folder and with
the same `puf_sec.bit` as board 2's v4 enroll, PUF and BOOT runs in the parent folder
(`../clock.txt` lists all six runs in order, FCLK0 = 62.5 MHz). SW0 up (factory mode,
needed for the raw capture). Board clock times are not real dates (no RTC).

```
python3 puf_campaign.py --board 2 --out v4 trng --blocks 4
python3 puf_campaign.py --board 2 --out v4 restart
python3 puf_campaign.py --board 2 --out v4 rand --mbit 100
```

| File | Size (bytes) | Content | SHA-256 |
|---|---|---|---|
| `trng_raw_board2_1746298629_0.bin` | 1,048,576 | raw samples, one per byte (0 / 1), 46.63 % ones | `a468907f...ab1266` |
| `trng_raw_board2_1746298633_1.bin` | 1,048,576 | same, 46.64 % ones | `a54421f1...6330b0e` |
| `trng_raw_board2_1746298638_2.bin` | 1,048,576 | same, 46.59 % ones | `b6a554c4...cf4c46` |
| `trng_raw_board2_1746298642_3.bin` | 1,048,576 | same, 46.45 % ones | `89dfea42...b938231` |
| `trng_restart_board2_1746298667.bin` | 1,000,000 | 1,000 restarts x 1,000 samples | `8e1890a2...f7307816` |
| `rand_board2_1746298686.bin` | 12,500,000 | 100 Mbit of conditioned output (RAND) | `d70d0bfe...a04ae7f7` |
| `trng_meta.csv` | | per raw file: health-test result (0 failures), temperature 45.3 to 45.9 C, cycles | |

The hashes match the ones printed by the NIST tool in `../nist/`.

An earlier capture made the same afternoon in an older board folder turned out to use the
v3 bitstream (old scripts, no `clock.txt`). It was discarded before any test was run and
is not used anywhere.

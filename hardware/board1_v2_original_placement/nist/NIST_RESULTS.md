# Official NIST results, board 1 TRNG (v2 bitstream)

Run by Indra Priyadharshani M G (Team ByteForge) on Google Colab (Ubuntu) with the
official NIST tools:

- SP 800-90B: `SP800-90B_EntropyAssessment` (`ea_non_iid`, `ea_restart`), 1 bit per sample
- SP 800-22: `sts-2.1.2`, 100 bitstreams of 1,000,000 bits, binary input

Input data: the captures in the parent folder (`trng_raw_board1_*.bin`,
`trng_restart_board1_1746368413.bin`, `rand_board1_1746368425.bin`). The raw files hold
one sample (0 or 1) per byte. The tools' full outputs are in this folder.

## SP 800-90B, raw samples (non-IID track)

| File | Samples | Ones | min-entropy H (bit / sample) | Lowest estimator |
|---|---|---|---|---|
| `trng_raw_board1_1746368383_0.bin` | 1,048,576 | 39.8 % | 0.521339 | Compression |
| `trng_raw_board1_1746368387_1.bin` | 1,048,576 | 39.8 % | 0.523833 | Compression |
| `trng_raw_board1_1746368391_2.bin` | 1,048,576 | 39.8 % | **0.519443** | Compression |
| `trng_raw_board1_1746368396_3.bin` | 1,048,576 | 39.9 % | 0.523399 | Compression |

The other estimators give 0.72 to 0.94 (most common value 0.73, set by the 60 / 40 bias).
The assessed value is the lowest estimator: **H = 0.519 bit / sample**.

## SP 800-90B, restart test

| Item | Value |
|---|---|
| Data | 1,000 restarts x 1,000 samples |
| Sanity check | X_max = 651, cutoff 760: **passed** |
| H_r (rows) / H_c (columns) | 0.520518 / 0.521699 |
| Validation | **passed** |
| min(H_r, H_c, H_I) | **0.519443 bit / sample** |

## SP 800-22, conditioned output (100 x 1 Mbit)

| Item | Result |
|---|---|
| Test results (proportions) | 188, covering all 15 tests (148 non-overlapping templates, 8 random excursions, 18 random excursions variant) |
| Proportion at or above the minimum (96 / 100; 50 / 53 for random excursions) | **187 of 188** |
| Below the minimum | Serial (second statistic): 95 / 100, P-value of P-values 0.719747 |
| Smallest P-value of P-values (uniformity, limit 0.0001) | 0.000274 (one non-overlapping template): all 188 above the limit |

Reading of the Serial result: with an ideal generator, a single test result falls to
95 / 100 or lower with probability 0.0034. Over the 162 results with 100 sequences, the
chance that at least one does is about 43 %, so one result just under the line is within
what chance gives. Its P-value uniformity (0.72) is normal. It is reported as an
observation; the check is a second 100 Mbit capture in the v4 re-test (done: Serial is
100 / 100 on the v4 capture, see the link below).

## What it means for the design

- The health-test cutoffs in `rtl/ro_trng.v` (repetition count 41, adaptive proportion
  793 of 1,024) were derived for an assumed H = 0.5. The measured 0.519 is above that,
  so the cutoffs are valid for this source.
- Each 256-bit RAND output is conditioned from 1,024 raw samples: 1,024 x 0.519 = 532
  bits of assessed entropy, against 256 + 64 = 320 bits. Ascon-Hash256 is a NIST
  standard (SP 800-232) but is not on the SP 800-90B list of vetted conditioning
  functions, so full entropy is not claimed formally.
- These results are for the v2 bitstream. v4 samples the ROs through a divide-by-2
  flip-flop; the same runs on v4 data (board 2) give H = 0.733 and 187 / 188, with
  Serial at 100 / 100: [`../../v4_two_boards/board2/nist/NIST_RESULTS.md`](../../v4_two_boards/board2/nist/NIST_RESULTS.md).

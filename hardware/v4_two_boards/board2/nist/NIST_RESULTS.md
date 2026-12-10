# Official NIST results, board 2 TRNG (v4 bitstream)

Run by Indra Priyadharshani M G (Team ByteForge) on Google Colab (Ubuntu) with the
official NIST tools, on the captures in `../trng/`:

- SP 800-90B: `SP800-90B_EntropyAssessment` (`ea_non_iid`, `ea_restart`), 1 bit per sample
- SP 800-22: `sts-2.1.2`, 100 bitstreams of 1,000,000 bits, binary input

The tools' full outputs are in this folder; `ByteForge_NIST_results_v4.pdf` is her
one-page summary comparing v2 and v4. The SHA-256 hashes printed by the tool match the
files in `../trng/`.

## SP 800-90B, raw samples (non-IID track)

| File | Samples | Ones | min-entropy H (bit / sample) | Lowest estimator |
|---|---|---|---|---|
| `trng_raw_board2_1746298629_0.bin` | 1,048,576 | 46.6 % | 0.738984 | Compression |
| `trng_raw_board2_1746298633_1.bin` | 1,048,576 | 46.6 % | 0.747940 | Compression |
| `trng_raw_board2_1746298638_2.bin` | 1,048,576 | 46.6 % | 0.746707 | Compression |
| `trng_raw_board2_1746298642_3.bin` | 1,048,576 | 46.5 % | **0.733040** | Compression |

The other estimators give 0.86 to 0.99 (most common value 0.90, set by the 53 / 47 bias).
The assessed value is the lowest estimator: **H = 0.733 bit / sample**.

## SP 800-90B, restart test

| Item | Value |
|---|---|
| Data | 1,000 restarts x 1,000 samples |
| H_I used | 0.733040 |
| Sanity check | X_max = 596, cutoff 669: **passed** |
| H_r (rows) / H_c (columns) | 0.737801 / 0.750695 |
| Validation | **passed** |
| min(H_r, H_c, H_I) | **0.733040 bit / sample** |

## SP 800-22, conditioned output (100 x 1 Mbit)

| Item | Result |
|---|---|
| Test results (proportions) | 188, covering all 15 tests (148 non-overlapping templates, 8 random excursions, 18 random excursions variant) |
| Proportion at or above the minimum (96 / 100; 60 / 64 for random excursions) | **187 of 188** |
| Below the minimum | one non-overlapping template: 95 / 100, P-value of P-values 0.455937 |
| Smallest P-value of P-values (uniformity, limit 0.0001) | 0.004301: all 188 above the limit |
| Serial (both statistics) | 100 / 100 and 100 / 100 |

With an ideal generator, a single result with 100 sequences falls to 95 / 100 or lower
with probability 0.0034; over the 162 such results the chance that at least one does is
about 43 %. One result just under the line is within what chance gives, and it is a
different test from the one in the v2 run. Serial, the test just under the line in v2
(95 / 100), is 100 / 100 for both statistics on this fresh v4 capture.

## Compared with v2

| | v2 (board 1) | v4 (board 2) |
|---|---|---|
| Ones in the raw samples | 39.8 % | 46.6 % |
| Assessed min-entropy H | 0.519 | **0.733** |
| Restart sanity check and validation | passed | passed |
| SP 800-22 results at or above the minimum | 187 / 188 (Serial 95 / 100) | 187 / 188 (one template 95 / 100) |
| Smallest P-value of P-values | 0.000274 | 0.004301 |

The v2 and v4 data come from different boards as well as different designs, so the
difference cannot be assigned to the design alone.

## What it means for the design

- The health-test cutoffs in `rtl/ro_trng.v` (repetition count 41, adaptive proportion
  793 of 1,024) were derived for an assumed H = 0.5. The measured 0.733 is above that,
  so the cutoffs are valid (and conservative) for this source.
- Each 256-bit RAND output is conditioned from 1,024 raw samples: 1,024 x 0.733 = 751
  bits of assessed entropy, against 256 + 64 = 320 bits needed. Ascon-Hash256 is a NIST
  standard (SP 800-232) but is not on the SP 800-90B list of vetted conditioning
  functions, so full entropy is not claimed formally.
- These results are for one board at room temperature (45 to 46 C die temperature).

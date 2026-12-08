# PUF security chip - statistical evaluation

> Source: board measurements from campaign_data.

## 1. PUF quality

1 board(s), 512 RO pairs each; the key uses 210 of the 225+ pairs above the enrollment threshold (calibrated to keep the top 44%).

| Metric | Value | Ideal |
|---|---|---|
| Uniformity | 48.05 % (sd 0.00, 95 % CI ± -) | 50 % |
| Uniqueness / bit-aliasing | needs 2 or more boards | 50 % |

**Reliability (bit errors against the enrollment measurement)**

| Condition | Measurements | Die temp. (C) | All pairs: reliability (worst) | Stable pairs: reliability (worst) | Key failures seen | Key failure prob. (per-bit rates / 95 % bound) |
|---|---|---|---|---|---|---|
| ref | 999 | 45.5 (44.9-45.9) | 99.40 % (98.63 %) | 100.00 % (100.00 %) | 0 / 999 | 0 / 4.5e-07 |
| hot | 300 | 45.0 (44.5-45.3) | 99.33 % (98.63 %) | 100.00 % (100.00 %) | 0 / 300 | 0 / 5.0e-06 |

Key failures seen: re-measurements whose key bits would NOT be corrected (a 15-bit block with 2 or more errors). Key failure probability, worst board: (a) every key bit at its own measured error rate; (b) every key bit at the 95 % upper confidence bound of the pooled key-bit error rate - with few or no errors observed, (b) is limited by the number of measurements, so more repetitions lower it.

**WARNING - layout bias (board 1):** the RO frequencies form 2 separate clusters (sizes [791, 233]), i.e. placement/routing differences, not silicon variation. 167 of 512 pairs straddle two clusters and 100 % of their bits are predicted by the layout alone; **156 of the 210 key pairs are such layout bits**, which every board with the same bitstream would reproduce. Fix the RO placement (identical layout for both ROs of a pair) before claiming uniqueness or clone resistance.

**Ring-oscillator statistics**

| Board | Mean RO freq. (MHz) | Spread (% sd) | Repeat noise (counts sd) | Median pair difference | Threshold (counts) | Temp. coeff. (%/C) |
|---|---|---|---|---|---|---|
| 1 | 725.4 | 6.22 | 8.66 | 1310 | 1546 | - |

Response autocorrelation, lags 1-8: -0.011, -0.033, 0.001, -0.009, -0.019, 0.026, 0.048, -0.075 (95 % noise band ± 0.087).

## 2. Key regeneration at power-up (BOOT)

1000 of 1000 boots succeeded (boards 1). Failure rate 0.00e+00, exact 95 % interval 0.00e+00 - 3.68e-03.
Corrected blocks per boot: mean 0.00, max 0 (code limit: 1 error per block); histogram {'0': 1000}. Die temperature 44.8-46.8 C.

## 3. True random number generator

| Raw file | Samples | Ones (95 % CI) | max abs autocorr. (band) | P(1 after 0) / P(1 after 1) | H_MCV | H_Markov | zlib ratio |
|---|---|---|---|---|---|---|---|
| trng_raw_board1_1746368383_0.bin | 1048576 | 39.81 % (39.71-39.90) | 0.0026 (0.0019) | 0.398 / 0.397 | 0.729 | 0.729 | 0.978 |
| trng_raw_board1_1746368387_1.bin | 1048576 | 39.84 % (39.74-39.93) | 0.0033 (0.0019) | 0.399 / 0.398 | 0.730 | 0.730 | 0.978 |
| trng_raw_board1_1746368391_2.bin | 1048576 | 39.81 % (39.71-39.90) | 0.0022 (0.0019) | 0.398 / 0.398 | 0.729 | 0.729 | 0.978 |
| trng_raw_board1_1746368396_3.bin | 1048576 | 39.87 % (39.78-39.97) | 0.0027 (0.0019) | 0.399 / 0.399 | 0.731 | 0.730 | 0.978 |

H_MCV and H_Markov are Python versions of two SP 800-90B estimators (bits per sample). The design's health tests assume 0.5 bit/sample; the official value is the minimum over all estimators of NIST's `ea_non_iid` tool (commands below).

Restart test (1000 restarts x 1000 samples, H_I = 0.729): largest row count 651, column count 647, cutoff 672 -> PASS; row/column MCV 0.730 / 0.730.

Conditioned output (Ascon-Hash256), 100 sequences of 1 Mbit, SP 800-22 subset:

| Test | Pass proportion | Minimum acceptable | Result | p-value uniformity |
|---|---|---|---|---|
| frequency | 0.990 | 0.960 | PASS | 0.4944 |
| block_frequency | 0.990 | 0.960 | PASS | 0.8343 |
| runs | 1.000 | 0.960 | PASS | 0.7598 |
| longest_run | 0.990 | 0.960 | PASS | 0.8165 |
| cusum | 0.990 | 0.960 | PASS | 0.0252 |
| approx_entropy | 1.000 | 0.960 | PASS | 0.8343 |

## 4. Tamper sensor

Idle run: 0.49 h, 0 false alarm(s); rate upper bound (95 %) 6.170 per hour; die temperature 42.5-45.0 C.

| PL clock (MHz) | Step | Trials | Detected | Rate (95 % CI) | Key wiped |
|---|---|---|---|---|---|
| 83.3 | -16.7 % | 20 | 20 | 1.00 (0.83-1.00) | 20 |
| 90.9 | -9.1 % | 20 | 20 | 1.00 (0.83-1.00) | 20 |
| 100.0 | +0.0 % | 20 | 0 | 0.00 (0.00-0.17) | 0 |
| 111.1 | +11.1 % | 20 | 20 | 1.00 (0.83-1.00) | 20 |
| 125.0 | +25.0 % | 20 | 20 | 1.00 (0.83-1.00) | 20 |

Alarm threshold of the design: change > baseline >> 5 = 3.1 %. The PS clock can only be set to 1000 MHz / integer, so the smallest step available on the board is about 9 %.

## 5. Latency (100 MHz)

| Command | Runs | Cycles (median) | Time (us) | Python call incl. overhead (us) |
|---|---|---|---|---|
| ENROLL | 1 | 2116585 | 21165.8 | - |
| BOOT | 10 | 2107060 | 21070.6 | 34701 |
| AUTH | 100 | 23 | 0.2 | 383 |
| SESSION | 100 | 23 | 0.2 | 284 |
| ENC_64B | 100 | 94904 | 949.0 | 2056 |
| ENC_1KB | 100 | 1432246 | 14322.5 | 23542 |
| RAND_256b | 100 | 9252 | 92.5 | 433 |
| HASH_64B | 100 | 115078 | 1150.8 | 2184 |
| HASH_1KB | 100 | 1855806 | 18558.1 | 30099 |
| CHAR_pair | 100 | 4117 | 41.2 | 228 |
| TRNG_CAP_1kbit | 100 | 9221 | 92.2 | 4283 |

## Figures

![Intra-chip (same chip, re-measured) vs inter-chip (different chips) Hamming distance.](fig_intra_inter_hd.png)

*Intra-chip (same chip, re-measured) vs inter-chip (different chips) Hamming distance.*

![Bit-error rate against the enrollment response versus die temperature.](fig_reliability_vs_temp.png)

*Bit-error rate against the enrollment response versus die temperature.*

![Distribution of the 1024 PUF ring-oscillator frequencies per board.](fig_ro_frequency.png)

*Distribution of the 1024 PUF ring-oscillator frequencies per board.*

![Enrollment response of every board (rows) - should look like noise.](fig_responses.png)

*Enrollment response of every board (rows) - should look like noise.*

![How many of the 14 code blocks needed a correction at each power-up.](fig_boot_corrections.png)

*How many of the 14 code blocks needed a correction at each power-up.*

![Raw TRNG samples: autocorrelation (dashed = 95 % noise band) and run lengths.](fig_trng_raw.png)

*Raw TRNG samples: autocorrelation (dashed = 95 % noise band) and run lengths.*

## Official NIST tools (run on a PC)

```
# SP 800-90B entropy assessment (github.com/usnistgov/SP800-90B_EntropyAssessment, cpp/)
./ea_non_iid -v trng_raw_board1_<t>_0.bin 1        # 1 bit per sample, 1,048,576 samples
./ea_restart -v trng_restart_board1_<t>.bin 1 <H_I>  # H_I = result of ea_non_iid
# SP 800-22 statistical test suite (sts-2.1.2) on the conditioned output, 100 x 1 Mbit
./assess 1000000   # input file rand_board1_<t>.bin, binary format, 100 bitstreams
```

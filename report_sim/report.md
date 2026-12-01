# PUF security chip - statistical evaluation

> **Source: SIMULATION** (behavioural RO model calibrated to published RO-PUF data, tb_puf_stats.v). These are model numbers, not silicon or FPGA measurements.

## 1. PUF quality

8 board(s), 256 RO pairs each; the key uses 105 of the 113+ pairs above the enrollment threshold (calibrated to keep the top 44%).

| Metric | Value | Ideal |
|---|---|---|
| Uniformity | 48.83 % (sd 3.41, 95 % CI ± 2.85) | 50 % |
| Uniqueness (inter-chip HD) | 50.67 % (sd 2.65, 28 board pairs, range 45.70-54.69) | 50 % (sd 3.12) |
| Bit-aliasing | 48.83 % (sd 16.79) | 50 % |
| Min-entropy per response bit (from aliasing) | 0.684 bit | 1 bit |

**Reliability (bit errors against the enrollment measurement)**

| Condition | Measurements | Die temp. (C) | All pairs: reliability (worst) | Stable pairs: reliability (worst) | Key failures seen | Key failure prob. (per-bit rates / 95 % bound) |
|---|---|---|---|---|---|---|
| repeat | 8 | 25.0 (25.0-25.0) | 99.95 % (99.61 %) | 100.00 % (100.00 %) | 0 / 8 | 0 / 4.9e-01 |
| t+30 | 8 | 55.0 (55.0-55.0) | 95.61 % (94.14 %) | 100.00 % (100.00 %) | 0 / 8 | 0 / 4.9e-01 |
| t+60 | 8 | 85.0 (85.0-85.0) | 91.60 % (88.28 %) | 99.79 % (99.15 %) | 0 / 8 | 0 / 7.5e-01 |
| vdd-10% | 8 | 25.0 (25.0-25.0) | 90.77 % (88.28 %) | 100.00 % (100.00 %) | 0 / 8 | 0 / 4.9e-01 |

Key failures seen: re-measurements whose key bits would NOT be corrected (a 15-bit block with 2 or more errors). Key failure probability, worst board: (a) every key bit at its own measured error rate; (b) every key bit at the 95 % upper confidence bound of the pooled key-bit error rate - with few or no errors observed, (b) is limited by the number of measurements, so more repetitions lower it.

Identification: intra-HD 5.52 ± 3.88 %, inter-HD 50.67 ± 2.60 %; threshold 32.56 % gives an equal error rate of 1.7e-12 (normal fits, an extrapolation; separation 9.7 sd).

**Ring-oscillator statistics**

| Board | Mean RO freq. (MHz) | Spread (% sd) | Repeat noise (counts sd) | Median pair difference | Threshold (counts) | Temp. coeff. (%/C) |
|---|---|---|---|---|---|---|
| 0 | 250.0 | 0.74 | - | 19 | 23 | -0.081 |
| 1 | 250.0 | 0.75 | - | 20 | 23 | -0.082 |
| 2 | 250.1 | 0.73 | - | 16 | 18 | -0.082 |
| 3 | 250.0 | 0.73 | - | 19 | 21 | -0.081 |
| 4 | 250.1 | 0.79 | - | 18 | 20 | -0.082 |
| 5 | 250.0 | 0.69 | - | 17 | 19 | -0.081 |
| 6 | 249.8 | 0.75 | - | 19 | 21 | -0.081 |
| 7 | 250.1 | 0.76 | - | 17 | 21 | -0.081 |

Response autocorrelation, lags 1-8: 0.036, -0.005, 0.020, 0.016, 0.005, -0.029, 0.005, -0.027 (95 % noise band ± 0.122).

## Figures

![Intra-chip (same chip, re-measured) vs inter-chip (different chips) Hamming distance.](fig_intra_inter_hd.png)

*Intra-chip (same chip, re-measured) vs inter-chip (different chips) Hamming distance.*

![Bit-error rate against the enrollment response versus die temperature.](fig_reliability_vs_temp.png)

*Bit-error rate against the enrollment response versus die temperature.*

![Distribution of the 1024 PUF ring-oscillator frequencies per board.](fig_ro_frequency.png)

*Distribution of the 1024 PUF ring-oscillator frequencies per board.*

![Enrollment response of every board (rows) - should look like noise.](fig_responses.png)

*Enrollment response of every board (rows) - should look like noise.*

![Bit-aliasing: per pair, the share of boards that answer 1.](fig_bit_aliasing.png)

*Bit-aliasing: per pair, the share of boards that answer 1.*

## Official NIST tools (run on a PC)

```
# SP 800-90B entropy assessment (github.com/usnistgov/SP800-90B_EntropyAssessment, cpp/)
./ea_non_iid -v trng_raw_board1_<t>_0.bin 1        # 1 bit per sample, 1,048,576 samples
./ea_restart -v trng_restart_board1_<t>.bin 1 <H_I>  # H_I = result of ea_non_iid
# SP 800-22 statistical test suite (sts-2.1.2) on the conditioned output, 100 x 1 Mbit
./assess 1000000   # input file rand_board1_<t>.bin, binary format, 100 bitstreams
```

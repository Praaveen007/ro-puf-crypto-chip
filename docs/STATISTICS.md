# Measurement campaign and statistical analysis (PYNQ-Z2)

This is the plan for the hardware evidence in the Stage 2 submission. Three
tools do the work:

1. `vivado/build_pynq_z2.tcl`: bitstream plus utilization, timing and power reports.
2. `pynq/puf_campaign.py`: runs on the board and logs every measurement with the die temperature.
3. `scripts/puf_analysis.py`: runs on a PC and produces the report, tables, figures and confidence intervals.

## Why the PYNQ-Z2 (not the Boolean board)

| Need | PYNQ-Z2 (Zynq XC7Z020) | Boolean (Spartan-7 XC7S50) |
|---|---|---|
| Fits the design (~17,500 LUT est., 32 BRAM for the TRNG buffer) | 33 % of 53,200 LUT, 32 of 140 BRAM | 54 % of 32,600 LUT, 32 of 75 BRAM |
| Collect millions of samples | ARM + Python over AXI, saved straight to the SD card | needs a new UART bridge and a PC logger |
| Log die temperature and supply with each reading | XADC through Linux, automatic | extra logic |
| Change the clock for tamper tests | `Clocks.fclk0_mhz` from Python | not possible without a new PLL design |
| 1,000 automatic power-ups | reload the bitstream from Python | manual |
| Ready-made files | build Tcl, XDC, driver, notebook, campaign script | none |

The Boolean board would only add a different FPGA family. Comparing PUF
responses across two different chip types does not measure uniqueness.

## How many boards

- **Uniqueness and bit-aliasing need several boards of the same type.**
  - 1 board: no uniqueness figure.
  - 3 boards: 3 pairs, a rough figure.
  - 5 boards: 10 pairs, the usual minimum in papers.
- Borrow lab boards: every board needs only the bitstream, about 30 minutes for `enroll` + `puf`, and the `campaign_data` folder copied back.
- With **one board**, the report still gives reliability, key failure, boot, TRNG, sensor and timing. It marks uniqueness as "needs 2 or more boards".
- A partial substitute is a second bitstream with the RO Pblock moved, e.g. `CLOCKREGION_X0Y1` in `vivado/puf_sec_ro.xdc`, used as "board 101". If you use it, label it "different placement on one die". It is not a second chip.

## Protocol (per board)

Put `puf_sec.bit`, `puf_sec.hwh` and everything in `pynq/` in one folder on the board. Run the steps in a Jupyter terminal with `sudo python3 puf_campaign.py --board N ...` (or prefix with `!` in a notebook). Set SW0 **up** (factory mode) for every step.

| # | Command | Time (est.) | Gives |
|---|---|---|---|
| 1 | `enroll` | 1 min | threshold, helper data, ID |
| 2 | `puf --cond ref --reps 1000` | 5 min | reliability at room temperature; tight bounds on the key failure rate |
| 3 | `puf --cond hot --reps 300` while heating the board slowly (hair dryer from ~30 cm, or a box with a lamp). Keep the XADC die temperature **below 85 C** (the xc7z020-1 limit). | 10 min | reliability versus temperature (the X axis is the measured die temperature) |
| 4 | `puf --cond cold --reps 300`: board cooled in a sealed bag in a fridge for 30 min, measured as it warms up. Wipe off any condensation before power-up. | 10 min | low-temperature end |
| 5 | `boot --n 1000` | ~20 min | power-up key regeneration rate with an exact 95 % interval |
| 6 | `trng --blocks 4` | 2 min | 4 x 1,048,576 consecutive raw samples (SP 800-90B input) |
| 7 | `restart` | 3 min | 1000 x 1000 restart matrix (SP 800-90B restart test) |
| 8 | `rand --mbit 100` | ~5-10 min | 100 x 1 Mbit conditioned output (SP 800-22 input) |
| 9 | `sensor-idle --minutes 60`; vary the temperature during it | 60 min | false-alarm rate while the adaptive baseline tracks slow drift |
| 10 | `sensor-clock --trials 20` | 5 min | detection rate for clock steps of -17 %, -9 %, +11 % and +25 % |
| 11 | `timing --n 100` | 1 min | latency of every command |

Then copy `vivado/out/utilization.txt`, `power.txt` and `timing.txt` into `campaign_data/` so they appear in the report. Copy `campaign_data/` to the PC; keep one folder per board.

Before using a board, do a dry run on any PC with `python3 pynq/puf_campaign.py --mock --board 1 quick`. Mock output is labelled MOCK everywhere.

## Analysis (PC)

```bash
pip install numpy matplotlib scipy
python3 scripts/puf_analysis.py --selftest                 # estimators vs NIST worked examples
python3 scripts/puf_analysis.py b1/campaign_data b2/campaign_data b3/campaign_data -o report
```

`report/report.md` contains:

- **PUF quality**:
  - uniformity, uniqueness and bit-aliasing, with sd and 95 % CI
  - min-entropy per response bit (decides the BCH strength: with t = 18 the helper data can reveal up to 124 bits, so a full 128-bit secret needs at least 0.99 bit per response bit)
  - reliability per condition, for all pairs and for the key pairs
  - key failures observed (offline replay of the error-correcting code on every re-measurement: BCH(255,131) by default, `--nb 14` for data from the older Hamming bitstreams)
  - key failure probability:
    - (a) every key bit at its own measured error rate
    - (b) every key bit at the 95 % upper bound of the pooled key-bit error rate
  - identification threshold and equal error rate
  - RO frequency, spread, noise and temperature coefficient
  - response autocorrelation
- **Boot**: success rate with an exact (Clopper-Pearson) interval and the corrections needed per power-up.
- **TRNG**:
  - bias, autocorrelation, Markov transitions and run lengths
  - min-entropy from Python versions of the SP 800-90B MCV and Markov estimators
  - restart sanity test
  - SP 800-22 subset on the conditioned output: frequency, block frequency, runs, longest run, cusum, approximate entropy
- **Sensor**: false alarms per hour (Poisson 95 % upper bound) and detection rate per clock step.
- **Latency** and **Vivado** resources, power and slack.
- Figures `fig_*.png` for the slides.

**Official numbers**: the report prints the commands for NIST's tools.

```
SP 800-90B: ./ea_non_iid -v trng_raw_boardN_*.bin 1     (then ea_restart with its H)
SP 800-22 : sts-2.1.2 ./assess 1000000 on rand_boardN_*.bin, 100 bitstreams
```

Quote the NIST tools' results in the report. The Python estimators are a cross-check only.

## Simulation report (no board)

```bash
python3 scripts/puf_analysis.py --sim-csv sim/puf_char.csv -o report_sim
```

This gives the same PUF tables from the 8 simulated chips. The report is
labelled SIMULATION: it comes from the behavioural model, not a measurement.

## How to state the results

- Say which numbers are **measured** (board), **simulated** (model) or **assumed** (e.g. 0.5 bit/sample before the NIST run).
- With 0 failures in n trials, report "< 3/n at 95 % confidence", not "0 %".
- Report the die temperature range actually reached, not the room temperature.
- The PYNQ-Z2 cannot change VCCINT. Supply-voltage robustness is covered only by simulation (supply -10 %) and the sensor tests (supply -6 % in simulation).

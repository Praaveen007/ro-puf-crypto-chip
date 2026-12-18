# PUF-keyed security chip for microcontrollers (RTL, simulation, PYNQ-Z2)

A small chip that sits next to **any microcontroller** (SPI, 4 wires) and gives it:
an identity that cannot be cloned, encryption with tamper detection, firmware /
data hashing, true random numbers, a tamper sensor that wipes the keys, and a
debug port that only the manufacturer can open.
**No key is ever stored**: it is regenerated from the chip's own silicon
fingerprint (ring-oscillator PUF) at every power-up.

The whole design is written in synthesizable Verilog-2001. It was simulated
with Icarus Verilog and checked against the official NIST Ascon test vectors,
and the PYNQ driver was co-simulated against the RTL. It has since been built in
Vivado and measured on PYNQ-Z2 boards: see **[hardware/README.md](hardware/README.md)**.

**Board results so far (PYNQ-Z2, room temperature; measured with the earlier
Hamming(15,11) error-correction build, before the BCH(255,131) upgrade below):**
- Board 1 (v3, matched RO placement): 200 / 200 BOOTs, 0 corrected blocks, 0 / 63,000
  key-bit errors; RO spread 6.3 % -> 2.3 % after the placement fix; uniformity 49.0 %.
- Board 1 (v2): 1,000 / 1,000 BOOTs; 80 / 80 clock-step attacks detected with keys wiped;
  raw TRNG **0.519 bit/sample** with the official NIST SP 800-90B tool (restart test passed);
  official NIST SP 800-22 suite on 100 Mbit: 187 of 188 results at or above the minimum
  ([results](hardware/board1_v2_original_placement/nist/NIST_RESULTS.md)).
- Board 2 (same bitstream): enrolled (227 stable pairs, its own ID); board 2 refuses
  board 1's helper data (ID_MISMATCH).
- **v4 on two boards (identical ROs with fixed routing): both clone-test directions are
  refused (10 of 10 each)**; pair-gap correlation 0.96 -> 0.33, inter-board Hamming
  distance 26 % -> 41 %, 200 / 200 BOOTs on each board with the sensor on
  ([results](hardware/v4_two_boards/RESULTS.md)).
- **Two boards, same v3 bitstream: uniqueness fails.** The pair gaps of the two boards
  are 96 % the same (correlation 0.959, inter-board Hamming distance 26.2 %), and
  board 1 **accepted** board 2's helper data (5 corrected blocks). The bits follow the
  layout, not the silicon. v4 fixes the cause (identical ROs with copied, fixed loop
  routing): [docs/V4_BUILD.md](docs/V4_BUILD.md). Analysis: `scripts/uniq_boards.py`.
- The PL clock on both boards is 62.5 MHz (measured), not 100 MHz; times below are
  corrected. A rare tamper-sensor false alarm on board 2 was traced to the baseline
  rounding and is fixed in v4.

---

## 1. What is new (novelty)

| # | Method | Why it matters | Closest prior work |
|---|---|---|---|
| 1 | **One ring-oscillator array and one measurement engine, three jobs.** Pair comparison = PUF key; XOR-sampled jitter = TRNG (with NIST SP 800-90B-style health tests); two dedicated ROs with an adaptive baseline = supply / temperature / clock tamper sensor that zeroizes the keys | three security primitives for roughly the area of one; the sensor also stops voltage-fault attacks on the PUF itself | unified PUF + TRNG (Baturone et al., IEEE IoT-J 2022; Yang et al., JSTS 2024) without the sensor/zeroize path |
| 2 | **One Ascon permutation (NIST SP 800-232, 2025) for everything.** TRNG conditioning, fuzzy-extractor key derivation with helper-data binding, device authentication, session keys, data encryption, hashing, debug tokens | a single small engine instead of AES + SHA + HMAC + DRBG blocks | Najork et al., J. Cryptographic Engineering 2025: single Ascon engine, but pre-standard Ascon v1.2 and a *mocked* PUF |
| 3 | **Storage-free key management for any MCU.** Public helper data lives in the MCU's flash; keys exist only in the vault while powered; a factory challenge-response / session-key table lets a server talk to the device without the master key ever leaving the chip | works in processes with no on-chip NVM (student shuttles), and copying the flash gives an attacker nothing | PUF-based key storage is known; the complete MCU-companion protocol and command set are this work |
| 4 | **PUF-locked debug / scan.** Debug opens only for a MAC under a PUF-derived debug key; opening it wipes every key first and blocks BOOT, so scan chains can never dump a key | closes the classic scan-chain key-extraction path of fabricated chips | secure-scan countermeasures exist; PUF-keyed unlock + wipe is our integration |
| 5 | **Fail-safe by construction.** BOOT never releases a wrong key (ID check), tampered helper data is rejected, raw PUF / TRNG data only in factory mode | no silent failure modes | – |

Honest framing for the abstract: the individual primitives are known; the
contribution is their **integration into one tiny, self-keying, tamper-aware
companion chip for microcontrollers**, verified end to end and carried towards
tapeout.

## 2. Architecture

```
  Microcontroller ──SPI──┐                         PYNQ Zynq PS ──AXI4-Lite──┐
                         ▼                                                    ▼
 ┌─────────────────────────────── puf_sec_core ─────────────────────────────────┐
 │ command FSM + register file (ENROLL, BOOT, AUTH, SESSION, ENC, DEC, HASH,    │
 │ RAND, DBG_CHAL/UNLOCK/LOCK, ZEROIZE, CHAR, TRNG_RAW, CLR_TAMPER, ABORT)      │
 │                                                                              │
 │  ro_array (1024 PUF ROs + 2 sensor ROs)                                      │
 │     ├── ro_meas: pair counter ── PUF bits ─► fuzzy extractor (code-offset,   │
 │     │                                         BCH(255,131), corrects 18 bits)│
 │     ├── ro_trng: XOR sampler + RCT/APT health tests ─► Ascon conditioning     │
 │     └── ro_sensor: adaptive baseline ─► tamper ─► zeroize                     │
 │                                                                              │
 │  key vault: K_auth, K_data, K_dbg, K_sess (no bus address)                   │
 │  ascon_core: Ascon-AEAD128 + Ascon-Hash256 (shared by every function)        │
 └──────────────────────────────────────────────────────────────────────────────┘
```

Key derivation (s = secret from the TRNG, r = PUF response bits):
- enroll: `W = r XOR BCHEnc(s)` (s = 131 bits, r = 255 stable-pair bits); helper data = {header, stability mask, W, ID}, 29 words
- boot: `s = BCHDec(r' XOR W)`; up to 18 of the 255 bits may flip (about 7 %)
- `Ascon-Hash256(0x02 || s)` → ID ‖ K_dbg; `Ascon-Hash256(0x01 || s || mask || W)` → K_auth ‖ K_data
- BOOT succeeds only if the recomputed ID equals the stored one.

## 3. Constraints the design is built for

| Constraint | Design answer |
|---|---|
| small area (student shuttle) | Ascon unroll 1 on the ASIC top; ROs are 4 cells each; one shared measurement engine |
| no on-chip NVM | PUF key + public helper data in the MCU flash; tamper latch lasts until reset (documented limit) |
| few pins | SPI (4) + clock, reset, factory pin, status pins |
| PUF noise (temperature, voltage) | factory calibration keeps only the most stable pairs; BCH(255,131) ECC corrects 18 flipped bits; ID check |
| 128-bit security | 131-bit secret, 128-bit keys, Ascon-AEAD128 / Ascon-Hash256 |
| standards | NIST SP 800-232 (Ascon), SP 800-90B-style health tests |
| verification | logic in RTL simulation; PUF/TRNG quality only on hardware (≥ 3 boards) |

## 4. Verification results

All runs are reproducible with `scripts/run_all.sh`; logs are in `build/`.

| Test | What it checks | Result |
|---|---|---|
| BCH(255,131) t = 18 vs Python reference | encoder and decoder against `scripts/ecc/bch255.py` on 1,606 vectors: 0 to 18 flipped bits corrected (1,166 / 1,166), 19 to 40 flipped bits reported as failures (440 / 440); decode at most ~1,560 cycles | **1,606 / 1,606** |
| Hamming(15,11), exhaustive (ECC = 0 build) | all 2,048 messages x (no error + each of 15 single errors) = 32,768 cases | PASS |
| RO measurement engine | count = f_RO x window, repeatability, single mode, window scaling, supply and temperature behaviour | PASS |
| TRNG health tests | good source passes; stuck source caught by RCT; 90 %-biased source caught by APT; restart clears | PASS |
| **System test, 2 chips over AXI** | 87 checks in 14 groups: access rules, enrollment with factory calibration, boot after power cycle, AUTH, ENC/DEC/HASH/RAND, session keys, temperature +20 to +80 C, 5 kinds of tampered helper data, **clone test**, PUF-locked debug, full register-space key-leak scan, tamper sensor (slow drift, supply -6 %, clock 100 to 125 MHz, attack during encryption), dead entropy source, characterisation incl. the TRNG capture buffer over AXI, command handling; BCH: 16 flipped bits corrected, 40 refused before any wrong secret reaches the key path, codec registers cleared after every command | **87 / 87 PASS** |
| Independent spec check (Python) | every ID, key, response, ciphertext, digest and token in the transcript recomputed from the specification with the Python Ascon reference (s = Hash(TRNG), W = r XOR Enc(s), ID/K_dbg/K_auth/K_data for enroll and boot, AUTH, SESSION, 5 x ENC, HASH, RAND conditioning, debug token) | **36 / 36** |
| SPI / microcontroller path (ASIC top) | 13 checks: register access, burst transfers, ENROLL/BOOT/AUTH/ENC/DEC over SPI, scan-enable gated by the debug lock | **13 / 13 PASS** |
| Driver co-simulation (cocotb + Icarus) | the real `pynq/puf_pynq.py` drives the RTL: calibrate, enroll, TRNG capture + restart matrix, save/load helper file, boot, server CRP table, session key + server-side decryption, ENC/DEC, HASH, RAND, debug unlock | **PASS** |
| Mutation test | 10 deliberate security bugs injected (BOOT skips ID check, debug unlock keeps keys, ECC never corrects, BOOT accepts a decoder failure, decoder keeps a copy of s, sensor never alarms, debug key on the bus, TRNG health tests off, raw PUF data without factory pin, TRNG capture readable in the field): the system test must fail for each | **10 / 10 caught** |
| TRNG capture buffer | `TRNG_CAP`: every stored word equals the raw word from the TRNG, in order (contiguous samples for SP 800-90B), length control, factory-only read-out, dead source flagged, ASIC build answers BAD_CMD | **18 / 18 PASS** |
| Statistics estimators | `puf_analysis.py --selftest`: SP 800-22 frequency / runs / cusum reproduce NIST's worked examples; MCV and Markov estimators on ideal, biased and correlated data; Clopper-Pearson bound | **PASS** |
| Lint (Verilator -Wall, ASIC variant) | no errors, no latches, no multiple drivers (only width / unused-signal notes) | clean |

Selected outcomes from the system test:
- Factory calibration chose a threshold of 4 counts, keeping the 260 most stable pairs out of 512 (255 needed).
- BOOT reproduced the key at +20, +40, +60 and +80 C (0, 1, 2 and 3 bits corrected; the code corrects 18).
- Chip B, booted with chip A's helper data, was refused (ID_MISMATCH).
- Chip A and chip B differ in 132 of 255 response bits (52 %).
- Every attack listed in the table raised the tamper flag and wiped the keys.

Timing (cycle counts from the simulation and the boards; times at the measured
board clock of 62.5 MHz):
- BOOT takes about 512 x (window + 16) cycles = 2.1 M cycles, i.e. ~34 ms with the
  4096-cycle FPGA window (21 ms at 100 MHz).
- ENROLL takes the same plus ~0.15 ms of TRNG.
- AUTH takes 23 cycles = 0.37 microseconds (UNROLL = 2).
- RAND (256 bits) takes about 148 microseconds, about 1.7 Mbit/s.

### Size (Yosys estimates, before Vivado / OpenLane)

| Target | Estimate | Note |
|---|---|---|
| PYNQ-Z2 (xc7z020) | ~17,700 LUT (33 %), ~6,500 FF, 32 BRAM36 (23 %) | 1,026 ROs use ~4,100 LUTs; the BRAMs are the 1 M-sample TRNG capture buffer (FPGA only); real numbers in `vivado/out/utilization_hier.txt` |
| ASIC, generic gates | ~57,500 cells incl. ~6,400 flip-flops and 4,104 RO cells | needs a full MPW slot (e.g. SCL 180 nm via C2S). A Tiny Tapeout tile only fits a reduced **PUF test chip** (RO array + measurement + SPI), which is a sensible first tapeout |

## 5. PUF quality in the calibrated model (8 simulated chips)

| Metric | Value | Ideal |
|---|---|---|
| uniformity (fraction of 1s) | 48.0 % (44.9 - 55.5) | 50 % |
| uniqueness (chip-to-chip Hamming distance) | 50.4 % (45.7 - 55.5) | 50 % |
| bit-aliasing | 48.0 % (sd 17.0) | 50 % |
| reliability, repeated measurement | 98.4 % all pairs, **100 %** of key pairs | 100 % |
| reliability, +30 C | 95.9 % all pairs, **100 %** of key pairs | 100 % |
| reliability, +60 C | 91.9 % all pairs, **99.7 %** of key pairs | 100 % |
| reliability, supply -10 % | 91.2 % all pairs, **99.8 %** of key pairs | 100 % |

"Key pairs" = the 44 % most stable pairs chosen at enrollment. This selection is
why the key survives conditions where ~9 % of raw bits flip.

These are the v4 numbers: the divide-by-2 flip-flop halves the counts (about 1,280 per
1,024-cycle window in the model), so a 1-count quantisation step is twice as large and
the raw-bit reliability is slightly lower than in v3 (99.95 % on repeat). On the board
the window is 4,096 cycles, about 8,000 or more counts. The simulated chips differ only
by modelled silicon variation, so their uniqueness (50.4 %) is the target the boards
must reach; with v3 two real boards gave 26.2 % (`hardware/README.md`).

`report_sim/report.md` is the full statistical report of these 8 simulated chips
(made by `scripts/puf_analysis.py`, the same script you will run on board data).

These numbers come from the behavioural RO model calibrated to Maiti et al.
(HOST 2010). They validate the flow and the scripts; **your paper needs the same
table measured on real boards** (notebook section 2 produces it with the same
`puf_stats.py`).

## 6. Known limits (say them before a judge does)

1. **ECC margin.** BCH(255,131) corrects 18 of 255 bits (about 7 %), so a BOOT
   failure stays below one in a million up to a raw bit-error rate of about 2 % in
   the selected pairs (the earlier Hamming(15,11) x 14 code failed 13 % of BOOTs at
   1 %). The real bit-error rate across temperature and voltage must be measured on
   the fabricated chips.
2. **Sensor speed.** It detects supply, temperature and clock-frequency changes
   that last at least a sensor window (1,024 cycles, ≈16 µs at 62.5 MHz). Single-cycle clock
   glitches or nanosecond voltage spikes need a delay-line (TDC) sensor (future work).
3. **TRNG entropy** was assessed with the official NIST SP 800-90B tool on v2 board
   data: 0.519 bit/sample, above the 0.5 assumed for the health-test cutoffs. Full
   entropy is not claimed, because Ascon-Hash256 is not on SP 800-90B's list of vetted
   conditioners. One SP 800-22 result (Serial, 95/100) is just under its minimum; it is
   rechecked on a second capture with v4, and v4's divided RO outputs are assessed again
   (`hardware/board1_v2_original_placement/nist/NIST_RESULTS.md`).
4. **No power-analysis masking** yet (v2: masked Ascon using our own TRNG).
5. **Factory pin**: in silicon it must be left unbonded or fused after enrollment;
   on the PYNQ board it is switch SW0 (demo only).
6. **Helper-data attacks**: helper data is bound into the key and checked via the
   ID, but adaptive helper-data manipulation attacks on code-offset schemes are an
   active research topic; cite and discuss them.
7. **FPGA uniqueness.** With v3 (matched placement, free routing) two boards gave
   pair gaps that were 96 % the same, and one clone test direction was accepted
   (`hardware/README.md`). v4 makes every RO identical, including its loop routing
   (`docs/V4_BUILD.md`); it is built and checked by `vivado/ro_route_check.tcl` but
   not yet measured on boards. On an ASIC the same rule applies: the RO cell must be
   one hard macro with identical internal wiring.
8. **Vivado simulator script** (`vivado/sim_vivado.tcl`) was written for xsim but
   could not be run here (no Vivado licence in the build environment); the same
   testbenches pass in Icarus. If xsim reports an error, the log is in
   `build/vivado_sim/logs/`.

## 7. Folder layout

```
rtl/      ro_cell, ro_array, ro_meas, ro_trng, ro_sensor, bch255, ham1511, puf_sec_core,
          spi_bridge, puf_sec_axi (PYNQ top), puf_sec_spi_top (ASIC top),
          ascon_core, ascon_round;  rtl/sim/ro_env.v = RO physics model (sim only)
tb/       unit tests, system test (2 chips, AXI), SPI test, TRNG capture, 8-chip statistics
cosim/    cocotb: the PYNQ driver running against the RTL
scripts/  run_all.sh, puf_analysis.py (statistics + report), check_transcript.py,
          puf_stats.py, health_cutoffs.py, yosys_estimate.sh,
          uniq_boards.py (two boards, same bitstream: silicon or layout?)
vivado/   build_pynq_z2.tcl, sim_vivado.tcl (Vivado simulator), puf_sec_pins.xdc, puf_sec_ro.xdc,
          ro_place.tcl (matched RO placement -> ro_loc.xdc), ro_placement_report.tcl,
          ro_fixed_route.tcl (same loop routing for every RO), ro_route_check.tcl
pynq/     puf_pynq.py (driver), puf_campaign.py (measurement campaign), puf_demo.ipynb,
          ascon_ref.py, puf_stats.py, nosensor.py (campaign with the tamper sensor off)
hardware/ board measurements, Jupyter logs and screenshots (board 1 v2 and v3, board 2)
docs/     REGISTERS.md (register map, commands, error codes), STATISTICS.md (board
          campaign + analysis protocol), V4_BUILD.md (v4 Vivado build + two-board test)
report_sim/  statistical report of the 8 simulated chips (labelled SIMULATION)
kat/      official Ascon test vectors (CC0)
build/    logs of the runs reported above
```

## 8. How to use it

**Re-run every simulation** (Linux or WSL, `sudo apt install iverilog`):
```bash
bash scripts/run_all.sh          # unit + system + SPI + statistics + transcript check
pip install cocotb && python3 cosim/run_cosim.py   # driver co-simulation
```

**Simulate in Vivado** (xsim; same testbenches, RO physics model), from the project root:
```bash
vivado -mode batch -source vivado/sim_vivado.tcl -tclargs quick   # 5 testbenches
vivado -mode batch -source vivado/sim_vivado.tcl -tclargs all     # + system test + 8-chip statistics
vivado -mode gui   -source vivado/sim_vivado.tcl -tclargs gui tb_trng_cap   # waveforms
```
PASS/FAIL per testbench: `build/vivado_sim/summary.txt`.

**Build the bitstream** (Vivado 2020.2+). Step-by-step guide with the checks,
including the GUI flow for an existing project: [docs/V4_BUILD.md](docs/V4_BUILD.md).
In `vivado/`:
```bash
vivado -mode batch -source build_pynq_z2.tcl            # -> out/puf_sec.bit, out/puf_sec.hwh
vivado -mode batch -source build_pynq_z2.tcl -tclargs norloc   # if RLOC is rejected
```
Check `out/timing.txt` (WNS ≥ 0), `out/drc.txt` (the RO loops are allowed by
`puf_sec_ro.xdc`) and the last lines of the log: `ro_route_check.tcl` must report every
RO identical (`out/ro_route_check.csv`). Real LUT/FF numbers: `out/utilization_hier.txt`.

**Run on the board**: copy `puf_sec.bit`, `puf_sec.hwh` and everything in `pynq/` to
the board, open `puf_demo.ipynb`, and follow it:
1. SW0 **up**: calibrate and enroll, make the server table, measure the PUF and the TRNG.
2. SW0 **down**: reload the overlay (power cycle) and BOOT from the helper file.
3. Then AUTH, encrypt for the server, debug unlock, and the clock-tamper demo.
4. Finally, try board 1's helper file on board 2 and board 2's on board 1: both must
   fail with ID_MISMATCH.

**Statistics for the report**: follow `docs/STATISTICS.md` (enroll, 1000 PUF
re-measurements, heating/cooling, 1000 power-ups, 4 M raw TRNG samples, restart
matrix, 100 Mbit conditioned output, sensor runs, latency) with
`pynq/puf_campaign.py`, then on a PC:
```bash
python3 scripts/puf_analysis.py board1/campaign_data board2/campaign_data board3/campaign_data -o report
```

**Optional MCU over SPI**: connect a 3.3 V MCU to PMOD JA:
- JA1 = SCK, JA2 = MOSI, JA3 = MISO, JA4 = CS_N, plus GND
- SPI mode 0, SCK ≤ 6 MHz
- frame format is in `docs/REGISTERS.md`

## 9. References

- NIST SP 800-232, Ascon-Based Lightweight Cryptography Standards, Aug 2025. https://csrc.nist.gov/pubs/sp/800/232/final
- A. Maiti, J. Casarona, L. McHale, P. Schaumont, "A Large Scale Characterization of RO-PUF," IEEE HOST 2010.
- G. E. Suh, S. Devadas, "Physical Unclonable Functions for Device Authentication and Secret Key Generation," DAC 2007.
- D. Najork et al., "Single engine architecture for hardware root of trust," J. Cryptographic Engineering, 2025.
- I. Baturone, R. Román, Á. Corbacho, "A Unified Multibit PUF and TRNG based on Ring Oscillators for Secure IoT Devices," IEEE IoT Journal, 2022.
- H. Yang et al., "TRNG-PUF Integration Utilizing Programmable Delay Logics on FPGAs," JSTS, 2024.
- NIST SP 800-90B, Recommendation for the Entropy Sources Used for Random Bit Generation, 2018.

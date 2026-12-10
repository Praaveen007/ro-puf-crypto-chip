# PUF-Key chip layout (RTL to GDSII), SKY130

Open-source flow: **LibreLane** (the successor of OpenLane 2) with the SkyWater
SKY130 130 nm PDK and the `sky130_fd_sc_hd` standard cells.

| Folder | Design | Why |
|---|---|---|
| `spi_bridge/` | the SPI slave alone (~100 cells) | learn the flow in minutes |
| `ro_test/` | 66 ring oscillators + the RO measurement engine (`ro_test_top.v`) | try the RO-specific settings (loops, don't-touch, timing) on a small design first |
| `puf_key/` | the full chip, `puf_sec_spi_top` (1,024 PUF ROs + 2 sensor ROs, Ascon UNROLL 1, SPI) | the deliverable |

The ROs are real SKY130 cells (`rtl/ro_cell.v`): a NAND2 and **4 delay cells**
(`sky130_fd_sc_hd__dlygate4sd3_1`) in a loop, plus a divide-by-2 flip-flop
(`RO_SKY130` + `RO_SKY130_DLY`, `STAGES=5`). Why not the FPGA's NAND + 2 buffers:

| RO in SKY130 (66-RO block, after layout, tt corner) | NAND + 2 buf_1 | NAND + 14 buf_1 | **NAND + 4 dlygate4sd3_1** |
|---|---|---|---|
| Loop frequency | 2,142 MHz | 422 MHz | **225 MHz** |
| Counter clock (after the divider) | 1,071 MHz | 211 MHz | **112 MHz** |
| Fastest clock the 20-bit counters take (tt, unoptimised) | about 500 MHz | about 500 MHz | about 500 MHz |
| Spread between ROs caused by the layout alone (std / mean) | 4.77 % | 2.09 % | **0.52 %** |
| Largest difference within a pair caused by the layout | | 6.37 % | **1.50 %** |

With 2 buffers the counters miss counts, and with plain buffers the wire loads
make the ROs differ by a fixed amount on every chip (the v3 FPGA problem again).
A delay cell's delay hardly depends on its load, so the layout-caused spread
drops four-fold. Measure it on any run with `scripts/ro_loop_delay.py`.

## Setup (Windows: WSL2 + Nix, once)

```bash
# PowerShell (administrator)
wsl --install -d Ubuntu
# Ubuntu terminal
sudo apt-get install -y curl git
curl --proto '=https' --tlsv1.2 -fsSL https://artifacts.nixos.org/nix-installer | sh -s -- install --no-confirm --extra-conf "
    extra-substituters = https://nix-cache.fossi-foundation.org
    extra-trusted-public-keys = nix-cache.fossi-foundation.org:3+K59iFwXqKsL7BNu6Guy0v+uTlwsxYQxjspXzqLYQs=
    extra-experimental-features = nix-command flakes
"
# close and reopen the terminal
git clone https://github.com/librelane/librelane ~/librelane
git clone https://github.com/Praaveen007/ro-puf-crypto-chip ~/ro-puf-crypto-chip
cd ~/librelane && nix-shell          # first time ~10 min
librelane --smoke-test               # must end without errors
```

## Run a design (inside `nix-shell`)

```bash
librelane ~/ro-puf-crypto-chip/asic/ro_test/config.json
# view the layout
librelane --last-run --flow OpenInKLayout ~/ro-puf-crypto-chip/asic/ro_test/config.json
# summary table for the report (outside nix-shell is fine)
python3 ~/ro-puf-crypto-chip/scripts/asic_metrics.py ~/ro-puf-crypto-chip/asic/ro_test/runs/<RUN_TAG>
# RO periods from the finished layout (inside nix-shell: needs openroad and PDK_ROOT)
python3 ~/ro-puf-crypto-chip/scripts/ro_loop_delay.py ~/ro-puf-crypto-chip/asic/ro_test/runs/<RUN_TAG> ro_test_top
```

Each run writes `asic/<design>/runs/<RUN_TAG>/` (not in git). The final views are in
`final/` (`gds/`, `nl/`, `pnl/`, `def/`, `sdf/`, `spef/`, `metrics.json`).

## RO-specific settings (already in the configs)

- `VERILOG_DEFINES: ["RO_SKY130", "RO_SKY130_DLY"]` and `SYNTH_PARAMETERS: ["STAGES=5"]`
  select the SKY130 RO with 4 delay cells.
- `RSZ_DONT_TOUCH_RX: ".*g_ro.*"` stops the resizer from resizing or buffering the RO
  cells and loop nets (every RO cell and loop net has `g_ro` in its name).
- If the flow stops at `Checker.YosysSynthChecks` with combinational loops: open
  `runs/<tag>/*yosys-synthesis*/reports/chk.rpt`; if every loop listed is inside
  `g_ro[...]`, add `"ERROR_ON_SYNTH_CHECKS": false` and run again.
- Timing: the RO loops and the RO-clocked counters have no defined clock, so static
  timing reports them as unclocked; only the `clk` domain is checked.

## Gate-level check of the layout netlist (Part C)

```bash
sudo apt-get install -y iverilog python3-venv
python3 -m venv ~/venv && source ~/venv/bin/activate && pip install ciel
ciel enable --pdk-family sky130 8afc8346a57fe1ab7934ba5a6056ea8b43078e71   # same PDK as LibreLane
M=~/.ciel/sky130A/libs.ref/sky130_fd_sc_hd/verilog
python3 scripts/gl_prep.py asic/puf_key/runs/<RUN_TAG>/final/nl/puf_sec_spi_top.nl.v build/chip_gl.v
iverilog -g2012 -s tb_gl_spi -DGL -DFUNCTIONAL -DUNIT_DELAY=#1 -o build/gl.vvp \
  tb/tb_gl_spi.v tb/bfm.v tb/gl_stubs.v tb/gl_ro_delay.v $M/primitives.v $M/sky130_fd_sc_hd.v build/chip_gl.v
vvp -n build/gl.vvp | tee build/gl.log     # must end with RESULT: PASS
```

`gl_prep.py` is needed because the SKY130 Verilog models give combinational cells zero
delay: an RO loop would then switch forever in zero time and the simulator would hang.
It renames only the RO delay cells to `gl_ro_dly` (`tb/gl_ro_delay.v`, 0.5 ns).

The same testbench passes on the RTL (12 / 12, command at the top of `tb/tb_gl_spi.v`).

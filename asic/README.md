# PUF-Key chip layout (RTL to GDSII), SKY130

Open-source flow: **LibreLane** (the successor of OpenLane 2) with the SkyWater
SKY130 130 nm PDK and the `sky130_fd_sc_hd` standard cells.

| Folder | Design | Why |
|---|---|---|
| `spi_bridge/` | the SPI slave alone (~100 cells) | learn the flow in minutes |
| `ro_test/` | 66 ring oscillators + the RO measurement engine (`ro_test_top.v`) | try the RO-specific settings (loops, don't-touch, timing) on a small design first |
| `puf_key/` | the full chip, `puf_sec_spi_top` (1,024 PUF ROs + 2 sensor ROs, Ascon UNROLL 1, SPI) | the deliverable |

The ROs are real SKY130 cells (`rtl/ro_cell.v`, `RO_SKY130`): NAND2 + 2 buffers in
a loop and a divide-by-2 flip-flop, the same structure as the v4 FPGA design.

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
```

Each run writes `asic/<design>/runs/<RUN_TAG>/` (not in git). The final views are in
`final/` (`gds/`, `nl/`, `pnl/`, `def/`, `sdf/`, `spef/`, `metrics.json`).

## RO-specific settings (already in the configs)

- `VERILOG_DEFINES: ["RO_SKY130"]` selects the SKY130 RO cells.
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
NL=asic/puf_key/runs/<RUN_TAG>/final/nl/puf_sec_spi_top.nl.v
iverilog -g2012 -DGL -DFUNCTIONAL -DUNIT_DELAY=#1 -o build/gl.vvp \
  tb/tb_gl_spi.v tb/bfm.v tb/gl_stubs.v $M/primitives.v $M/sky130_fd_sc_hd.v $NL
vvp -n build/gl.vvp | tee build/gl.log     # must end with RESULT: PASS
```

The same testbench passes on the RTL (12 / 12, command at the top of `tb/tb_gl_spi.v`).

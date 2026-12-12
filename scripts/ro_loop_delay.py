#!/usr/bin/env python3
"""Post-layout ring-oscillator periods from a finished LibreLane / OpenLane run.

usage: python3 scripts/ro_loop_delay.py <run folder> <top module>
       (needs `openroad` on PATH and PDK_ROOT set, e.g. inside nix-shell)

Every RO is NAND2 (inverting) -> STAGES-1 buffers -> back to the NAND. One period is
the loop travelled twice, once with each edge, so

    T = sum over the loop cells of (rising-output delay + falling-output delay)

Each cell delay is computed by OpenSTA (report_dcalc) on the final netlist with
the extracted parasitics (SPEF), typical corner (tt, 25 C, 1.80 V). The SDF
cannot be used: static timing breaks every loop by zeroing one arc.

The differences between ROs come from the layout alone (wire loads): this is
the systematic, same-on-every-chip part of the RO spread that the v3 FPGA build
suffered from. Process variation, which makes the PUF, is not in the model.
"""
import os
import re
import statistics as st
import subprocess
import sys
import tempfile



def main(run, top):
    nl = os.path.join(run, "final", "nl", f"{top}.nl.v")
    spef = os.path.join(run, "final", "spef", "nom", f"{top}.nom.spef")
    lib = os.path.join(os.environ["PDK_ROOT"], "sky130A", "libs.ref", "sky130_fd_sc_hd", "lib",
                       "sky130_fd_sc_hd__tt_025C_1v80.lib")
    text = open(nl).read()
    ros = sorted({int(m) for m in re.findall(r"g_ro\[(\d+)\]\.u_ro\.u_nand ", text)})
    nbuf = max(int(m) for m in re.findall(r"g_ro\[\d+\]\.u_ro\.g_buf\[(\d+)\]\.u_buf ", text))
    ARCS = [("u_nand", "B", "Y")] + [(f"g_buf\\[{k}\\].u_buf", "A", "X") for k in range(1, nbuf + 1)]
    if not ros:
        print("no ROs found in", nl)
        return 1
    ref = os.path.join(os.environ["PDK_ROOT"], "sky130A", "libs.ref", "sky130_fd_sc_hd")
    tcl = [f"read_lef {ref}/techlef/sky130_fd_sc_hd__nom.tlef",
           f"read_lef {ref}/lef/sky130_fd_sc_hd.lef", f"read_lef {ref}/lef/sky130_ef_sc_hd.lef",
           f"read_liberty {lib}", f"read_verilog {nl}", f"link_design {top}", f"read_spef {spef}"]
    prefix = "u_core.u_ro" if top == "puf_sec_spi_top" else "u_ro"
    for i in ros:
        for cell, a, z in ARCS:
            inst = f"{prefix}.g_ro\\[{i}\\].u_ro.{cell}"
            tcl.append(f'puts "@@ {i} {cell}"')
            tcl.append(f"report_dcalc -digits 5 -from {{{inst}/{a}}} -to {{{inst}/{z}}}")
    with tempfile.NamedTemporaryFile("w", suffix=".tcl", delete=False) as fh:
        fh.write("\n".join(tcl) + "\nexit\n")
    res = subprocess.run(["openroad", "-no_splash", "-exit", fh.name], capture_output=True, text=True)
    out = res.stdout
    if "@@" not in out:
        print(out[-2000:], res.stderr[-2000:])
        return 1
    os.unlink(fh.name)

    period = {}
    for block in out.split("@@ ")[1:]:
        idx = int(block.split()[0])
        d = [float(x) for x in re.findall(r"^Delay = ([0-9.]+)", block, re.M)]
        period[idx] = period.get(idx, 0.0) + sum(d)  # rising + falling output delay
    v = list(period.values())
    mean, sd = st.mean(v), st.pstdev(v)
    lo, hi = min(period, key=period.get), max(period, key=period.get)
    print(f"ROs:                  {len(v)}  (NAND2 + {len(ARCS) - 1} buffers each)")
    print(f"mean period (tt):     {mean:.4f} ns  ->  {1000 / mean:.0f} MHz loop, "
          f"{500 / mean:.0f} MHz after the divider")
    print(f"spread (std / mean):  {100 * sd / mean:.3f} %")
    print(f"range:                {100 * (period[hi] - period[lo]) / mean:.3f} %  "
          f"(fastest RO {lo}: {period[lo]:.4f} ns, slowest RO {hi}: {period[hi]:.4f} ns)")
    pairs = [(period[2 * k + 1] - period[2 * k]) / mean for k in range(max(ros) // 2 + 1)
             if 2 * k in period and 2 * k + 1 in period]
    if pairs:
        print(f"pair differences:     std {100 * st.pstdev(pairs):.3f} %, "
              f"largest {100 * max(map(abs, pairs)):.3f} %  ({len(pairs)} pairs)")
    with open(os.path.join(run, "ro_periods_tt.csv"), "w") as fh:
        fh.write("ro,period_ns\n" + "".join(f"{i},{period[i]:.5f}\n" for i in sorted(period)))
    print("per-RO periods written to", os.path.join(run, "ro_periods_tt.csv"))
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(1)
    sys.exit(main(sys.argv[1], sys.argv[2]))

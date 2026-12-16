#!/usr/bin/env python3
"""Prepare a layout netlist for gate-level simulation.

usage: python3 scripts/gl_prep.py <in.nl.v> <out.v>

Renames every RO delay cell (instance name contains g_ro) to gl_ro_dly
(tb/gl_ro_delay.v, 0.5 ns) so the ring oscillators run at a finite speed in
simulation. Nothing else in the netlist changes.
"""
import re
import sys

src, dst = sys.argv[1], sys.argv[2]
pat = re.compile(r"^(\s*)sky130_fd_sc_hd__(?:dlygate4sd3_1|buf_1)(\s+\\\S*g_ro\S*\s*\()")
n = 0
with open(src) as fi, open(dst, "w") as fo:
    for line in fi:
        new, k = pat.subn(r"\1gl_ro_dly\2", line)
        n += k
        fo.write(new)
print(f"{n} RO delay cells renamed to gl_ro_dly -> {dst}")

#!/usr/bin/env python3
"""Summarise a LibreLane run for the report.

usage: python3 scripts/asic_metrics.py asic/<block>/runs/<RUN_TAG> [more run folders]

Reads <run>/final/metrics.json and prints one table (Markdown) with area,
cell count, timing, power and the sign-off checks. A check that is missing
from metrics.json is shown as "-" (the step did not run).
"""
import json
import os
import sys

ROWS = [
    ("Die area (mm^2)", "design__die__area", lambda v: f"{v / 1e6:.3f}"),
    ("Core area (mm^2)", "design__core__area", lambda v: f"{v / 1e6:.3f}"),
    ("Standard-cell area (mm^2)", "design__instance__area", lambda v: f"{v / 1e6:.3f}"),
    ("Cells (incl. fill / tap)", "design__instance__count", lambda v: f"{int(v):,}"),
    ("Utilisation (%)", "design__instance__utilization", lambda v: f"{(100 * v if v <= 1 else v):.1f}"),
    ("Setup worst slack (ns)", "timing__setup__ws", lambda v: f"{v:.3f}"),
    ("Hold worst slack (ns)", "timing__hold__ws", lambda v: f"{v:.3f}"),
    ("Setup violations", "timing__setup_vio__count", lambda v: f"{int(v)}"),
    ("Hold violations", "timing__hold_vio__count", lambda v: f"{int(v)}"),
    ("Max slew violations", "design__max_slew_violation__count", lambda v: f"{int(v)}"),
    ("Max cap violations", "design__max_cap_violation__count", lambda v: f"{int(v)}"),
    ("Total power (mW, default activity)", "power__total", lambda v: f"{1000 * v:.2f}"),
    ("Routing DRC errors", "route__drc_errors", lambda v: f"{int(v)}"),
    ("Magic DRC errors", "magic__drc_error__count", lambda v: f"{int(v)}"),
    ("KLayout DRC errors", "klayout__drc_error__count", lambda v: f"{int(v)}"),
    ("LVS errors", "design__lvs_error__count", lambda v: f"{int(v)}"),
    ("Antenna violating nets", "antenna__violating__nets", lambda v: f"{int(v)}"),
]


def load(run):
    path = os.path.join(run, "final", "metrics.json")
    with open(path) as fh:
        return json.load(fh)


def main(runs):
    if not runs:
        print(__doc__)
        return 1
    data = [load(r) for r in runs]
    names = [os.path.basename(os.path.normpath(r)) for r in runs]
    print("| Metric | " + " | ".join(names) + " |")
    print("|---|" + "---|" * len(runs))
    for label, key, fmt in ROWS:
        cells = []
        for d in data:
            v = d.get(key)
            try:
                cells.append(fmt(float(v)) if v is not None else "-")
            except (TypeError, ValueError):
                cells.append(str(v))
        print(f"| {label} | " + " | ".join(cells) + " |")
    clean = all(
        d.get(k) in (0, 0.0, None)
        for d in data
        for k in ("magic__drc_error__count", "klayout__drc_error__count", "design__lvs_error__count",
                  "timing__setup_vio__count", "timing__hold_vio__count")
    )
    print()
    print("Sign-off: " + ("CLEAN (no DRC, LVS or timing violations reported)" if clean
                          else "NOT CLEAN - see the rows above"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

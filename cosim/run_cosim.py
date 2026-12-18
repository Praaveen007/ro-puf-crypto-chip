"""Build and run the driver co-simulation with Icarus (cocotb runner)."""
import os
import sys
from cocotb_tools.runner import get_runner

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
RTL = ["ascon_round.v", "ascon_core.v", "ham1511.v", "bch255.v", "ro_cell.v", "ro_array.v", "ro_meas.v",
       "ro_trng.v", "ro_sensor.v", "puf_sec_core.v", "spi_bridge.v", "puf_sec_axi.v"]
srcs = [os.path.join(ROOT, "rtl", "sim", "ro_env.v")] + [os.path.join(ROOT, "rtl", f) for f in RTL] \
       + [os.path.join(HERE, "cosim_top.v")]
r = get_runner("icarus")
r.build(sources=srcs, hdl_toplevel="cosim_top", defines={"SIM_RO_MODEL": 1},
        build_dir=os.path.join(ROOT, "build", "cosim"), always=True, timescale=("1ns", "1ps"))
res = r.test(hdl_toplevel="cosim_top", test_module="test_driver", test_dir=HERE,
             build_dir=os.path.join(ROOT, "build", "cosim"))
print("results file:", res)

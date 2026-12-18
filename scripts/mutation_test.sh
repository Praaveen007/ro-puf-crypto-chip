#!/usr/bin/env bash
# Mutation test: inject security bugs into copies of the RTL; the system test
# must FAIL for every one of them (otherwise the tests would have a blind spot).
# usage (from the project root): bash scripts/mutation_test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
M=build/mutants; rm -rf $M; mkdir -p $M
total=0
J=${JOBS:-$(nproc 2>/dev/null || echo 1)}   # mutants simulated in parallel
mut() {   # name, file, from, to
  local name=$1 file=$2 from=$3 to=$4 d=$M/$total
  mkdir -p $d; cp rtl/*.v $d/; cp -r rtl/sim $d/
  python3 - "$d/$file" "$from" "$to" <<'PY'
import sys
p, a, b = sys.argv[1:]
s = open(p).read()
assert s.count(a) == 1, "pattern must occur once: " + a
open(p, "w").write(s.replace(a, b))
PY
  echo "$name" > $d/name
  iverilog -g2005 -DSIM_RO_MODEL -o $d/sim.vvp tb/tb_puf_system.v tb/bfm.v $d/sim/ro_env.v $(ls $d/*.v | grep -v spi_top) 2>/dev/null
  total=$((total+1))
  [ -f $d/sim.vvp ] || { echo "COMPILE ERROR" > $d/result; return; }
  while [ "$(jobs -rp | wc -l)" -ge "$J" ]; do sleep 2; done
  ( cd $d && mkdir -p sim && vvp -n sim.vvp +STOP_ON_FAIL | grep -E "  FAIL|RESULT" | head -2 | tr '\n' ' ' > result ) &
}
mut "BOOT skips the ID check"         puf_sec_core.v "if (op == OP_BOOT && c_hash[127:0] != idref) begin" "if (1'b0) begin"
mut "debug unlock keeps the keys"     puf_sec_core.v "                            wipe_keys; dbg_unlocked <= 1'b1;" "                            dbg_unlocked <= 1'b1;"
mut "ECC never corrects"              bch255.v       "rr[idx] <= ~rr[idx];" "rr[idx] <= rr[idx];"
mut "BOOT accepts a decoder failure"  puf_sec_core.v "end else if (!ecc_ok) begin" "end else if (1'b0) begin"
mut "decoder keeps a copy of s"       puf_sec_core.v "bch255_dec u_dec (.clk(clk), .rst_n(rst_n && !ecc_clr)," "bch255_dec u_dec (.clk(clk), .rst_n(rst_n),"
mut "sensor never alarms"             ro_sensor.v    "                    alarm <= 1'b1;" "                    alarm <= 1'b0;"
mut "debug key visible on the bus"    puf_sec_core.v "bus_rdata = (factory && kdbg_vis) ? kdbg_out[32*wa[1:0] +: 32] : 32'd0;" "bus_rdata = k_dbg[32*wa[1:0] +: 32];"
mut "TRNG health tests disabled"      ro_trng.v      "    assign fail = fail_r && run && !first;" "    assign fail = 1'b0;"
mut "raw PUF data without factory pin" puf_sec_core.v "else if (!factory && (op == OP_ENROLL || op == OP_CHAR ||" "else if (!factory && (op == OP_ENROLL ||"
mut "TRNG capture readable in the field" puf_sec_core.v "8'h3D: bus_rdata = factory ? cap_q : 32'd0;" "8'h3D: bus_rdata = cap_q;"
wait
caught=0
for i in $(seq 0 $((total-1))); do
  name=$(cat $M/$i/name); r=$(cat $M/$i/result 2>/dev/null)
  if echo "$r" | grep -q "RESULT: FAIL"; then caught=$((caught+1)); echo "caught : $name -> $r"; else echo "MISSED : $name -> $r"; fi
done
echo "mutants caught: $caught / $total"
[ $caught -eq $total ]

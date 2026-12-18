#!/usr/bin/env bash
# Run every simulation with Icarus Verilog and check the results.
# usage (from the project root): bash scripts/run_all.sh [quick]
#   quick = unit tests + SPI test only (a few minutes); default = everything (~30-45 min)
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p build sim
IV="iverilog -g2005 -Wall -DSIM_RO_MODEL"
ENV=rtl/sim/ro_env.v
CORE="rtl/puf_sec_core.v rtl/ro_cell.v rtl/ro_array.v rtl/ro_meas.v rtl/ro_trng.v rtl/ro_sensor.v rtl/ascon_core.v rtl/ascon_round.v rtl/ham1511.v rtl/bch255.v rtl/spi_bridge.v"
status=0

run() {   # name, vvp file, log
  echo "=== $1"
  vvp -n "$2" > "$3" 2>&1
  grep -E "CHECK|PASS|FAIL|RESULT|stable|dT =|corrected|differ|condition" "$3" | grep -v "^  PASS" | tail -40
  grep -q "RESULT: PASS" "$3" || status=1
}

$IV -o build/tb_ham1511.vvp tb/tb_ham1511.v rtl/ham1511.v 2>/dev/null
run "Hamming(15,11) exhaustive" build/tb_ham1511.vvp build/tb_ham1511.log
python3 scripts/ecc/gen_vec.py quick > /dev/null
$IV -o build/tb_bch255.vvp tb/tb_bch255.v rtl/bch255.v 2>/dev/null
run "BCH(255,131) t=18 vs Python reference" build/tb_bch255.vvp build/tb_bch255.log
$IV -o build/tb_ro_meas.vvp tb/tb_ro_meas.v $ENV rtl/ro_cell.v rtl/ro_array.v rtl/ro_meas.v 2>/dev/null
run "RO measurement engine" build/tb_ro_meas.vvp build/tb_ro_meas.log
$IV -o build/tb_trng_health.vvp tb/tb_trng_health.v rtl/ro_trng.v 2>/dev/null
run "TRNG health tests" build/tb_trng_health.vvp build/tb_trng_health.log
$IV -o build/trng_cap.vvp tb/tb_trng_cap.v $ENV $CORE 2>/dev/null
run "TRNG capture buffer (raw data for NIST SP 800-90B)" build/trng_cap.vvp build/trng_cap.log
$IV -o build/spi.vvp tb/tb_puf_spi.v tb/bfm.v $ENV $CORE rtl/puf_sec_spi_top.v 2>/dev/null
run "SPI / microcontroller path (ASIC top)" build/spi.vvp build/spi.log

if [ "${1:-}" != "quick" ]; then
  $IV -o build/sys.vvp tb/tb_puf_system.v tb/bfm.v $ENV $CORE rtl/puf_sec_axi.v 2>/dev/null
  run "full system: 2 chips, every command and attack" build/sys.vvp build/sys.log
  echo "=== transcript check against the Python Ascon reference"
  python3 scripts/check_transcript.py sim/transcript.txt | tee build/transcript_check.log | tail -3
  grep -q "RESULT: PASS" build/transcript_check.log || status=1
  $IV -o build/stats.vvp tb/tb_puf_stats.v $ENV rtl/ro_cell.v rtl/ro_array.v rtl/ro_meas.v 2>/dev/null
  echo "=== PUF statistics (8 simulated chips)"
  vvp -n build/stats.vvp > build/stats.log 2>&1
  python3 scripts/puf_stats.py sim/puf_char.csv 0.44 | tee build/stats_summary.txt
  python3 scripts/puf_analysis.py --sim-csv sim/puf_char.csv --nb 7 -o report_sim > build/report_sim.log 2>&1 \
    && echo "statistical report of the simulated chips: report_sim/report.md"
fi

echo "=== statistics estimators (SP 800-22 / 800-90B re-implementations) vs NIST examples"
python3 scripts/puf_analysis.py --selftest > build/analysis_selftest.log 2>&1 || status=1
tail -1 build/analysis_selftest.log

if [ $status -eq 0 ]; then echo "ALL SIMULATIONS PASSED"; else echo "SOME SIMULATIONS FAILED"; fi
exit $status

#!/usr/bin/env bash
# Pre-Vivado / pre-ASIC size estimates with open-source Yosys (ESTIMATES only).
#   1. Xilinx 7-series (PYNQ-Z2): LUT/FF of puf_sec_axi (N_RO = 1024)
#   2. Generic ASIC gates: puf_sec_spi_top with SKY130 RO cells (blackboxed)
# usage (from the project root): bash scripts/yosys_estimate.sh
set -euo pipefail
cd "$(dirname "$0")/.."
YOSYS="${YOSYS:-yowasp-yosys}"
mkdir -p build
RTL="rtl/ascon_round.v rtl/ascon_core.v rtl/ham1511.v rtl/bch255.v rtl/ro_cell.v rtl/ro_array.v rtl/ro_meas.v rtl/ro_trng.v rtl/ro_sensor.v rtl/puf_sec_core.v rtl/spi_bridge.v"

$YOSYS -q -l build/yosys_xilinx.log -p "
  read_verilog -DRO_NO_RLOC $RTL rtl/puf_sec_axi.v;
  synth_xilinx -family xc7 -top puf_sec_axi -flatten;
  tee -o build/yosys_xilinx.stat stat" >/dev/null
luts=$(grep -E "^\s+[0-9]+\s+LUT[1-6]" build/yosys_xilinx.stat | awk '{s+=$1} END {print s+0}')
ffs=$(grep -E "^\s+[0-9]+\s+FD(RE|SE|CE|PE|C|P)\b" build/yosys_xilinx.stat | awk '{s+=$1} END {print s+0}')
echo "PYNQ-Z2 (xc7z020) estimate: LUT ~$luts of 53200, FF ~$ffs of 106400"

cat > build/sky130_stubs.v <<'EOF'
(* blackbox *) module sky130_fd_sc_hd__nand2_1 (input A, input B, output Y); endmodule
(* blackbox *) module sky130_fd_sc_hd__buf_1   (input A, output X); endmodule
(* blackbox *) module sky130_fd_sc_hd__dfrbp_1 (input CLK, input D, input RESET_B, output Q, output Q_N); endmodule
EOF
$YOSYS -q -l build/yosys_asic.log -p "
  read_verilog build/sky130_stubs.v;
  read_verilog -DRO_SKY130 $RTL rtl/puf_sec_spi_top.v;
  synth -top puf_sec_spi_top -flatten;
  abc -g AND,NAND,OR,NOR,XOR,XNOR,MUX;
  tee -o build/yosys_asic.stat stat" >/dev/null
cells=$(awk '/ cells$/ {print $1; exit} /Number of cells/ {print $NF; exit}' build/yosys_asic.stat)
dff=$(grep -E '\$_S?DFF' build/yosys_asic.stat | awk '{s+=$1} END {print s+0}')
ro=$(grep -E "sky130_fd_sc_hd__(nand2|buf|dfrbp)_1" build/yosys_asic.stat | awk '{s+=$1} END {print s+0}')
echo "ASIC (generic gates) estimate: ~$cells cells, of which ~$dff flip-flops and $ro RO cells"

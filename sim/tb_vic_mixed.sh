#!/usr/bin/env bash
# Run from any directory. The ROMs and GHDL work library stay in a temporary directory.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
g=${GHDL:-ghdl}
opts=(--std=08 -frelaxed -fsynopsys --workdir="$work")
"$g" -a "${opts[@]}" sim/fuxxor/dprom_sim.vhd rtl/fpga64_buslogic.vhd sim/tb_vic_mixed.vhd
cd "$work"
mkdir -p rtl/roms
# The simulation ROM reads one hex byte per line. Mark offsets 0 and 0x123.
awk 'BEGIN {print "C1"; for (i=1; i<291; i++) print "00"; print "D2"}' > rtl/roms/chargen.mif
"$g" --elab-run "${opts[@]}" tb_vic_mixed --ieee-asserts=disable --stop-delta=1000 | tee result.log
# GHDL can exit successfully on a delta limit, even if the bench never finished.
grep -q 'PASS mixed fetch' result.log

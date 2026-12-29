#!/usr/bin/env bash
# Post-Route Gate-Level Simulation (GLS) + Yosys Formal Equivalence Check (LEC)
# for Lean Tiny Tapeout tt_um_nusantara_core (RV32EM + QSPI + GPIO/IRQ).
# Runs inside ghcr.io/librelane/librelane:3.0.19 with /work mounted to repo root
# and /pdk mounted to librelane_pdk_cache.
#
# Usage:
#   bash tt/test/run_tt_gls_lec.sh [path/to/final/nl/tt_um_nusantara_core.nl.v] [path/to/corner.sdf]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
cd "${REPO_ROOT}"

OUT_DIR="${REPO_ROOT}/build/tt_gls_lec"
mkdir -p "${OUT_DIR}"

# Locate post-route gate-level netlist and optional SDF file
if [[ $# -ge 1 ]]; then
    NETLIST="$1"
else
    NETLIST="$(find "${REPO_ROOT}/tt/asic/runs" -path "*/final/nl/tt_um_nusantara_core.nl.v" 2>/dev/null | sort | tail -n 1 || true)"
fi
SDF_FILE="${2:-${SDF_FILE:-}}"

if [[ -z "${NETLIST}" || ! -f "${NETLIST}" ]]; then
    echo "ERROR: Could not find post-route netlist tt_um_nusantara_core.nl.v"
    exit 1
fi

# Locate Sky130 sky130_fd_sc_hd behavioral Verilog models & Liberty file
PDK_BASE="${PDK_ROOT:-/pdk}"
PRIM_V="$(find "${PDK_BASE}" -path "*/sky130A/libs.ref/sky130_fd_sc_hd/verilog/primitives.v" 2>/dev/null | head -n 1 || true)"
STDCELL_V="$(find "${PDK_BASE}" -path "*/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v" 2>/dev/null | head -n 1 || true)"
STDCELL_LIB="$(find "${PDK_BASE}" -path "*/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib" 2>/dev/null | head -n 1 || true)"

if [[ -z "${PRIM_V}" || -z "${STDCELL_V}" || -z "${STDCELL_LIB}" ]]; then
    echo "ERROR: Could not locate sky130_fd_sc_hd Verilog/Liberty models under ${PDK_BASE}"
    exit 1
fi

echo "=== [GLS/LEC] Netlist   : ${NETLIST} ==="
echo "=== [GLS/LEC] Liberty   : ${STDCELL_LIB} ==="
echo "=== [GLS/LEC] Primitives: ${PRIM_V} ==="
echo "=== [GLS/LEC] Stdcells  : ${STDCELL_V} ==="

# -------------------------------------------------------------------------
# Step 1: Post-Route Gate-Level Simulation (iverilog + vvp)
# -------------------------------------------------------------------------
echo "=== [GLS] Compiling Post-Route Gate-Level Simulation ==="
GLS_BIN="${OUT_DIR}/tt_gls.vvp"
GLS_LOG="${OUT_DIR}/gls.log"

GLS_DEFINES=(-DFUNCTIONAL -DGLS_SIM)
if [[ -n "${SDF_FILE}" && -f "${SDF_FILE}" ]]; then
    echo "=== [GLS] SDF File  : ${SDF_FILE} ==="
    GLS_DEFINES+=("-DSDF_FILE=\"${SDF_FILE}\"")
else
    GLS_DEFINES+=(-DUNIT_DELAY="#1")
fi

iverilog -g2005 \
    "${GLS_DEFINES[@]}" \
    -o "${GLS_BIN}" \
    "${PRIM_V}" \
    "${STDCELL_V}" \
    "${NETLIST}" \
    "${REPO_ROOT}/tt/test/qspi_mem_model.v" \
    "${REPO_ROOT}/tt/test/tb_tt_um_nusantara_core.v"

echo "=== [GLS] Running Post-Route Gate-Level Simulation ==="
vvp "${GLS_BIN}" | tee "${GLS_LOG}"

if grep -q "TESTBENCH_PASS" "${GLS_LOG}" && ! grep -q "TESTBENCH_FAIL" "${GLS_LOG}"; then
    echo "=== [GLS] PASSED ==="
else
    echo "=== [GLS] FAILED (see ${GLS_LOG}) ==="
    exit 1
fi

# -------------------------------------------------------------------------
# Step 2: Yosys Formal Equivalence Check (RTL vs Post-Route Gate Netlist)
# -------------------------------------------------------------------------
echo "=== [LEC] Running Yosys Formal Equivalence Check ==="
LEC_YS="${OUT_DIR}/lec.ys"
LEC_LOG="${OUT_DIR}/lec.log"

cat > "${LEC_YS}" <<EOF
# Gold (Lean RTL: RV32EM + QSPI + GPIO/IRQ)
read_verilog -I${REPO_ROOT}/tt/src \
    ${REPO_ROOT}/tt/src/tt_regfile_e.v \
    ${REPO_ROOT}/tt/src/tt_core_rv32em.v \
    ${REPO_ROOT}/tt/src/tt_qspi_ctrl.v \
    ${REPO_ROOT}/tt/src/tt_um_nusantara_core.v
hierarchy -check -top tt_um_nusantara_core
proc
flatten
async2sync
opt -noff
dffunmap
opt_clean -purge
design -stash gold

# Gate (Post-Route Sky130 Netlist mapped via Liberty cell functions)
read_liberty -ignore_miss_func -ignore_miss_dir -ignore_miss_data_latch ${STDCELL_LIB}
read_verilog -DFUNCTIONAL ${NETLIST}
delete tt_um_nusantara_core/t:*tapvpwrvgnd* tt_um_nusantara_core/t:*decap* tt_um_nusantara_core/t:*fill* tt_um_nusantara_core/t:*diode*
hierarchy -check -top tt_um_nusantara_core
proc
flatten
async2sync
opt -noff
dffunmap
opt_clean -purge
design -stash gate

# Combinational + sequential equivalence check
design -copy-from gold -as gold tt_um_nusantara_core
design -copy-from gate -as gate tt_um_nusantara_core
equiv_make gold gate equiv
hierarchy -top equiv
opt_clean -purge
equiv_simple -undef -seq 4
equiv_induct -undef -seq 10
equiv_struct -icells
equiv_simple -undef -seq 4
equiv_induct -undef -seq 10
equiv_status -assert
EOF

yosys -l "${LEC_LOG}" "${LEC_YS}"
echo "=== [LEC] PASSED (0 unproven equivalence cells) ==="

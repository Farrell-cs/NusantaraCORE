#!/usr/bin/env bash
set -euo pipefail

WORK_FAST="/tmp/nusa_work"
rm -rf "${WORK_FAST}"
mkdir -p "${WORK_FAST}/rtl" "${WORK_FAST}/asic/librelane"
cp -a /work/rtl/. "${WORK_FAST}/rtl/"
cp -a /work/asic/librelane/config.json /work/asic/librelane/pin_order.cfg "${WORK_FAST}/asic/librelane/"

copy_back() {
    mkdir -p /work/asic/librelane/runs
    if [ -d "${WORK_FAST}/asic/librelane/runs/${RUN_TAG}" ]; then
        echo "Syncing run results back to /work/asic/librelane/runs/${RUN_TAG} ..."
        rm -rf "/work/asic/librelane/runs/${RUN_TAG}"
        cp -a "${WORK_FAST}/asic/librelane/runs/${RUN_TAG}" "/work/asic/librelane/runs/${RUN_TAG}"
    fi
}
trap copy_back EXIT

cd "${WORK_FAST}"
librelane \
    --pdk "${PDK_NAME}" \
    --pdk-root /pdk \
    --jobs "${JOBS}" \
    --run-tag "${RUN_TAG}" \
    --override-config "STA_THREADS=${JOBS}" \
    --override-config "DRT_THREADS=${JOBS}" \
    --override-config "KLAYOUT_XOR_THREADS=${JOBS}" \
    --override-config "KLAYOUT_DRC_THREADS=${JOBS}" \
    asic/librelane/config.json

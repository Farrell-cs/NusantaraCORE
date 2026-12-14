#!/usr/bin/env bash
set -euo pipefail

WORK_FAST="/tmp/tt_nusa_work"
rm -rf "${WORK_FAST}"
mkdir -p "${WORK_FAST}/tt/src" "${WORK_FAST}/tt/asic"
cp -a /work/tt/src/. "${WORK_FAST}/tt/src/"
cp -a /work/tt/asic/config.json /work/tt/asic/pin_order.cfg "${WORK_FAST}/tt/asic/"

copy_back() {
    mkdir -p /work/tt/asic/runs
    if [ -d "${WORK_FAST}/tt/asic/runs/${RUN_TAG}" ]; then
        echo "Syncing run results back to /work/tt/asic/runs/${RUN_TAG} ..."
        rm -rf "/work/tt/asic/runs/${RUN_TAG}"
        cp -a "${WORK_FAST}/tt/asic/runs/${RUN_TAG}" "/work/tt/asic/runs/${RUN_TAG}"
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
    tt/asic/config.json

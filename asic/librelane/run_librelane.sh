#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
CONFIG_REL="asic/librelane/config.json"

PDK="${PDK:-sky130A}"
LIBRELANE_IMAGE="${LIBRELANE_IMAGE:-ghcr.io/librelane/librelane:3.0.19}"
PDK_ROOT="${PDK_ROOT:-${HOME}/.ciel}"
RUN_TAG="${RUN_TAG:-}"
JOBS="${JOBS:-$(nproc)}"

if ! command -v docker >/dev/null 2>&1; then
    echo "Error: docker CLI not found. Install Docker Desktop with WSL2 integration enabled." >&2
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    echo "Error: Docker daemon is not reachable. Start Docker Desktop and enable WSL2 integration." >&2
    exit 1
fi

mkdir -p "${PDK_ROOT}"

EXTRA_ARGS=()
if [[ -n "${RUN_TAG}" ]]; then
    EXTRA_ARGS+=(--run-tag "${RUN_TAG}")
fi

LIBRELANE_BIN=""
if command -v librelane >/dev/null 2>&1; then
    LIBRELANE_BIN="$(command -v librelane)"
elif [[ -x "${REPO_ROOT}/.venv-librelane-linux/bin/librelane" ]]; then
    LIBRELANE_BIN="${REPO_ROOT}/.venv-librelane-linux/bin/librelane"
fi

if [[ -n "${LIBRELANE_BIN}" ]]; then
    echo "Running LibreLane (--dockerized, PDK=${PDK}) via ${LIBRELANE_BIN} ..."
    cd "${REPO_ROOT}"
    exec "${LIBRELANE_BIN}" \
        --dockerized \
        --pdk "${PDK}" \
        --pdk-root "${PDK_ROOT}" \
        --jobs "${JOBS}" \
        --override-config "STA_THREADS=${JOBS}" \
        --override-config "DRT_THREADS=${JOBS}" \
        --override-config "KLAYOUT_XOR_THREADS=${JOBS}" \
        --override-config "KLAYOUT_DRC_THREADS=${JOBS}" \
        "${EXTRA_ARGS[@]}" \
        "${CONFIG_REL}"
fi

if ! docker image inspect "${LIBRELANE_IMAGE}" >/dev/null 2>&1; then
    echo "Pulling LibreLane image: ${LIBRELANE_IMAGE}"
    docker pull "${LIBRELANE_IMAGE}"
fi

echo "Running LibreLane (PDK=${PDK}, ${JOBS} threads) inside container ${LIBRELANE_IMAGE} ..."
echo "  Repo mount : ${REPO_ROOT} -> /work"
echo "  PDK cache  : ${PDK_ROOT} -> /pdk"

exec docker run --rm \
    --cpus="${JOBS}" \
    -u "$(id -u):$(id -g)" \
    -v "${REPO_ROOT}:/work" \
    -v "${PDK_ROOT}:/pdk" \
    -e "PDK_ROOT=/pdk" \
    -e "OMP_NUM_THREADS=${JOBS}" \
    -e "HOME=/tmp" \
    -w /work \
    "${LIBRELANE_IMAGE}" \
    librelane \
        --pdk "${PDK}" \
        --pdk-root /pdk \
        --jobs "${JOBS}" \
        --override-config "STA_THREADS=${JOBS}" \
        --override-config "DRT_THREADS=${JOBS}" \
        --override-config "KLAYOUT_XOR_THREADS=${JOBS}" \
        --override-config "KLAYOUT_DRC_THREADS=${JOBS}" \
        "${EXTRA_ARGS[@]}" \
        "${CONFIG_REL}"

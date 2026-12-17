#!/usr/bin/env bash
# Rebuilds BroBuddyApp/Resources/Companion3D (offline three.js page for the desktop companion).
# Inputs: website/node_modules (three + vite, `npm ci` in website/) and the owner's BroBuddy.glb.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${HERE}/../../.." && pwd)"
OUT="${HERE}/../../BroBuddyApp/Resources/Companion3D"
GLB="${1:-${ROOT}/../BroBuddy-Kit/BroBuddy.glb}"
DRACO="${ROOT}/website/node_modules/three/examples/jsm/libs/draco/gltf"

mkdir -p "${OUT}"
(cd "${HERE}" && "${ROOT}/website/node_modules/.bin/vite" build --config vite.config.mjs)
cp "${HERE}/index.html" "${OUT}/index.html"
# wasm decoder only; the asm.js fallback (draco_decoder.js, 500 KB) is never needed in WebKit.
cp "${DRACO}/draco_decoder.wasm" "${DRACO}/draco_wasm_wrapper.js" "${OUT}/"
[[ -f "${GLB}" ]] && cp "${GLB}" "${OUT}/BroBuddy.glb"
ls -l "${OUT}"

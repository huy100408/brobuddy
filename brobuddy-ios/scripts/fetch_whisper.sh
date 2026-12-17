#!/usr/bin/env bash
# Fetches the official whisper.cpp XCFramework (the engine behind Handy) into Vendor/,
# verifying its SHA-256. Package.swift and project.yml both link Vendor/whisper.xcframework.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/Vendor"
URL="https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip"
SHA="2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"
STAMP="${DIR}/whisper.xcframework/.sha256"
[[ -f "${STAMP}" && "$(cat "${STAMP}")" == "${SHA}" ]] && exit 0
mkdir -p "${DIR}"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
echo "Downloading whisper.cpp XCFramework..."
curl -fsSL -o "${TMP}/w.zip" "${URL}"
echo "${SHA}  ${TMP}/w.zip" | shasum -a 256 -c - >/dev/null
unzip -q "${TMP}/w.zip" -d "${TMP}/x"
rm -rf "${DIR}/whisper.xcframework"
mv "${TMP}/x/build-apple/whisper.xcframework" "${DIR}/"
echo "${SHA}" > "${STAMP}"

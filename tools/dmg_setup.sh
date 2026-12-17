#!/bin/bash
# Run by the BroBuddy.dmg starter app (tools/dmg_starter.swift) from /Applications/BroBuddy.app.
# Installs the BroBuddy package carried in the app (payload.tar.gz: BroBuddy/ and its
# Python wheels), the same way install.sh does online.
# Lines starting with "STEP " are shown in the setup window; exit 3 = Homebrew needed.
set -euo pipefail

RES="$(cd "$(dirname "$0")" && pwd)"
for dir in /opt/homebrew/bin /usr/local/bin; do
  if [ -d "$dir" ] && [[ ":$PATH:" != *":$dir:"* ]]; then export PATH="$dir:${PATH}"; fi
done
export HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1

if [ "$(uname -m)" != "arm64" ]; then
  echo "ERROR BroBuddy needs a Mac with Apple Silicon."
  exit 1
fi

missing=()
if ! command -v python3.12 >/dev/null 2>&1 && [ ! -x /opt/homebrew/opt/python@3.12/bin/python3.12 ]; then
  missing+=(python@3.12)
fi
if [ ${#missing[@]} -gt 0 ]; then
  if ! command -v brew >/dev/null 2>&1; then
    echo "NEEDS_HOMEBREW ${missing[*]}"
    exit 3
  fi
  for formula in "${missing[@]}"; do
    echo "STEP Installing Python 3.12 (Homebrew)..."
    brew install "$formula"
  done
fi

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
echo "STEP Unpacking BroBuddy..."
tar -xzf "${RES}/payload.tar.gz" -C "${TMP}"
# install-package prints its own STEP-worthy lines ("Installing Python packages..." etc.).
BROBUDDY_SKIP_LAUNCH=1 bash "${TMP}/BroBuddy/scripts/brobuddy" install-package "${TMP}/BroBuddy"
echo "STEP Done"

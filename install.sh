#!/bin/bash
# BroBuddy one-command installer for macOS (installs the built release, not source).
# Usage: curl -fsSL https://huy100408.github.io/jarvis-install/install.sh | bash
set -euo pipefail

SITE="https://huy100408.github.io/jarvis-install"

for dir in /opt/homebrew/bin /usr/local/bin; do
  if [ -d "$dir" ] && [[ ":$PATH:" != *":$dir:"* ]]; then export PATH="$dir:${PATH}"; fi
done

if [ "$(uname -s)" != "Darwin" ] || [ "$(uname -m)" != "arm64" ]; then
  echo "BroBuddy needs a Mac with Apple Silicon."
  exit 1
fi

need_brew() {
  if ! command -v brew >/dev/null 2>&1; then
    echo "$1 is required. Install Homebrew from https://brew.sh, then rerun this installer."
    exit 1
  fi
}

if ! command -v python3.12 >/dev/null 2>&1 && [ ! -x /opt/homebrew/opt/python@3.12/bin/python3.12 ]; then
  need_brew "Python 3.12"
  echo "Installing Python 3.12 via Homebrew..."
  brew install python@3.12
fi

# BEGIN update-verify (identical in install.sh and scripts/brobuddy; scripts/tests checks it)
# Release manifests are signed (RSA-3072, SHA-256) by scripts/build_release.py. Nothing
# inside a manifest (hash, file name) is trusted before verify_manifest passes.
UPDATE_PUBKEY='-----BEGIN PUBLIC KEY-----
MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAvgIvLaWJXZ9Mz8HhRE9j
lZRbNWOP48MCgjdD7LwlSgAO4kT9K5fGwML1LYcPnC+TPXtzEygcHeDuqDnD3MT2
sZtgMS+5m7KlZV2b2kJw84xJylSnzsFqaXmzbvXgRo4+xSwd+9QFw+srgfh9qDj1
NYNj4i6Mu/l+2jjgEjq3pjD5b7dsiH7ERuYXuIjzwaopBS8x/U17BeDvaj5VeIVI
NQ9unCaC26upDllCzzQET91T22g799QcQ88kSO4beDNMAF74Jt/b1WqhHjyROYc9
n1HO95xBPr8FyZ8o+evETp5A+yDNXjstsOstHzTgvR46QRl8wEMlE+Xs1f3K+NiZ
yogcL5W0kIArkgcUIg37K9J9q3X8YJeGX2oWWM/JQeUYF6FlVUfutjDftpqBZ3oa
FCuajkVKGIbj4d8/IVMY8wNNdiopef0MiJJNbN36Bp9OsCoiqE6Cl6lA3Yw4jKjF
8nQzyG05e9uCL6ITpqsrwEGQAmaLAEHQugqesulBJ8ZlAgMBAAE=
-----END PUBLIC KEY-----'
# verify_manifest <file> <detached .sig>: 0 only when the signature is valid.
verify_manifest() {
  local pub rc ossl=/usr/bin/openssl
  [ -x "${ossl}" ] || ossl=openssl
  pub="$(mktemp)"
  printf '%s\n' "${UPDATE_PUBKEY}" > "${pub}"
  "${ossl}" dgst -sha256 -verify "${pub}" -signature "$2" "$1" >/dev/null 2>&1 && rc=0 || rc=$?
  rm -f "${pub}"
  return "${rc}"
}
# version_stamp 2026.12.12.1030-abcd1234 -> 202612121030 (empty when not a release version)
version_stamp() {
  local v
  case "$1" in
    [0-9][0-9][0-9][0-9].[0-9][0-9].[0-9][0-9].[0-9][0-9][0-9][0-9]*)
      v="${1%%-*}"
      echo "${v//./}"
      ;;
  esac
}
# is_downgrade <installed> <offered>: 0 when the offered build is older than the installed one.
is_downgrade() {
  local have want
  have="$(version_stamp "$1")"
  want="$(version_stamp "$2")"
  [ -n "${have}" ] && [ -n "${want}" ] && [ "${want}" -lt "${have}" ]
}
# END update-verify

ALLOW_DOWNGRADE=""
for arg in "$@"; do
  case "${arg}" in
    --allow-downgrade) ALLOW_DOWNGRADE=1 ;;
    *) echo "Unknown option: ${arg}"; exit 1 ;;
  esac
done

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
echo "Downloading BroBuddy..."
# The manifest is signed; verify it before trusting any hash or file name in it.
curl -fsSL --proto '=https' -H "Cache-Control: no-cache" "${SITE}/latest.json" -o "${TMP}/latest.json"
curl -fsSL --proto '=https' -H "Cache-Control: no-cache" "${SITE}/latest.json.sig" -o "${TMP}/latest.json.sig" \
  || { echo "The release has no signature. Nothing was installed."; exit 1; }
verify_manifest "${TMP}/latest.json" "${TMP}/latest.json.sig" \
  || { echo "The release signature is invalid. Nothing was installed."; exit 1; }
VERSION="$(plutil -extract version raw -o - "${TMP}/latest.json")"
[ -n "$(version_stamp "${VERSION}")" ] || { echo "The release has an unreadable version. Nothing was installed."; exit 1; }
for dir in "${HOME}/Documents/BroBuddy" "${HOME}/Documents/Jarvis"; do
  if [ -f "${dir}/VERSION" ] && is_downgrade "$(cat "${dir}/VERSION")" "${VERSION}" && [ -z "${ALLOW_DOWNGRADE}" ]; then
    echo "Refusing to install an older release over $(cat "${dir}/VERSION"). Use --allow-downgrade to force it."
    exit 1
  fi
done
FILE="$(plutil -extract file raw -o - "${TMP}/latest.json")"
WANT="$(plutil -extract sha256 raw -o - "${TMP}/latest.json")"
curl -fL --proto '=https' --progress-bar "${SITE}/${FILE}" -o "${TMP}/brobuddy.tar.gz"
GOT="$(shasum -a 256 "${TMP}/brobuddy.tar.gz" | cut -d' ' -f1)"
if [ "${GOT}" != "${WANT}" ]; then
  echo "Download check failed (hash mismatch). Nothing was installed."
  exit 1
fi
mkdir "${TMP}/pkg"
tar -xzf "${TMP}/brobuddy.tar.gz" -C "${TMP}/pkg"
# The release unpacks to Jarvis/ so pre-rename launchers can still update (see build_release.py).
bash "${TMP}/pkg/Jarvis/scripts/brobuddy" install-package "${TMP}/pkg/Jarvis"

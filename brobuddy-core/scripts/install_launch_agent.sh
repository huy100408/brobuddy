#!/bin/bash
set -euo pipefail

# Install BroBuddy Core as a user LaunchAgent on macOS

PLIST_NAME="com.brobuddy.core.plist"
# Agent label used before the rename; unloaded and removed so two daemons never race.
LEGACY_PLIST_NAME="com.jarvis.core.plist"
TARGET_DIR="${HOME}/Library/LaunchAgents"
TARGET_PATH="${TARGET_DIR}/${PLIST_NAME}"
PYTHON_BIN="$(which python3)"
CORE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

mkdir -p "${TARGET_DIR}"

if [ -f "${TARGET_DIR}/${LEGACY_PLIST_NAME}" ]; then
  launchctl unload "${TARGET_DIR}/${LEGACY_PLIST_NAME}" 2>/dev/null || true
  rm -f "${TARGET_DIR}/${LEGACY_PLIST_NAME}"
fi

echo "Creating LaunchAgent plist at ${TARGET_PATH}..."

cat <<EOF > "${TARGET_PATH}"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.brobuddy.core</string>
    <key>ProgramArguments</key>
    <array>
        <string>${PYTHON_BIN}</string>
        <string>-m</string>
        <string>brobuddy_core</string>
        <string>run</string>
    </array>
    <key>WorkingDirectory</key>
    <string>${CORE_DIR}</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${HOME}/Library/Application Support/BroBuddy/core/daemon.stdout.log</string>
    <key>StandardErrorPath</key>
    <string>${HOME}/Library/Application Support/BroBuddy/core/daemon.stderr.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${HOME}/.local/bin</string>
        <key>PYTHONPATH</key>
        <string>${CORE_DIR}/src</string>
    </dict>
</dict>
</plist>
EOF

mkdir -p "${HOME}/Library/Application Support/BroBuddy/core"
chmod 644 "${TARGET_PATH}"

echo "LaunchAgent installed."
echo "To start now: launchctl load ${TARGET_PATH}"
echo "To stop:      launchctl unload ${TARGET_PATH}"

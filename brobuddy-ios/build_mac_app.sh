#!/usr/bin/env bash
# ==============================================================================
# BroBuddy Native macOS Desktop Application Builder
# Packages the compiled BroBuddyApp binary directly into:
#   /Applications/BroBuddy.app
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RELEASE_BINARY="${SCRIPT_DIR}/.build/release/BroBuddyApp"

APP_NAME="BroBuddy"
EXEC_NAME="BroBuddyApp"
APPLICATIONS_APP="/Applications/${APP_NAME}.app"

echo "=================================================================="
echo "  BroBuddy Native macOS App Builder (${APPLICATIONS_APP})"
echo "=================================================================="

# 1. Always recompile: a cached binary would ship source edits that never got built
echo "[1/3] Compiling Swift sources in release mode..."
bash "${SCRIPT_DIR}/scripts/fetch_whisper.sh"
(cd "${SCRIPT_DIR}" && swift build -c release --product BroBuddyApp)

# Release builds record object-file paths (with the developer's home dir) in
# __LINKEDIT, where `strings` cannot see them. Strip so published downloads
# never carry /Users/<name>/... .
strip -x "${RELEASE_BINARY}"

# 2. Construct BroBuddy.app bundle structure strictly at /Applications/BroBuddy.app
echo "[2/3] Assembling macOS bundle structure at ${APPLICATIONS_APP}..."
rm -rf "${APPLICATIONS_APP}" 2>/dev/null || true
mkdir -p "${APPLICATIONS_APP}/Contents/MacOS"
mkdir -p "${APPLICATIONS_APP}/Contents/Resources"
mkdir -p "${APPLICATIONS_APP}/Contents/Frameworks"

cp "${RELEASE_BINARY}" "${APPLICATIONS_APP}/Contents/MacOS/${EXEC_NAME}"
chmod +x "${APPLICATIONS_APP}/Contents/MacOS/${EXEC_NAME}"
# whisper.cpp (offline push-to-talk STT) ships as a dynamic framework.
cp -R "${SCRIPT_DIR}/.build/release/whisper.framework" "${APPLICATIONS_APP}/Contents/Frameworks/"
install_name_tool -add_rpath "@executable_path/../Frameworks" "${APPLICATIONS_APP}/Contents/MacOS/${EXEC_NAME}"

# Bundle the generated icon (regenerate if missing)
if [[ ! -f "${SCRIPT_DIR}/Assets/Icons/BroBuddy.icns" ]]; then
    python3 -I "${SCRIPT_DIR}/scripts/generate_brobuddy_icons.py" 2>/dev/null || true
fi
if [[ -f "${SCRIPT_DIR}/Assets/Icons/BroBuddy.icns" ]]; then
    cp "${SCRIPT_DIR}/Assets/Icons/BroBuddy.icns" "${APPLICATIONS_APP}/Contents/Resources/BroBuddy.icns"
fi

# Bundle application resources (Audio, etc.)
if [[ -d "${SCRIPT_DIR}/BroBuddyApp/Resources" ]]; then
    cp -R "${SCRIPT_DIR}/BroBuddyApp/Resources/"* "${APPLICATIONS_APP}/Contents/Resources/" 2>/dev/null || true
fi

cat > "${APPLICATIONS_APP}/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>BroBuddy</string>
    <key>CFBundleExecutable</key>
    <string>BroBuddyApp</string>
    <key>CFBundleIdentifier</key>
    <string>com.jarvis.autonomous.mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>BroBuddy</string>
    <key>CFBundleIconFile</key>
    <string>BroBuddy</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.3</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>BroBuddy uses your microphone for real-time Push-to-Talk and Hands-Free ("Hey BroBuddy") voice commands.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>BroBuddy uses speech recognition to transcribe your voice commands into autonomous Mac actions.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>BroBuddy reads your calendar when you enable calendar briefings.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>BroBuddy reads upcoming events for your calendar briefings.</string>
    <key>NSRemindersUsageDescription</key>
    <string>BroBuddy accesses reminders when you enable reminder assistance.</string>
    <key>NSRemindersFullAccessUsageDescription</key>
    <string>BroBuddy reads and manages reminders at your request.</string>
    <!--
      ATS: arbitrary loads are NOT enabled. The Mac server speaks plain http/ws on the user's own network.
      - NSAllowsLocalNetworking covers .local names, unqualified hostnames and local addresses.
      - Raw IP literals (192.168.x.x, Tailscale 100.x.y.z, 127.0.0.1) are not subject to ATS at all.
      - Fully qualified Tailscale MagicDNS names (macbook.tailnet.ts.net) ARE subject to ATS, and the
        pairing UI accepts them, so ts.net gets a scoped plain-HTTP exception. That traffic is already
        WireGuard-encrypted by Tailscale. Nothing else needs plain HTTP off the LAN; every cloud call is https.
    -->
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
        <key>NSExceptionDomains</key>
        <dict>
            <key>ts.net</key>
            <dict>
                <key>NSIncludesSubdomains</key>
                <true/>
                <key>NSExceptionAllowsInsecureHTTPLoads</key>
                <true/>
            </dict>
        </dict>
    </dict>
</dict>
</plist>
EOF

printf "APPL????" > "${APPLICATIONS_APP}/Contents/PkgInfo"

# 3. Ad-hoc sign the macOS .app bundle
echo "[3/3] Ad-hoc signing ${APPLICATIONS_APP}..."
codesign --force --deep --sign - "${APPLICATIONS_APP}"

echo "=================================================================="
echo "  SUCCESS: Native macOS App Installed at ${APPLICATIONS_APP}"
echo "=================================================================="

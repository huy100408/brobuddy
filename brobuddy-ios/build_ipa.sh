#!/usr/bin/env bash
# ==============================================================================
# BroBuddy iOS Unsigned IPA Builder (AltStore / SideStore / Sideloadly Compatible)
# ==============================================================================
# Compiles BroBuddyApp and packages it into a standard unsigned iOS .ipa archive:
#   build/BroBuddy.ipa -> Payload/BroBuddyApp.app/*
#
# Supports two automatic build modes:
#   Mode A (Full Xcode + iOS SDK installed):
#     Runs `xcodebuild -project BroBuddyApp.xcodeproj -scheme BroBuddyApp -sdk iphoneos`
#     with `CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO`.
#   Mode B (CommandLineTools / SwiftPM host fallback when iOS SDK is not installed):
#     Compiles the SwiftUI executable via `swift build -c release`, constructs the
#     canonical `Payload/BroBuddyApp.app` bundle structure (`Info.plist`, `PkgInfo`,
#     entitlements, ad-hoc signature), and packages `build/BroBuddy.ipa`.
# ==============================================================================

set -euo pipefail

export USER="${USER:-$(whoami)}"
export LOGNAME="${LOGNAME:-$(whoami)}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bash "${SCRIPT_DIR}/scripts/fetch_whisper.sh"
cd "${SCRIPT_DIR}"

APP_NAME="BroBuddyApp"
IPA_NAME="BroBuddy.ipa"
BUILD_DIR="${SCRIPT_DIR}/build"
STAGE_DIR="${BUILD_DIR}/stage"
PAYLOAD_DIR="${STAGE_DIR}/Payload"
APP_BUNDLE="${PAYLOAD_DIR}/${APP_NAME}.app"
IPA_OUTPUT="${BUILD_DIR}/${IPA_NAME}"

echo "=================================================================="
echo "  BroBuddy iOS Unsigned .ipa Builder"
echo "=================================================================="

rm -rf "${STAGE_DIR}" "${IPA_OUTPUT}" "${BUILD_DIR}/DerivedData"
mkdir -p "${PAYLOAD_DIR}"

# Optionally regenerate Xcode project if xcodegen is installed
if command -v xcodegen >/dev/null 2>&1; then
    echo "[1/4] Regenerating BroBuddyApp.xcodeproj via xcodegen..."
    xcodegen generate --spec "${SCRIPT_DIR}/project.yml"
else
    echo "[1/4] Using existing BroBuddyApp.xcodeproj (xcodegen not required)..."
fi

# Detect whether full Xcode with the iphoneos SDK is available
HAS_IPHONEOS_SDK=0
if xcodebuild -version >/dev/null 2>&1 && xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    HAS_IPHONEOS_SDK=1
fi

if [[ "${HAS_IPHONEOS_SDK}" -eq 1 ]]; then
    echo "[2/4] Full Xcode iOS SDK detected. Building unsigned arm64 iOS app via xcodebuild..."
    DERIVED_DATA="${BUILD_DIR}/DerivedData"
    xcodebuild \
        -project "${SCRIPT_DIR}/BroBuddyApp.xcodeproj" \
        -scheme "${APP_NAME}" \
        -configuration Release \
        -sdk iphoneos \
        -derivedDataPath "${DERIVED_DATA}" \
        ARCHS="arm64" \
        ONLY_ACTIVE_ARCH=NO \
        CODE_SIGN_IDENTITY="" \
        CODE_SIGNING_REQUIRED=NO \
        CODE_SIGNING_ALLOWED=NO \
        AD_HOC_CODE_SIGNING_ALLOWED=YES \
        clean build

    BUILT_APP=$(find "${DERIVED_DATA}" -name "${APP_NAME}.app" -type d | head -n 1)
    if [[ -z "${BUILT_APP}" || ! -d "${BUILT_APP}" ]]; then
        echo "ERROR: Could not locate compiled ${APP_NAME}.app in DerivedData."
        exit 1
    fi
    cp -R "${BUILT_APP}" "${PAYLOAD_DIR}/"
else
    echo "[2/4] Full Xcode.app iOS SDK not active (CommandLineTools detected)."
    mkdir -p "${APP_BUNDLE}"
    SDK_FLAGS=()
    if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
        SDK_FLAGS=(-sdk "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" -target "arm64-apple-macosx14.0")
    elif [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk" ]]; then
        SDK_FLAGS=(-sdk "/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk" -target "arm64-apple-macosx15.0")
    fi

    echo "      Compiling release Mach-O binary with xcrun swiftc..."
    SWIFT_SOURCES=()
    while IFS= read -r -d '' file; do
        SWIFT_SOURCES+=("$file")
    done < <(find "${SCRIPT_DIR}/BroBuddyApp" -name "*.swift" -type f -print0 | sort -z)

    xcrun swiftc -O -parse-as-library \
        "${SDK_FLAGS[@]}" \
        -module-name "${APP_NAME}" \
        "${SWIFT_SOURCES[@]}" \
        -o "${APP_BUNDLE}/${APP_NAME}"

    chmod +x "${APP_BUNDLE}/${APP_NAME}"
    cp "${SCRIPT_DIR}/BroBuddyApp/Info.plist" "${APP_BUNDLE}/Info.plist"
    cp "${SCRIPT_DIR}/BroBuddyApp/BroBuddyApp.entitlements" "${APP_BUNDLE}/BroBuddyApp.entitlements"
    printf "APPL????" > "${APP_BUNDLE}/PkgInfo"
fi

# Bundle App Resources only for the fallback (no Xcode) build: xcodebuild already copies the
# resources project.yml selects for iOS, including iOSOnly/terms.md instead of the desktop terms.
if [[ "${HAS_IPHONEOS_SDK}" -ne 1 && -d "${SCRIPT_DIR}/BroBuddyApp/Resources" ]]; then
    echo "      Copying bundled app resources..."
    cp -R "${SCRIPT_DIR}/BroBuddyApp/Resources/"* "${APP_BUNDLE}/" 2>/dev/null || true
    cp "${SCRIPT_DIR}/iOSOnly/terms.md" "${APP_BUNDLE}/terms.md"
    rm -f "${APP_BUNDLE}/momo_vietqr.jpg"
fi

# Bundle AppIcon set (regenerate if missing) so the IPA shows the BroBuddy icon
if [[ ! -d "${SCRIPT_DIR}/Assets/Icons/AppIcon.appiconset" ]]; then
    python3 -I "${SCRIPT_DIR}/scripts/generate_brobuddy_icons.py"
fi
if [[ -d "${SCRIPT_DIR}/Assets/Icons/AppIcon.appiconset" ]]; then
    ICONSET="${SCRIPT_DIR}/Assets/Icons/AppIcon.appiconset"
    cp "${ICONSET}/Icon-20-2x.png" "${APP_BUNDLE}/AppIcon20x20@2x.png" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
    cp "${ICONSET}/Icon-20-3x.png" "${APP_BUNDLE}/AppIcon20x20@3x.png" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
    cp "${ICONSET}/Icon-29-2x.png" "${APP_BUNDLE}/AppIcon29x29@2x.png" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
    cp "${ICONSET}/Icon-29-3x.png" "${APP_BUNDLE}/AppIcon29x29@3x.png" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
    cp "${ICONSET}/Icon-40-2x.png" "${APP_BUNDLE}/AppIcon40x40@2x.png" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
    cp "${ICONSET}/Icon-40-3x.png" "${APP_BUNDLE}/AppIcon40x40@3x.png" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
    cp "${ICONSET}/Icon-60-2x.png" "${APP_BUNDLE}/AppIcon60x60@2x.png" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
    cp "${ICONSET}/Icon-60-3x.png" "${APP_BUNDLE}/AppIcon60x60@3x.png" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
    cp "${ICONSET}/Icon-1024-1x.png" "${APP_BUNDLE}/AppIcon.png" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
    cp "${ICONSET}/Icon-1024-1x.png" "${APP_BUNDLE}/iTunesArtwork@2x" 2>/dev/null || { echo "Missing app icon in ${ICONSET}" >&2; exit 1; }
fi
if [[ -f "${SCRIPT_DIR}/BroBuddyApp/LaunchScreen.storyboard" ]]; then
    xcrun ibtool --errors --warnings \
        --module BroBuddyApp \
        --target-device iphone \
        --minimum-deployment-target 16.0 \
        --output-format human-readable-text \
        --compile "${APP_BUNDLE}/LaunchScreen.storyboardc" \
        "${SCRIPT_DIR}/BroBuddyApp/LaunchScreen.storyboard" 2>/dev/null \
        || cp "${SCRIPT_DIR}/BroBuddyApp/LaunchScreen.storyboard" "${APP_BUNDLE}/LaunchScreen.storyboard"
fi

# Sideloadly/SpringBoard look for Payload/BroBuddy.app, not BroBuddyApp.app
if [[ -d "${PAYLOAD_DIR}/${APP_NAME}.app" && ! -d "${PAYLOAD_DIR}/BroBuddy.app" ]]; then
    mv "${PAYLOAD_DIR}/${APP_NAME}.app" "${PAYLOAD_DIR}/BroBuddy.app"
    APP_BUNDLE="${PAYLOAD_DIR}/BroBuddy.app"
fi
/usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName BroBuddy' "${APP_BUNDLE}/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Set :CFBundleName BroBuddy' "${APP_BUNDLE}/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Add :ITSAppUsesNonExemptEncryption bool false' "${APP_BUNDLE}/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Add :UILaunchStoryboardName string LaunchScreen' "${APP_BUNDLE}/Info.plist" 2>/dev/null || true

echo "[3/4] Stripping debug paths and applying ad-hoc unsigned code signature for sideloaders (AltStore / SideStore / Sideloadly)..."
# Release builds record object-file paths (with the developer's home dir) in
# __LINKEDIT, where `strings` cannot see them. Strip them out of the download.
BINARY="${APP_BUNDLE}/${APP_NAME}"
if [[ -f "${BINARY}" ]]; then
    xcrun strip -x "${BINARY}"
    if LC_ALL=C grep -aq '/Users/' "${BINARY}"; then
        echo "ERROR: ${BINARY} still embeds developer paths after strip; refusing to package." >&2
        exit 1
    fi
fi
if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - --entitlements "${SCRIPT_DIR}/BroBuddyApp/BroBuddyApp.entitlements" --timestamp=none "${APP_BUNDLE}" || true
fi

echo "[4/4] Packaging Payload/BroBuddy.app into ${IPA_OUTPUT}..."
(
    cd "${STAGE_DIR}"
    zip -qry "${IPA_OUTPUT}" Payload
)

if [[ ! -f "${IPA_OUTPUT}" ]]; then
    echo "ERROR: Failed to create ${IPA_OUTPUT}"
    exit 1
fi

# Check the shipped plist, not just the source: finer ATS keys override the HTTP opt-in.
python3 -I "${SCRIPT_DIR}/scripts/check_ipa_transport.py" "${IPA_OUTPUT}"

IPA_SIZE=$(du -h "${IPA_OUTPUT}" | awk '{print $1}')
echo "=================================================================="
echo "  SUCCESS: Unsigned Sideloadable IPA Built!"
echo "  Path:    ${IPA_OUTPUT}"
echo "  Size:    ${IPA_SIZE}"
echo "=================================================================="
echo "To install on your iPhone or iPad:"
echo "  • AltStore / SideStore: Transfer build/BroBuddy.ipa to your device and open in AltStore/SideStore."
echo "  • Sideloadly: Drag build/BroBuddy.ipa into Sideloadly on macOS, enter your free Apple ID, and click Start."

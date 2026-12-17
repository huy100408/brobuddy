#!/usr/bin/env bash
# Signed App Store / TestFlight build of the BroBuddy iPhone app.
#
#   BUILD_NUMBER=11 bash brobuddy-ios/build_appstore.sh [--upload]
#
# Required environment (your own Apple Developer account; nothing here names one):
#   BROBUDDY_TEAM_ID                 Apple Developer Team ID
#   BROBUDDY_SIGNING_KEYCHAIN        keychain file holding the Apple Distribution identity
#   BROBUDDY_KEYCHAIN_PASSWORD_FILE  file containing that keychain's password (read, never printed)
#   BROBUDDY_PROFILE_UUID_FILE       file containing the IOS_APP_STORE provisioning profile UUID
# Optional: BROBUDDY_BUNDLE_ID (default com.jarvis.companion.ios, the published app id).
# For --upload also: ASC_KEY_ID, ASC_ISSUER_ID (and the AuthKey_<id>.p8 in ~/.appstoreconnect/private_keys).
# The sideload build (build_ipa.sh, unsigned) is unchanged.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${BUILD_NUMBER:?set BUILD_NUMBER (must be higher than every build already uploaded)}"
for v in BROBUDDY_TEAM_ID BROBUDDY_SIGNING_KEYCHAIN BROBUDDY_KEYCHAIN_PASSWORD_FILE BROBUDDY_PROFILE_UUID_FILE; do
  [[ -n "${!v:-}" ]] || { echo "error: $v is not set. See the header of this script." >&2; exit 1; }
done
TEAM_ID="$BROBUDDY_TEAM_ID"
BUNDLE_ID="${BROBUDDY_BUNDLE_ID:-com.jarvis.companion.ios}"
PROFILE_UUID="$(cat "$BROBUDDY_PROFILE_UUID_FILE")"
KEYCHAIN="$BROBUDDY_SIGNING_KEYCHAIN"
OUT="$HERE/build/appstore"
ARCHIVE="$OUT/BroBuddy.xcarchive"

bash "$HERE/scripts/fetch_whisper.sh"
cd "$HERE"
command -v xcodegen >/dev/null && xcodegen generate --spec project.yml >/dev/null

security unlock-keychain -p "$(cat "$BROBUDDY_KEYCHAIN_PASSWORD_FILE")" "$KEYCHAIN"
security set-keychain-settings -lut 7200 "$KEYCHAIN"

rm -rf "$OUT"; mkdir -p "$OUT"
xcodebuild -project BroBuddyApp.xcodeproj -scheme BroBuddyApp -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
  -derivedDataPath "$OUT/DerivedData" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" DEVELOPMENT_TEAM="$TEAM_ID" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Apple Distribution" PROVISIONING_PROFILE_SPECIFIER="$PROFILE_UUID" \
  OTHER_CODE_SIGN_FLAGS="--keychain $KEYCHAIN" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  archive

cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>signingStyle</key><string>manual</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>provisioningProfiles</key><dict><key>$BUNDLE_ID</key><string>$PROFILE_UUID</string></dict>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/ExportOptions.plist" -exportPath "$OUT"
IPA="$(ls "$OUT"/*.ipa | head -1)"
echo "Signed IPA: $IPA"

if [[ "${1:-}" == "--upload" ]]; then
  : "${ASC_KEY_ID:?set ASC_KEY_ID}" "${ASC_ISSUER_ID:?set ASC_ISSUER_ID}"
  xcrun altool --upload-app --type ios -f "$IPA" --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
fi

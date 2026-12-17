#!/bin/bash
# Remove BroBuddy from this Mac completely.
#   curl -fsSL https://huy100408.github.io/jarvis-install/uninstall.sh | bash
#   brobuddy uninstall [--yes] [--keep-data] [--dry-run]
# --keep-data  keep settings and Keychain items (reinstall picks them up)
# --dry-run    only list what would be removed
# Python and Homebrew are left alone: other apps may use them.
# Also removes what an install from before the rename (JARVIS) left behind.
set -uo pipefail

YES=false KEEP=false DRY=false
for arg in "$@"; do
  case "$arg" in
    --yes|-y) YES=true ;;
    --keep-data) KEEP=true ;;
    --dry-run) DRY=true ;;
    *) echo "Unknown option: $arg (use --yes, --keep-data, --dry-run)"; exit 2 ;;
  esac
done

LEGACY="jarvis"
DESTS=("${HOME}/Documents/BroBuddy" "${HOME}/Documents/Jarvis")
APPS=("/Applications/BroBuddy.app" "/Applications/Jarvis.app")
# Bundle id, Keychain services and the release site keep their original names.
BUNDLE_ID="com.jarvis.autonomous.mac"
SUPPORTS=("${HOME}/Library/Application Support/BroBuddy" "${HOME}/Library/Application Support/JARVIS")

for d in "${DESTS[@]}"; do
  if [ -f "${d}/.brobuddy-dev" ] || [ -f "${d}/.${LEGACY}-dev" ]; then
    echo "${d} is a development checkout. Not removing anything."
    exit 1
  fi
done

PROGRAM=()
# Only BroBuddy's own app and commands: same-named things from elsewhere stay.
for app in "${APPS[@]}"; do
  if [ "$(defaults read "${app}/Contents/Info" CFBundleIdentifier 2>/dev/null)" = "${BUNDLE_ID}" ]; then
    PROGRAM+=("${app}")
  fi
done
for cmd in "${HOME}/.local/bin/brobuddy" "/usr/local/bin/brobuddy" "${HOME}/.local/bin/${LEGACY}" "/usr/local/bin/${LEGACY}"; do
  grep -q "jarvis-install" "$cmd" 2>/dev/null && PROGRAM+=("$cmd")
done
# Only delete these folders when they are BroBuddy installs (a VERSION file), never a same-named folder.
for base in "${DESTS[@]}"; do
  for d in "${base}" "${base}.previous"; do
    [ -f "$d/VERSION" ] && PROGRAM+=("$d")
  done
done
PROGRAM+=(
  "${HOME}/Library/LaunchAgents/com.brobuddy.server.plist"
  "${HOME}/Library/LaunchAgents/com.brobuddy.core.plist"
  "${HOME}/Library/LaunchAgents/com.${LEGACY}.server.plist"
  "${HOME}/Library/LaunchAgents/com.${LEGACY}.core.plist"
  # Left by older versions (retired token bridge).
  "${HOME}/Library/LaunchAgents/com.${LEGACY}.bridge.plist"
  "/tmp/brobuddy_server.log"
  "/tmp/${LEGACY}_bridge.log"
  "${HOME}/Library/Caches/${BUNDLE_ID}"
  "${HOME}/Library/HTTPStorages/${BUNDLE_ID}"
  "${HOME}/Library/Saved Application State/${BUNDLE_ID}.savedState"
  # Retired account database: removed even with --keep-data (nothing reads it any more).
  "${HOME}/.brobuddy/accounts.db"
  "${HOME}/.${LEGACY}/accounts.db"
)
DATA=(
  "${SUPPORTS[@]}"
  "${HOME}/.brobuddy"
  "${HOME}/.${LEGACY}"
  "${HOME}/.${LEGACY}-credentials"
  "${HOME}/.config/brobuddy"
  "${HOME}/.config/${LEGACY}"
  "${HOME}/Library/Preferences/${BUNDLE_ID}.plist"
)
# google-session and local.jarvis.bridge were written by older versions (account sign-in, token bridge).
KEYCHAIN=(com.jarvis.companion.auth com.jarvis.provider-settings com.jarvis.google-session com.jarvis.discord local.jarvis.bridge)

TARGETS=("${PROGRAM[@]}")
$KEEP || TARGETS+=("${DATA[@]}")

echo "BroBuddy uninstaller"
echo
echo "Will remove:"
found=false
for p in "${TARGETS[@]}"; do
  if [ -e "$p" ] || [ -L "$p" ]; then echo "  $p"; found=true; fi
done
$found || echo "  (no BroBuddy files found)"
if $KEEP; then
  echo "Keeping settings and Keychain items (--keep-data)."
else
  echo "  Keychain items: ${KEYCHAIN[*]}"
  echo "  Privacy permissions granted to the BroBuddy app"
fi
echo

if $DRY; then echo "Dry run: nothing was removed."; exit 0; fi

if ! $YES; then
  answer=""
  printf "Remove BroBuddy now? Type yes to continue: "
  if ! { read -r answer < /dev/tty; } 2>/dev/null; then
    echo; echo "No terminal to confirm in. Re-run with --yes. Nothing was removed."; exit 1
  fi
  [ "$answer" = "yes" ] || { echo "Cancelled. Nothing was removed."; exit 0; }
fi

echo "Stopping BroBuddy..."
for agent in com.brobuddy.server com.brobuddy.core "com.${LEGACY}.bridge" "com.${LEGACY}.server" "com.${LEGACY}.core"; do
  launchctl bootout "gui/$(id -u)/${agent}" 2>/dev/null \
    || launchctl unload "${HOME}/Library/LaunchAgents/${agent}.plist" 2>/dev/null || true
done
pkill -f "brobuddy_server serve" 2>/dev/null || true
pkill -f "${LEGACY}_server serve" 2>/dev/null || true
pkill -f "dist/src/cli.js serve" 2>/dev/null || true
killall BroBuddyApp BroBuddySetup JarvisApp JarvisSetup 2>/dev/null || true
sleep 1

failed=()
for p in "${TARGETS[@]}"; do
  if [ -e "$p" ] || [ -L "$p" ]; then
    rm -rf "$p" 2>/dev/null || failed+=("$p")
  fi
done

if ! $KEEP; then
  for service in "${KEYCHAIN[@]}"; do
    for _ in $(seq 1 50); do
      security delete-generic-password -s "$service" >/dev/null 2>&1 || break
    done
  done
  tccutil reset All "${BUNDLE_ID}" >/dev/null 2>&1 || true
  defaults delete "${BUNDLE_ID}" >/dev/null 2>&1 || true
fi

echo
if [ ${#failed[@]} -gt 0 ]; then
  echo "Could not remove (needs your password or Finder):"
  for p in "${failed[@]}"; do echo "  $p"; done
  echo "Remove them with: sudo rm -rf <path>, or drag BroBuddy from Applications to the Trash."
  exit 1
fi
echo "BroBuddy was removed."
echo "Left in place: Python 3.12 and Homebrew (shared with other apps), and the"
echo "~/.local/bin PATH line in ~/.zshrc. Remove those yourself if nothing else needs them."

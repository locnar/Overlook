#!/bin/bash
# Build Overlook's Release configuration, signed with your Team, and install it as
# /Applications/Overlook.app (or in the folder given with --to, e.g. ~/Applications).
#
#   scripts/install-local.sh               build, install, open
#   scripts/install-local.sh --no-open     build and install, don't open it
#   scripts/install-local.sh --to ~/Applications
#   scripts/install-local.sh --check       build and check the signature only; install nothing
#   scripts/install-local.sh --ad-hoc      allow a build with no Team (see below)
#
# Signing comes from Config/Local.xcconfig (DEVELOPMENT_TEAM; see Config/Local.xcconfig.example).
# With a Team the app is signed with your Apple Development identity, has the hardened runtime,
# and keeps the same identity from build to build, so macOS keeps its permissions (Accessibility,
# Input Monitoring, Microphone) and its keychain items across installs. Without one the build is
# ad-hoc ("sign to run locally"): every install is a new identity, so the keychain asks again
# whether Overlook may read its saved tokens and passwords. That build is refused unless
# --ad-hoc is given.
set -euo pipefail

cd "$(dirname "$0")/.."

DEST_DIR="/Applications"
OPEN=1
CHECK_ONLY=0
ALLOW_ADHOC=0
while [ $# -gt 0 ]; do
  case "$1" in
    --to) DEST_DIR="${2:?--to needs a folder}"; shift 2 ;;
    --no-open) OPEN=0; shift ;;
    --check) CHECK_ONLY=1; OPEN=0; shift ;;
    --ad-hoc) ALLOW_ADHOC=1; shift ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    # The first version of this script took the folder as a bare argument.
    -*) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
    *) DEST_DIR="$1"; shift ;;
  esac
done

DERIVED="build/release-local"
APP="$DERIVED/Build/Products/Release/Overlook.app"
DEST="$DEST_DIR/Overlook.app"
LOG="$DERIVED/build.log"
mkdir -p "$DERIVED"

# The Team the build will be signed with, as Xcode resolves it (Config/Local.xcconfig, or empty).
TEAM=$(xcodebuild -project Overlook.xcodeproj -scheme Overlook -configuration Release \
  -showBuildSettings 2>/dev/null | awk -F' = ' '$1 ~ /^ *DEVELOPMENT_TEAM$/ {print $2; exit}')
if [ -z "$TEAM" ] && [ "$ALLOW_ADHOC" -eq 0 ]; then
  echo "No Team is set, so this would be an ad-hoc build." >&2
  echo "Set DEVELOPMENT_TEAM in Config/Local.xcconfig (see Config/Local.xcconfig.example)," >&2
  echo "or rerun with --ad-hoc to install an ad-hoc build anyway." >&2
  exit 1
fi

echo "Building Release$( [ -n "$TEAM" ] && echo " for Team $TEAM" || echo " (ad-hoc)" ) at $(git log --oneline -1)…"
if ! xcodebuild -project Overlook.xcodeproj -scheme Overlook -configuration Release \
    -derivedDataPath "$DERIVED" -quiet build >"$LOG" 2>&1; then
  grep -E "error:|BUILD FAILED" "$LOG" | head -20 >&2 || true
  echo "Build failed; the full log is in $LOG" >&2
  exit 1
fi

# The signature: valid, from the expected Team, with the hardened runtime, and without the
# library-validation exception that only an ad-hoc build carries (Config/Signing.xcconfig).
codesign --verify --strict --deep "$APP"
INFO=$(codesign -dv --verbose=2 "$APP" 2>&1)
SIGNED_TEAM=$(printf '%s\n' "$INFO" | awk -F= '/^TeamIdentifier=/ {print $2}')
AUTHORITY=$(printf '%s\n' "$INFO" | awk -F= '/^Authority=/ {print $2; exit}')
if [ -n "$TEAM" ]; then
  [ "$SIGNED_TEAM" = "$TEAM" ] || { echo "Signed for Team '$SIGNED_TEAM', expected '$TEAM'." >&2; exit 1; }
  printf '%s\n' "$INFO" | grep -q 'flags=.*runtime' || { echo "The hardened runtime is off." >&2; exit 1; }
  if codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q disable-library-validation; then
    echo "A Team build carries the ad-hoc entitlements (disable-library-validation)." >&2
    exit 1
  fi
fi
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo "?")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist" 2>/dev/null || echo "?")
echo "Signed: ${AUTHORITY:-ad-hoc}${SIGNED_TEAM:+ (Team $SIGNED_TEAM)}, version $VERSION ($BUILD)"

if [ "$CHECK_ONLY" -eq 1 ]; then
  echo "Checked $APP; nothing installed (--check)."
  exit 0
fi

[ -d "$DEST_DIR" ] || { echo "$DEST_DIR doesn't exist." >&2; exit 1; }
[ -w "$DEST_DIR" ] || { echo "Can't write to $DEST_DIR." >&2; exit 1; }

if pgrep -xq Overlook; then
  echo "Quitting the running copy…"
  osascript -e 'tell application "Overlook" to quit' >/dev/null 2>&1 || true
  # A window that is recording asks first; give it time to be answered.
  for _ in $(seq 1 60); do pgrep -xq Overlook || break; sleep 0.5; done
  pgrep -xq Overlook && { echo "Overlook is still running; quit it and rerun." >&2; exit 1; }
fi

# The new copy goes in beside the old one first, so a failed copy never leaves no app at all.
STAGED="$DEST_DIR/.Overlook.app.installing"
rm -rf "$STAGED"
ditto "$APP" "$STAGED"
rm -rf "$DEST"
mv "$STAGED" "$DEST"
echo "Installed $DEST"

if [ "$OPEN" -eq 1 ]; then
  open "$DEST"
fi

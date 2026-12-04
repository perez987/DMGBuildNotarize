#!/bin/zsh
# Builds a signed, notarized DMG of DMGBuildNotarize that opens without Gatekeeper warnings
# on any Mac:
#   <repo>/Distribute/DMGBuildNotarize-<version>.dmg
# Then publish.sh uploads it to the GitHub Release and updates the Sparkle feed (appcast.xml).
#
# Usage:
#   ./Scripts/release.sh                 full run: archive, export, notarize app, DMG
#   DMG_ONLY=1 ./Scripts/release.sh      reuse the app already notarized in the cache
#                                        and only rebuild, sign and notarize the DMG
#   ALLOW_DIRTY=1 ./Scripts/release.sh   build even with uncommitted changes (test DMG only:
#                                        publish.sh refuses to publish it)
#
# Before building, it stops if release <version> already exists on GitHub, if appcast.xml
# announces a higher build, or if there are uncommitted changes. Next to the DMG it writes
# <dmg>.commit with the commit it was built from; publish.sh checks it and tags the release on it.
#
# The DMG is made with the app's own Swift port of appdmg (Xcode-project/DMGBuildNotarize/
# Services/Appdmg), compiled here into a small command-line tool together with
# Scripts/make-dmg.swift, and with the app's own window design (Services/Appdmg/appdmg.json):
# the release DMG looks exactly like the DMGs the app makes. No Node or npm needed.
#
# Needs, all kept OUT of this repository:
#   - a "Developer ID Application" certificate (team ER43ZD2S4U) in the login keychain
#   - notarization credentials stored once in the keychain (the app-specific password is typed
#     at the prompt, never written in a file):
#       xcrun notarytool store-credentials "notary-profile" --apple-id <your Apple ID> --team-id ER43ZD2S4U
#
# Before each release raise MARKETING_VERSION (e.g. 1.6.1) and CURRENT_PROJECT_VERSION
# (e.g. 0161) in the project: Sparkle compares the build number.

# This script uses zsh syntax. If it was started with "sh release.sh" or "bash release.sh",
# run it again under zsh.
[ -n "${ZSH_VERSION:-}" ] || exec /bin/zsh "$0" "$@"

set -euo pipefail

SCRIPT_DIR="${0:A:h}"                 # .../DMGBuildNotarize/Scripts
REPO_ROOT="${SCRIPT_DIR:h}"           # .../DMGBuildNotarize (git repository root)
XCODE_DIR="$REPO_ROOT/Xcode-project"  # where DMGBuildNotarize.xcodeproj lives
PROJECT="$XCODE_DIR/DMGBuildNotarize.xcodeproj"
REPO=perez987/DMGBuildNotarize        # GitHub repository that holds the releases
APP=DMGBuildNotarize                  # app target and PRODUCT_NAME: the .app and the DMG volume
SCHEME=DMGBuildNotarize               # shared scheme (xcshareddata/xcschemes)
ASSET_BASE=DMGBuildNotarize           # DMG file name: DMGBuildNotarize-<version>.dmg
FEED=appcast.xml                      # SUFeedURL, at the repository root on main
TEAM=ER43ZD2S4U
IDENTITY="Developer ID Application"
NOTARY_PROFILE=notary-profile
# Built outside the repository and outside synced folders (iCloud/Dropbox add extended
# attributes that make code signing fail).
WORK="$HOME/Library/Caches/DMGBuildNotarizeRelease"
DIST="$REPO_ROOT/Distribute"
APP_PATH="$WORK/export/$APP.app"
DMG_ONLY="${DMG_ONLY:-0}"
ALLOW_DIRTY="${ALLOW_DIRTY:-0}"
APP_COMMIT="$WORK/app.commit"         # commit the cached app was built from (for DMG_ONLY)
APPDMG_DIR="$XCODE_DIR/DMGBuildNotarize/Services/Appdmg"   # the app's appdmg port
APPDMG_JSON="$APPDMG_DIR/appdmg.json"                       # the DMG window design

# --- Checks ---------------------------------------------------------------------------------
identities=$(security find-identity -v -p codesigning)
grep -qF "$IDENTITY" <<< "$identities" \
  || { echo "No \"$IDENTITY\" certificate in the keychain."; exit 1; }
[[ -f "$APPDMG_JSON" ]] || { echo "Missing $APPDMG_JSON"; exit 1; }

# Submits a file to Apple's notary service and fails if it isn't accepted.
notarize() {
  local file=$1 out id
  out=$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json) || true
  print -r -- "$out"
  if ! print -r -- "$out" | grep -q '"status" *: *"Accepted"'; then
    id=$(print -r -- "$out" | sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' | head -1)
    echo "Notarization failed for $file"
    [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE"
    exit 1
  fi
}

# Reads a build setting of the app target only (the scheme also lists the test target).
setting() {
  print -r -- "$settings" | awk -F' = ' -v key="$1" -v target="$APP" '
    { sub(/\r$/, "") }
    /^Build settings for action / {
      name = $0; sub(/.* and target /, "", name); sub(/:[ \t]*$/, "", name); gsub(/"/, "", name)
      inapp = (name == target); next
    }
    inapp { k = $1; gsub(/^[ \t]+|[ \t]+$/, "", k); if (k == key) { print $2; exit } }'
}

# --- Version --------------------------------------------------------------------------------
settings=$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release -showBuildSettings 2>&1) \
  || { print -r -- "$settings"; echo "xcodebuild -showBuildSettings failed"; exit 1; }
VERSION=$(setting MARKETING_VERSION)
BUILD=$(setting CURRENT_PROJECT_VERSION)
[[ -n "$VERSION" && -n "$BUILD" ]] || { print -r -- "$settings" | grep -E "^Build settings for action|MARKETING_VERSION|CURRENT_PROJECT_VERSION" | head -10
     echo "Couldn't read the version from $PROJECT"; exit 1; }
[[ "$BUILD" == <-> ]] || { echo "CURRENT_PROJECT_VERSION ($BUILD) must be a plain number for Sparkle."; exit 1; }
echo "==> $APP $VERSION ($BUILD)"

# --- Is this version still unpublished? (checked now, before the long build) ----------------
DMG_NAME="$ASSET_BASE-$VERSION.dmg"
if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  if gh release view "$VERSION" --repo "$REPO" >/dev/null 2>&1; then
    echo "Release $VERSION already exists on GitHub. Raise MARKETING_VERSION and CURRENT_PROJECT_VERSION first."
    exit 1
  fi
else
  echo "    (gh missing or not signed in: can't check whether release $VERSION already exists)"
fi
# Sparkle only offers a build number higher than the one installed, so the feed's must not be higher.
# (10# reads numbers such as 0160 as decimal, not octal.)
feed_build=$(sed -n 's:.*<sparkle\:version>\([0-9]*\)</sparkle\:version>.*:\1:p' "$REPO_ROOT/$FEED" 2>/dev/null | head -1)
if [[ -n "$feed_build" ]] && (( 10#$feed_build > 10#$BUILD )); then
  echo "$FEED already announces build $feed_build, higher than this build $BUILD. Raise CURRENT_PROJECT_VERSION."
  exit 1
fi

# --- Which commit is being built ------------------------------------------------------------
# publish.sh tags the release on this commit, so the DMG must come from committed code.
# ALLOW_DIRTY=1 builds anyway (for a test DMG); publish.sh then refuses to publish it.
if git -C "$REPO_ROOT" diff --quiet HEAD --; then
  SOURCE_COMMIT=$(git -C "$REPO_ROOT" rev-parse HEAD)
elif [[ "$ALLOW_DIRTY" == 1 ]]; then
  echo "    Uncommitted changes are built in (ALLOW_DIRTY=1): this DMG can't be published."
  SOURCE_COMMIT=dirty
else
  git -C "$REPO_ROOT" status --short --untracked-files=no
  echo "Uncommitted changes: commit them first (or ALLOW_DIRTY=1 for a test DMG that won't be published)."
  exit 1
fi
mkdir -p "$WORK" "$DIST"

# --- DMG tool (built now, so a compile error fails before the long build) -------------------
echo "==> Compiling make-dmg from the app's appdmg port"
MAKE_DMG="$WORK/make-dmg"
xcrun swiftc -O -parse-as-library -default-isolation MainActor -o "$MAKE_DMG" \
  "$SCRIPT_DIR/make-dmg.swift" "$APPDMG_DIR"/*.swift

if [[ "$DMG_ONLY" == 1 ]]; then
  # --- Reuse the app from the last full run ---------------------------------------------------
  [[ -d "$APP_PATH" ]] || { echo "No $APP_PATH: run once without DMG_ONLY=1."; exit 1; }
  built=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist")
  [[ "$built" == "$BUILD" ]] \
    || { echo "The cached app is build $built, the project is $BUILD: run without DMG_ONLY=1."; exit 1; }
  xcrun stapler validate "$APP_PATH" >/dev/null \
    || { echo "The cached app isn't notarized: run without DMG_ONLY=1."; exit 1; }
  cached_commit=$(cat "$APP_COMMIT" 2>/dev/null || echo unknown)
  if [[ "$cached_commit" != "$SOURCE_COMMIT" ]]; then
    echo "    The cached app was built from $cached_commit, not from $SOURCE_COMMIT."
    [[ "$ALLOW_DIRTY" == 1 ]] || { echo "Run without DMG_ONLY=1 to rebuild it."; exit 1; }
    SOURCE_COMMIT=dirty
  fi
  echo "==> Reusing the notarized app in $APP_PATH"
else
  rm -rf "$WORK/export" "$WORK/$APP.xcarchive" "$WORK/$APP.zip" "$APP_COMMIT"

  # --- Archive and export -------------------------------------------------------------------
  echo "==> Archiving a Release build"
  # DerivedData is kept between runs: publish.sh uses Sparkle's sign_update from it.
  xcodebuild archive -quiet \
    -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination "generic/platform=macOS" \
    -archivePath "$WORK/$APP.xcarchive" -derivedDataPath "$WORK/DerivedData" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" DEVELOPMENT_TEAM="$TEAM"

  echo "==> Exporting, signed with Developer ID"
  cat > "$WORK/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>$IDENTITY</string>
</dict>
</plist>
PLIST
  xcodebuild -exportArchive -quiet \
    -archivePath "$WORK/$APP.xcarchive" \
    -exportOptionsPlist "$WORK/ExportOptions.plist" \
    -exportPath "$WORK/export"
  [[ -d "$APP_PATH" ]] || { echo "The export didn't produce $APP_PATH"; exit 1; }
  codesign --verify --deep --strict --verbose=2 "$APP_PATH"

  # --- Notarize the app ---------------------------------------------------------------------
  echo "==> Notarizing the app"
  ditto -c -k --keepParent "$APP_PATH" "$WORK/$APP.zip"
  notarize "$WORK/$APP.zip"
  xcrun stapler staple "$APP_PATH"
  print -r -- "$SOURCE_COMMIT" > "$APP_COMMIT"
fi

# --- DMG ------------------------------------------------------------------------------------
echo "==> Building the DMG"
DMG="$DIST/$DMG_NAME"
rm -rf "$DMG" "$DMG.commit" "$WORK/dmg-work"
# Window design from appdmg.json (600 × 320, 128-point icons, grey arrow on a transparent
# background, ULFO on APFS); the volume is named after the app.
"$MAKE_DMG" "$APPDMG_JSON" "$APP_PATH" "$APP" "$DMG" "$WORK/dmg-work"
[[ -f "$DMG" ]] || { echo "No DMG was made at $DMG"; exit 1; }

echo "==> Signing and notarizing the DMG"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

echo "==> What Gatekeeper will say on another Mac"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
spctl --assess --type execute --verbose=2 "$APP_PATH"
print -r -- "$SOURCE_COMMIT" > "$DMG.commit"
echo "==> Done: $DMG (built from ${SOURCE_COMMIT:0:7})"
echo "    Next: RELEASE_NOTES=\$'First change\\nSecond change' ./Scripts/publish.sh"

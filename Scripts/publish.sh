#!/bin/zsh
# Publishes the DMG that release.sh built:
#   1. a GitHub Release (tag and title <version>, e.g. 1.6.1, no "v") in perez987/DMGBuildNotarize
#      holding DMGBuildNotarize-<version>.dmg, tagged on the commit the DMG was built from
#   2. the Sparkle update feed appcast.xml (repository root, on main) pointing at that DMG.
#      This is the feed SUFeedURL in Xcode-project/DMGBuildNotarize/Info.plist reads.
#   3. a "## <version> - <date>" entry at the top of Releases-changelog.md
# Then it checks that the DMG URL in the feed can be downloaded.
#
# Usage (from anywhere), one change per line:
#   RELEASE_NOTES=$'First change\nSecond change' ./Scripts/publish.sh
#   RELEASE_TITLE='Short summary' RELEASE_NOTES=$'…' ./Scripts/publish.sh
# The notes are listed on the GitHub Release, added at the top of the feed's description as
# "What's New in DMGBuildNotarize <version>" (any earlier history in the description is kept)
# and in Releases-changelog.md. HTML such as <i>…</i> is allowed. RELEASE_TITLE (optional) is
# the bold line of the changelog entry.
#
# If an earlier run stopped half way (the DMG is on the release but the feed wasn't updated),
# running it again finishes the job instead of uploading the DMG a second time.
#
# Needs: release.sh run first on committed code; main in step with origin/main; `gh`
# installed and signed in (gh auth login); the Sparkle EdDSA private key in the login keychain
# (the one matching SUPublicEDKey in Info.plist). Sparkle's generate_keys stores it under the
# account "ed25519" unless --account was used; if you used another account, run with
# SPARKLE_ACCOUNT=<name>.

# This script uses zsh syntax: if started with sh/bash, run it again under zsh.
[ -n "${ZSH_VERSION:-}" ] || exec /bin/zsh "$0" "$@"

set -euo pipefail

SCRIPT_DIR="${0:A:h}"                 # .../DMGBuildNotarize/Scripts
REPO_ROOT="${SCRIPT_DIR:h}"           # .../DMGBuildNotarize (git repository root)
XCODE_DIR="$REPO_ROOT/Xcode-project"  # where DMGBuildNotarize.xcodeproj lives
PROJECT="$XCODE_DIR/DMGBuildNotarize.xcodeproj"
REPO=perez987/DMGBuildNotarize        # GitHub repository that holds the releases and the feed
BRANCH=main                           # SUFeedURL reads the feed from this branch
APP=DMGBuildNotarize                  # app target and PRODUCT_NAME
SCHEME=DMGBuildNotarize               # shared scheme (xcshareddata/xcschemes)
ASSET_BASE=DMGBuildNotarize
FEED=appcast.xml
CHANGELOG=Releases-changelog.md
SPARKLE_ACCOUNT="${SPARKLE_ACCOUNT:-ed25519}"
WORK="$HOME/Library/Caches/DMGBuildNotarizeRelease"
APPCAST="$REPO_ROOT/$FEED"
git=(git -C "$REPO_ROOT")

# --- Checks ---------------------------------------------------------------------------------
command -v gh >/dev/null || { echo "gh is missing: brew install gh && gh auth login"; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "gh isn't signed in: gh auth login"; exit 1; }

SIGN_UPDATE="$WORK/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
[[ -x "$SIGN_UPDATE" ]] || { echo "Sparkle's sign_update isn't there — run release.sh first."; exit 1; }

[[ -f "$APPCAST" ]] || { echo "No $APPCAST"; exit 1; }
[[ -f "$REPO_ROOT/$CHANGELOG" ]] || { echo "No $REPO_ROOT/$CHANGELOG"; exit 1; }

# The push at the end must carry only the feed and changelog commit, and the release must
# come from code that is on GitHub: no uncommitted changes, and main the same as origin/main.
b=$($git rev-parse --abbrev-ref HEAD)
[[ "$b" == "$BRANCH" ]] || { echo "Switch to $BRANCH first (now on $b)."; exit 1; }
$git diff --quiet HEAD -- || { $git status --short --untracked-files=no
  echo "Uncommitted changes: commit or discard them first."; exit 1; }
$git fetch -q origin "$BRANCH"
[[ "$($git rev-parse HEAD)" == "$($git rev-parse "origin/$BRANCH")" ]] || {
  $git status -sb | head -1
  echo "$BRANCH isn't the same as origin/$BRANCH: push (or pull) first."; exit 1; }
HEAD_COMMIT=$($git rev-parse HEAD)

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

settings=$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release -showBuildSettings 2>&1) \
  || { print -r -- "$settings"; echo "xcodebuild -showBuildSettings failed"; exit 1; }
VERSION=$(setting MARKETING_VERSION)
BUILD=$(setting CURRENT_PROJECT_VERSION)
MINIMUM=$(setting MACOSX_DEPLOYMENT_TARGET)
[[ -n "$VERSION" && -n "$BUILD" && -n "$MINIMUM" ]] || { print -r -- "$settings" | grep -E "^Build settings for action|MARKETING_VERSION|CURRENT_PROJECT_VERSION" | head -10
     echo "Couldn't read the version from $PROJECT"; exit 1; }
TAG="$VERSION"
ASSET="$ASSET_BASE-$VERSION.dmg"
DMG="$REPO_ROOT/Distribute/$ASSET"
URL="https://github.com/$REPO/releases/download/$TAG/$ASSET"

[[ -f "$DMG" ]] || { echo "No $DMG — run release.sh first."; exit 1; }

# The commit release.sh built the DMG from; a new release is tagged on it.
SOURCE_COMMIT=$(cat "$DMG.commit" 2>/dev/null || true)
case "$SOURCE_COMMIT" in
  "") echo "No $DMG.commit: rebuild the DMG with release.sh."; exit 1 ;;
  dirty) echo "$ASSET was built with uncommitted changes (ALLOW_DIRTY=1): rebuild it from committed code."; exit 1 ;;
esac
$git merge-base --is-ancestor "$SOURCE_COMMIT" "origin/$BRANCH" 2>/dev/null \
  || { echo "$ASSET was built from ${SOURCE_COMMIT:0:7}, which isn't on origin/$BRANCH."; exit 1; }
[[ "$SOURCE_COMMIT" == "$HEAD_COMMIT" ]] \
  || echo "    Note: $ASSET was built from ${SOURCE_COMMIT:0:7}; $BRANCH has moved on to ${HEAD_COMMIT:0:7}."

# Checks that a URL downloads (following GitHub's redirect), trying a few times.
url_ok() {
  local code
  for attempt in 1 2 3 4 5; do
    code=$(curl -sIL -o /dev/null -w '%{http_code}' "$1" || true)
    [[ "$code" == 200 ]] && return 0
    sleep 3
  done
  echo "    $1 answered HTTP $code"
  return 1
}

# --- What is already published (an earlier run may have stopped half way) ------------------
release_exists=0
gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 && release_exists=1
asset_uploaded=0
if (( release_exists )); then
  # Read the list first: with pipefail, "gh … | grep -q" can fail when grep stops early.
  uploaded=$(gh release view "$TAG" --repo "$REPO" --json assets -q '.assets[].name')
  grep -qxF "$ASSET" <<< "$uploaded" && asset_uploaded=1
fi
feed_version=$(sed -n 's:.*<sparkle\:shortVersionString>\(.*\)</sparkle\:shortVersionString>.*:\1:p' "$APPCAST" | head -1)
feed_url=$(sed -n 's:.*url="\([^"]*\)".*:\1:p' "$APPCAST" | head -1)

if (( asset_uploaded )) && [[ "$feed_version" == "$VERSION" && "$feed_url" == "$URL" ]]; then
  echo "$APP $VERSION is already published (release $TAG and $FEED)."
  url_ok "$URL" && echo "    $URL downloads." || exit 1
  echo "    For a new release raise MARKETING_VERSION and CURRENT_PROJECT_VERSION first."
  exit 0
fi

if (( asset_uploaded )); then
  echo "==> $ASSET is already on release $TAG but $FEED doesn't point at it yet: finishing the job."
  # The feed's signature is made from the local DMG, so the uploaded one must be the same file.
  remote_size=$(gh release view "$TAG" --repo "$REPO" --json assets \
    -q ".assets[] | select(.name == \"$ASSET\") | .size")
  local_size=$(stat -f %z "$DMG")
  if [[ -n "$remote_size" && "$remote_size" != "$local_size" ]]; then
    echo "The $ASSET on release $TAG ($remote_size bytes) isn't the one in Distribute/ ($local_size bytes)."
    echo "Replace it with: gh release upload $TAG \"$DMG\" --clobber --repo $REPO, then run again."
    exit 1
  fi
fi

# --- Release notes --------------------------------------------------------------------------
[[ "${RELEASE_NOTES:-}" != *']]>'* ]] || { echo "The release notes can't contain ]]>."; exit 1; }
changes=("${(@f)${RELEASE_NOTES:-}}")
changes=(${changes:#})                       # drop empty lines
# Every version in the feed gets its own "What's New" list, so notes are required.
(( ${#changes} )) || { echo "Set RELEASE_NOTES, e.g. RELEASE_NOTES=\$'First change\\nSecond change' $0"; exit 1; }
notes=$(printf -- '- %s\n' "${changes[@]}")

echo "==> $APP $VERSION ($BUILD) → $REPO $TAG, built from ${SOURCE_COMMIT:0:7}"

# --- Sparkle signature ----------------------------------------------------------------------
echo "==> Signing the update for Sparkle (keychain account: $SPARKLE_ACCOUNT)"
# Prints: sparkle:edSignature="…" length="…"
signature=$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" "$DMG")
[[ "$signature" == *edSignature=* && "$signature" == *length=* ]] || { echo "sign_update failed: $signature"; exit 1; }

# --- GitHub Release -------------------------------------------------------------------------
if (( asset_uploaded )); then
  :                                          # nothing to upload
elif (( release_exists )); then
  echo "==> Adding $ASSET to release $TAG"
  gh release upload "$TAG" "$DMG" --repo "$REPO"
else
  echo "==> Creating GitHub Release $TAG with $ASSET"
  gh release create "$TAG" "$DMG" --repo "$REPO" --target "$SOURCE_COMMIT" \
    --title "$VERSION" --notes "$notes"
fi

# --- Update feed and changelog --------------------------------------------------------------
echo "==> Updating $FEED and $CHANGELOG"
APPCAST="$APPCAST" CHANGELOG="$REPO_ROOT/$CHANGELOG" APPNAME="$APP" VERSION="$VERSION" \
BUILD="$BUILD" MINIMUM="$MINIMUM" SIGNATURE="$signature" \
PUBDATE="$(LC_ALL=C date "+%a, %d %b %Y %H:%M:%S %z")" \
LOGDATE="$(LC_ALL=C date "+%b %-d, %Y")" \
URL="$URL" CHANGES="${(pj:\n:)changes}" TITLE="${RELEASE_TITLE:-}" \
/usr/bin/python3 "$SCRIPT_DIR/update-feed.py"

$git add "$FEED" "$CHANGELOG"
if $git diff --cached --quiet; then
  echo "    $FEED and $CHANGELOG already up to date."
else
  $git commit -q -m "Publish update feed for $APP $VERSION"
  $git push -q origin "$BRANCH"
fi

# --- Check the download -------------------------------------------------------------------
echo "==> Checking that the DMG in the feed downloads"
url_ok "$URL" || { echo "The feed points at a DMG that can't be downloaded: check release $TAG."; exit 1; }
echo "==> Done: https://github.com/$REPO/releases/tag/$TAG"
echo "    (raw.githubusercontent.com may serve the old $FEED for a few minutes)"

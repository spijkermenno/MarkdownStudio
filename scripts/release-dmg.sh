#!/usr/bin/env bash
# Build Markdown Studio for macOS outside the App Store:
# archive -> Developer ID export -> notarize + staple app -> DMG -> notarize + staple DMG
# -> attach to a GitHub release (a draft unless --publish).
#
# Usage: scripts/release-dmg.sh [--publish] [--no-upload] [version]
#   version defaults to MARKETING_VERSION; the release tag is v<version>.
#
# Needs ~/.appstoreconnect/asc.env (ASC_ISSUER, ASC_KEY_ID, ASC_KEY_PATH). The key is
# only read in place: it is used for cloud signing and notarization, never copied.
set -euo pipefail

PUBLISH=0 UPLOAD=1
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --publish) PUBLISH=1 ;;
    --no-upload) UPLOAD=0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# shellcheck disable=SC1090
source ~/.appstoreconnect/asc.env
KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"
AUTH=(-allowProvisioningUpdates
      -authenticationKeyPath "$KEY_PATH"
      -authenticationKeyID "$ASC_KEY_ID"
      -authenticationKeyIssuerID "$ASC_ISSUER")
NOTARY=(--key "$KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER" --wait)

PROJECT=MarkdownStudio.xcodeproj
SCHEME="Markdown Studio"
TEAM=327PJMKH2C
VOLNAME="Markdown Studio"

VERSION="${1:-$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" -destination 'generic/platform=macOS' \
  -showBuildSettings 2>/dev/null | awk -F' = ' '/ MARKETING_VERSION /{print $2; exit}')}"
TAG="v$VERSION"
OUT="$ROOT/build/release"
ARCHIVE="$OUT/MarkdownStudio.xcarchive"
EXPORT="$OUT/export"
DMG="$OUT/MarkdownStudio-$VERSION.dmg"

step() { printf '\n==> %s\n' "$*"; }

rm -rf "$OUT"
mkdir -p "$OUT"

step "Archiving $VERSION"
xcodebuild archive -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
  DEVELOPMENT_TEAM="$TEAM" "${AUTH[@]}" -quiet

step "Exporting with Developer ID signing"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
  -exportOptionsPlist Config/ExportOptions-DeveloperID.plist "${AUTH[@]}"
APP="$(find "$EXPORT" -maxdepth 1 -name '*.app' -print -quit)"
[[ -n "$APP" ]] || { echo "no .app in $EXPORT" >&2; exit 1; }
codesign --verify --deep --strict "$APP"
codesign -dv "$APP" 2>&1 | grep -E '^(Authority=Developer ID|TeamIdentifier)'

step "Notarizing the app"
ditto -c -k --keepParent "$APP" "$OUT/app.zip"
xcrun notarytool submit "$OUT/app.zip" "${NOTARY[@]}"
xcrun stapler staple "$APP"
rm "$OUT/app.zip"

step "Building $DMG"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$(basename "$APP")"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGE"

# The cloud-managed Developer ID key lives at Apple, so the DMG itself can only be
# signed if a Developer ID Application identity is installed locally. Notarization
# works for unsigned DMGs too.
IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' "/Developer ID Application: .*\\($TEAM\\)/{print \$2; exit}")"
if [[ -n "$IDENTITY" ]]; then
  codesign --sign "$IDENTITY" --timestamp "$DMG"
fi

step "Notarizing the DMG"
xcrun notarytool submit "$DMG" "${NOTARY[@]}"
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG" || true
(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")

if (( ! UPLOAD )); then
  step "Done (not uploaded): $DMG"
  exit 0
fi

step "Uploading to GitHub release $TAG"
if gh release view "$TAG" >/dev/null 2>&1; then
  gh release upload "$TAG" "$DMG" "$DMG.sha256" --clobber
else
  FLAGS=(--title "Markdown Studio $VERSION" --generate-notes --target "$(git rev-parse HEAD)")
  (( PUBLISH )) || FLAGS+=(--draft)
  gh release create "$TAG" "$DMG" "$DMG.sha256" "${FLAGS[@]}"
fi
gh release view "$TAG" --json url,isDraft -q '.url + (if .isDraft then "  (draft)" else "" end)'

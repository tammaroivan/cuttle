#!/usr/bin/env bash
# Builds a universal Cuttle.app, zips it for GitHub Releases and writes the matching Homebrew cask.
#
#   scripts/release.sh
#       Signs with "Cuttle Self-Signed" (see scripts/make-signing-cert.sh). Not notarised: the cask
#       clears the quarantine flag, and the README explains "Open Anyway" for manual downloads.
#
#   SIGN_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=cuttle scripts/release.sh
#       Developer ID route: also notarises and staples. Notary credentials, either
#       NOTARY_PROFILE (xcrun notarytool store-credentials …) or, in CI, an App Store Connect API key
#       (NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER).
set -euo pipefail
cd "$(dirname "$0")/.."

export SIGN_ID="${SIGN_ID:-Cuttle Self-Signed}"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
APP=build/Cuttle.app
ZIP="${ZIP:-build/Cuttle-$VERSION.zip}"   # nightly.yml names its own

swift test
./build.sh --universal

if [[ "$SIGN_ID" == Developer\ ID* ]]; then
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    auth=(--keychain-profile "$NOTARY_PROFILE")
  else
    : "${NOTARY_KEY_PATH:?Set NOTARY_PROFILE, or NOTARY_KEY_PATH/NOTARY_KEY_ID/NOTARY_ISSUER}"
    auth=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
  fi
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  echo "Submitting $ZIP for notarisation…"
  xcrun notarytool submit "$ZIP" "${auth[@]}" --wait
  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose "$APP"
fi

rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
SHA=$(shasum -a 256 "$ZIP" | awk '{print $1}')
sed -e "s/^  version \".*\"/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" Casks/cuttle.rb > build/cuttle.rb

echo
echo "Release artefact: $ZIP"
echo "sha256:           $SHA"
echo "Updated cask:     build/cuttle.rb  (copy to the homebrew-tap repo as Casks/cuttle.rb)"

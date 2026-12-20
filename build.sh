#!/usr/bin/env bash
# Builds build/Cuttle.app (Xcode or the Command Line Tools required, macOS 13+).
#
#   ./build.sh                      this Mac's architecture, signed with "Cuttle Self-Signed" if that
#                                   identity is in your keychain (scripts/make-signing-cert.sh), else ad-hoc
#   ./build.sh --install            same, then quit any running Cuttle, replace /Applications/Cuttle.app,
#                                   clear its stale Accessibility grant and launch it (macOS asks again)
#   ./build.sh --universal          arm64 + x86_64 (flags can be combined)
#   SIGN_ID="Developer ID Application: Your Name (TEAMID)" ./build.sh --universal
#                                   hardened runtime + timestamp, ready for notarisation
#   SIGN_ID=- ./build.sh            force ad-hoc
set -euo pipefail
cd "$(dirname "$0")"

ARCHS="$(uname -m)"
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --universal) ARCHS="arm64 x86_64" ;;
    --install) INSTALL=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

APP="build/Cuttle.app"
mkdir -p build/bin
bins=()
for arch in $ARCHS; do
  swift build -c release --arch "$arch" --product Cuttle
  # Copy each slice out right away: some SwiftPM versions share one output folder across archs.
  cp "$(swift build -c release --arch "$arch" --product Cuttle --show-bin-path)/Cuttle" "build/bin/Cuttle-$arch"
  bins+=("build/bin/Cuttle-$arch")
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "${bins[@]}" -output "$APP/Contents/MacOS/Cuttle"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# The on-device name model (Create ML word tagger, ~1.5 MB). Without it the app uses NLTagger for names.
[[ -d Resources/NameTagger.mlmodelc ]] && cp -R Resources/NameTagger.mlmodelc "$APP/Contents/Resources/"

# macOS ties the Accessibility grant to the signature. Ad-hoc signatures change on every build, so the
# grant has to be given again after each rebuild; a fixed identity (even self-signed) keeps it.
# Real identities get the hardened runtime; Developer ID (for notarisation) also gets a secure timestamp.
if [[ -z "${SIGN_ID:-}" ]]; then
  SIGN_ID="-"
  security find-identity -p codesigning 2>/dev/null | grep -q '"Cuttle Self-Signed"' && SIGN_ID="Cuttle Self-Signed"
fi
SIGN_ARGS=(--force --entitlements Resources/Cuttle.entitlements --sign "$SIGN_ID")
[[ "$SIGN_ID" != "-" ]] && SIGN_ARGS+=(--options runtime)
[[ "$SIGN_ID" == Developer\ ID* ]] && SIGN_ARGS+=(--timestamp)
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --strict "$APP"

echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Cuttle"), signed: $SIGN_ID)"

if [[ $INSTALL == 1 ]]; then
  # Quit politely, then make sure it's gone before replacing the bundle.
  osascript -e 'tell application id "com.ivantammaro.cuttle" to quit' >/dev/null 2>&1 || true
  for _ in {1..20}; do pgrep -x Cuttle >/dev/null || break; sleep 0.1; done
  pkill -x Cuttle 2>/dev/null || true
  rm -rf /Applications/Cuttle.app
  cp -R "$APP" /Applications/
  # An ad-hoc build never matches the old grant, so clear it and let macOS ask again.
  if [[ "$SIGN_ID" == "-" ]]; then tccutil reset Accessibility com.ivantammaro.cuttle >/dev/null; fi
  open /Applications/Cuttle.app
  echo "Installed and launched /Applications/Cuttle.app"
  echo "If macOS asks, grant Accessibility (System Settings → Privacy & Security → Accessibility)."
else
  echo "Install:  ./build.sh --install"
fi

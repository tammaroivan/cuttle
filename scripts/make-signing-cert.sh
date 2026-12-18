#!/usr/bin/env bash
# Creates the "Cuttle Self-Signed" code-signing identity. You only need to run this once.
#
# Why: macOS ties the Accessibility grant to the app's signature. Ad-hoc signatures change on every
# build, so users would have to grant access again after every update. Signing every release with
# the same self-signed certificate keeps the grant across updates. No Apple account is involved.
# A self-signed certificate does not satisfy Gatekeeper; the Homebrew cask and the README handle that.
#
#   scripts/make-signing-cert.sh
#
# What it does:
#   1. creates a 10-year RSA key and certificate (code signing only) in a temporary folder
#   2. imports them into your login keychain, so ./build.sh and scripts/release.sh pick them up
#   3. writes build/signing/cuttle-signing.p12 plus its password, for the GitHub secrets
#
# Keep the .p12 somewhere safe (a password manager). If it is lost, the next release gets a new
# signature and every user has to grant Accessibility once more.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="Cuttle Self-Signed"
if security find-identity -p codesigning | grep -q "\"$NAME\""; then
  echo "\"$NAME\" is already in your keychain. Delete it in Keychain Access first to make a new one." >&2
  exit 1
fi

OUT=build/signing
mkdir -p "$OUT"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

# /usr/bin/openssl (LibreSSL) writes a .p12 that macOS's `security import` accepts.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
PASSWORD=$(uuidgen)
/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -out "$OUT/cuttle-signing.p12" -passout "pass:$PASSWORD"
printf '%s\n' "$PASSWORD" > "$OUT/cuttle-signing.password"
chmod 600 "$OUT/cuttle-signing.p12" "$OUT/cuttle-signing.password"

security import "$OUT/cuttle-signing.p12" -P "$PASSWORD" -T /usr/bin/codesign \
  -k "$HOME/Library/Keychains/login.keychain-db"

echo
echo "Created \"$NAME\" in your login keychain."
echo "  $OUT/cuttle-signing.p12       back this up, then delete it here"
echo "  $OUT/cuttle-signing.password  its password"
echo
echo "GitHub secrets for .github/workflows/release.yml:"
echo "  gh secret set SIGNING_P12 < <(base64 -i $OUT/cuttle-signing.p12)"
echo "  gh secret set SIGNING_P12_PASSWORD < $OUT/cuttle-signing.password"

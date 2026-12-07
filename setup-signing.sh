#!/bin/bash
# Optional, one-time: create a self-signed "auth-dev" code-signing identity in the login
# keychain so every Auth build keeps a stable signature (fewer keychain/TCC re-prompts than
# ad-hoc signing). build.sh picks it up automatically when present.
set -euo pipefail

NAME="auth-dev"
KEYCHAIN="${AUTH_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; then
  echo "Identity \"$NAME\" already exists in $KEYCHAIN — nothing to do."
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS="$(uuidgen)"

cat > "$WORK/cert.cnf" <<CNF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -config "$WORK/cert.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" >/dev/null 2>&1

# Prefer legacy PKCS#12 algorithms so `security import` accepts the bundle on every macOS.
if openssl pkcs12 -help 2>&1 | grep -q -- '-legacy'; then LEGACY="-legacy"; else LEGACY=""; fi
openssl pkcs12 -export $LEGACY -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -name "$NAME" -out "$WORK/$NAME.p12" -passout "pass:$PASS" >/dev/null 2>&1

security import "$WORK/$NAME.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created code-signing identity \"$NAME\" in $KEYCHAIN."
echo "Run ./build.sh to sign Auth with it."

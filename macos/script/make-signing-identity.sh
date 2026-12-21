#!/usr/bin/env bash
# Creates the self-signed code-signing identity "TokenOverlay Local Signing" in the login keychain (once per Mac).
# A stable signature keeps macOS permissions (Accessibility) and keychain access across rebuilds; the ad-hoc
# signature changes with every build. The identity is for this Mac only and signs nothing but TokenOverlay.
# User decision 2026-12-05 ("만들기"). The key files live only in a temporary folder and are deleted at once.
set -euo pipefail
NAME="TokenOverlay Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then echo "already there: $NAME"; exit 0; fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/openssl.cnf" <<CNF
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
subjectKeyIdentifier = hash
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/openssl.cnf" \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
  -out "$WORK/identity.p12" -passout "pass:$PASS" 2>/dev/null
security import "$WORK/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "created: $NAME"
security find-certificate -c "$NAME" -Z | grep -E "SHA-256|SHA-1" || true

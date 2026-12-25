#!/bin/zsh
set -euo pipefail

CERT_NAME="${SIGN_IDENTITY:-WeComLoginHelper Local}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
IMPORT_ONLY=false

has_codesign_identity() {
    local needle="$1"
    local identities="$2"
    [[ -n "$needle" ]] && [[ "$identities" == *"\"$needle\""* || "$identities" == *" $needle "* ]]
}

if [[ "${1:-}" == "--import-only" ]]; then
    IMPORT_ONLY=true
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

if ! security find-certificate -c "$CERT_NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "==> Generating 10-year self-signed Code Signing certificate ($CERT_NAME)..."
    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$TMP_DIR/key.pem" \
        -out "$TMP_DIR/cert.pem" \
        -days 3650 \
        -subj "/CN=$CERT_NAME" \
        -addext "basicConstraints=critical,CA:FALSE" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" \
        >/dev/null 2>&1

    P12_PASS="$(uuidgen)"
    if ! openssl pkcs12 -export \
        -inkey "$TMP_DIR/key.pem" \
        -in "$TMP_DIR/cert.pem" \
        -out "$TMP_DIR/cert.p12" \
        -passout "pass:$P12_PASS" >/dev/null 2>&1 \
        || ! security import "$TMP_DIR/cert.p12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign -T /usr/bin/security >/dev/null 2>&1; then
        echo "==> Retrying PKCS#12 export with legacy PBE for macOS Keychain..."
        openssl pkcs12 -export -legacy \
            -inkey "$TMP_DIR/key.pem" \
            -in "$TMP_DIR/cert.pem" \
            -out "$TMP_DIR/cert.p12" \
            -passout "pass:$P12_PASS" >/dev/null 2>&1
        security import "$TMP_DIR/cert.p12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign -T /usr/bin/security
    fi
    echo "==> Imported identity into $KEYCHAIN"
else
    echo "==> Certificate '$CERT_NAME' already exists in $KEYCHAIN"
fi

if [[ "$IMPORT_ONLY" == true ]]; then
    echo "==> Checking imported codesigning identity (trust not yet applied):"
    IMPORTED_IDENTITIES="$(security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
    if has_codesign_identity "$CERT_NAME" "$IMPORTED_IDENTITIES"; then
        grep -F -- "\"$CERT_NAME\"" <<< "$IMPORTED_IDENTITIES" || grep -F -- " $CERT_NAME " <<< "$IMPORTED_IDENTITIES"
    else
        echo "Error: '$CERT_NAME' not found in codesigning identities." >&2
        exit 1
    fi
    exit 0
fi

VALID_IDENTITIES="$(security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
if ! has_codesign_identity "$CERT_NAME" "$VALID_IDENTITIES"; then
    echo "==> Trusting '$CERT_NAME' for Code Signing (macOS may prompt for Touch ID / password)..."
    security find-certificate -c "$CERT_NAME" -p "$KEYCHAIN" > "$TMP_DIR/public.pem"
    security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP_DIR/public.pem"
fi

echo "==> Verified valid codesigning identity:"
VALID_IDENTITIES="$(security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
if has_codesign_identity "$CERT_NAME" "$VALID_IDENTITIES"; then
    grep -F -- "\"$CERT_NAME\"" <<< "$VALID_IDENTITIES" || grep -F -- " $CERT_NAME " <<< "$VALID_IDENTITIES"
else
    echo "Error: '$CERT_NAME' is still not a valid trusted codesigning identity." >&2
    exit 1
fi

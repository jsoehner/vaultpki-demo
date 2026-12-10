#!/usr/bin/env bash
# One-time operator ceremony: initialize a non-exportable ECC P-384 Root CA keypair
# and self-signed Root CA certificate on an external Identiv SmartCard-HSM.
#
# Safety guarantees:
#   - Never formats or wipes the HSM token.
#   - Refuses to overwrite an existing key label on the token.
#   - Private key is generated inside the HSM and never exported.
#   - User PIN is prompted interactively and never written to disk.

set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/hsm/hsm-common.sh
source "${SCRIPT_DIR}/hsm-common.sh"

trap clear_hsm_pin EXIT

KEY_LABEL="${HSM_DEFAULT_KEY_LABEL}"
COMMON_NAME="VaultPKI Demo External HSM Root CA"
ORGANIZATION="VaultPKI Demo"
EXPIRATION_DAYS=3650
KEY_ID=""

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Initialize a new non-exportable ECC P-384 Root CA keypair on an attached Identiv SmartCard-HSM
and export ONLY the public self-signed Root CA certificate to ${HSM_ROOT_DIR}/root-ca.pem.

Options:
  --key-label LABEL       PKCS#11 object label on the HSM (default: ${HSM_DEFAULT_KEY_LABEL})
  --common-name CN        Root CA Common Name (default: "${COMMON_NAME}")
  --organization ORG      Root CA Organization (default: "${ORGANIZATION}")
  --days N                Root CA validity in days (default: ${EXPIRATION_DAYS})
  --key-id HEX            Optional PKCS#11 CKA_ID hex string (auto-generated if omitted)
  -h, --help              Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --key-label) KEY_LABEL="$2"; shift 2 ;;
        --common-name) COMMON_NAME="$2"; shift 2 ;;
        --organization) ORGANIZATION="$2"; shift 2 ;;
        --days) EXPIRATION_DAYS="$2"; shift 2 ;;
        --key-id) KEY_ID="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

require_hsm_tools

PKCS11_LIB="$(resolve_pkcs11_module)"
CERTTOOL_BIN="$(resolve_certtool)"
READER_INFO="$(detect_hsm_reader || true)"
if [ -z "$READER_INFO" ]; then
    echo "Error: No smartcard/HSM detected. Please plug in your Identiv SmartCard-HSM and try again." >&2
    exit 1
fi

TOKEN_LABEL="$(get_hsm_token_field "token label" || echo "${HSM_DEFAULT_TOKEN_LABEL}")"
TOKEN_SERIAL="$(get_hsm_token_field "serial num" || echo "unknown")"

echo "============================================================"
echo "  External HSM Root CA Initialization Ceremony"
echo "============================================================"
echo "  Reader       : ${READER_INFO}"
echo "  Token Label  : ${TOKEN_LABEL}"
echo "  Token Serial : ${TOKEN_SERIAL}"
echo "  Key Label    : ${KEY_LABEL}"
echo "  Algorithm    : ECC P-384 (secp384r1 / SHA384withECDSA)"
echo "  Validity     : ${EXPIRATION_DAYS} days"
echo "============================================================"

# Safety check: refuse to overwrite an existing key label
EXISTING_KEYS="$(list_hsm_public_keys || true)"
if printf '%s\n' "$EXISTING_KEYS" | grep -Fxq "$KEY_LABEL"; then
    echo "Error: Key label '${KEY_LABEL}' already exists on token '${TOKEN_LABEL}'." >&2
    echo "Choose a different --key-label or run sign-intermediate-hsm.sh to reuse the existing key." >&2
    exit 1
fi

if [ -z "$KEY_ID" ]; then
    KEY_ID="$(openssl rand -hex 2)"
fi

prompt_hsm_pin

echo "[1/3] Generating non-exportable ECC P-384 keypair inside SmartCard-HSM..."
pkcs11-tool --module "$PKCS11_LIB" \
    --login --pin "$GNUTLS_PIN" \
    --keypairgen \
    --key-type EC:secp384r1 \
    --id "$KEY_ID" \
    --label "$KEY_LABEL"

mkdir -p "${HSM_ROOT_DIR}"
ROOT_CERT_PATH="${HSM_ROOT_DIR}/root-ca.pem"
PRIVKEY_URI="$(build_pkcs11_uri "$TOKEN_LABEL" "$KEY_LABEL" "private")"

TMPL_FILE="$(mktemp)"
trap 'rm -f "$TMPL_FILE"; clear_hsm_pin' EXIT

cat > "$TMPL_FILE" <<EOF
organization = "${ORGANIZATION}"
cn = "${COMMON_NAME}"
expiration_days = ${EXPIRATION_DAYS}
ca
cert_signing_key
crl_signing_key
EOF

echo "[2/3] Self-signing Root CA certificate directly on the HSM..."
"$CERTTOOL_BIN" --generate-self-signed \
    --provider "$PKCS11_LIB" \
    --load-privkey "$PRIVKEY_URI" \
    --template "$TMPL_FILE" \
    --hash sha384 \
    --outfile "$ROOT_CERT_PATH"

chmod 644 "$ROOT_CERT_PATH"

echo "[3/3] Saving non-secret HSM metadata to ${HSM_METADATA_FILE}..."
cat > "${HSM_METADATA_FILE}" <<EOF
HSM_KEY_LABEL=${KEY_LABEL}
HSM_TOKEN_LABEL=${TOKEN_LABEL}
HSM_TOKEN_SERIAL=${TOKEN_SERIAL}
HSM_PKCS11_URI=${PRIVKEY_URI}
HSM_ROOT_CERT=${ROOT_CERT_PATH}
EOF
chmod 600 "${HSM_METADATA_FILE}"

echo ""
echo "External HSM Root CA initialized successfully!"
echo "  Public Root CA Cert : ${ROOT_CERT_PATH}"
echo "  Metadata File       : ${HSM_METADATA_FILE}"
echo "  Subject             : $(openssl x509 -in "$ROOT_CERT_PATH" -noout -subject)"
echo "  Fingerprint (SHA256): $(openssl x509 -in "$ROOT_CERT_PATH" -noout -fingerprint -sha256)"

#!/usr/bin/env bash
# Interactive operator ceremony: sign Vault's pki_int Intermediate CA CSR using
# the external Identiv SmartCard-HSM Root CA key, then import the signed bundle
# into Vault without Vault ever accessing the Root private key.

set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/hsm/hsm-common.sh
source "${SCRIPT_DIR}/hsm-common.sh"

trap clear_hsm_pin EXIT

CEREMONY_DIR="./certs/ceremony"
CSR_PATH="${CEREMONY_DIR}/intermediate.csr"
TOKEN_FILE="${CEREMONY_DIR}/ceremony-token"
KEY_LABEL=""
TOKEN_LABEL=""
ROOT_CERT=""
EXPIRATION_DAYS=1825
VAULT_CONTAINER="vault-pki-demo"
VAULT_ADDR_IN_CONTAINER="http://127.0.0.1:8200"

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Sign Vault's Intermediate CA CSR using an external Identiv SmartCard-HSM Root CA key
and import the signed chain into Vault's pki_int mount.

Options:
  --key-label LABEL       PKCS#11 private key object label on the HSM
  --token-label LABEL     PKCS#11 token label (default: auto-detected or SmartCard-HSM)
  --root-cert PATH        Path to the public Root CA PEM certificate
  --csr PATH              Path to Vault's Intermediate CSR (default: ${CSR_PATH})
  --days N                Intermediate CA validity in days (default: ${EXPIRATION_DAYS})
  -h, --help              Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --key-label) KEY_LABEL="$2"; shift 2 ;;
        --token-label) TOKEN_LABEL="$2"; shift 2 ;;
        --root-cert) ROOT_CERT="$2"; shift 2 ;;
        --csr) CSR_PATH="$2"; shift 2 ;;
        --days) EXPIRATION_DAYS="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

require_hsm_tools

# Load saved non-secret metadata as defaults if available
load_hsm_metadata || true
KEY_LABEL="${KEY_LABEL:-${HSM_KEY_LABEL:-${HSM_DEFAULT_KEY_LABEL}}}"
ROOT_CERT="${ROOT_CERT:-${HSM_ROOT_CERT:-${HSM_ROOT_DIR}/root-ca.pem}}"

if [ ! -f "$CSR_PATH" ]; then
    echo "Error: Intermediate CSR not found at ${CSR_PATH}." >&2
    echo "Run vault-init in PKI_ROOT_MODE=external-hsm first to generate the CSR." >&2
    exit 1
fi

if [ ! -f "$TOKEN_FILE" ]; then
    echo "Error: Ephemeral ceremony token not found at ${TOKEN_FILE}." >&2
    echo "If Vault is already initialized with an HSM-signed Intermediate CA, use './run_demo.sh --resume' (HSM not required)." >&2
    echo "To sign a fresh Intermediate CA, run './run_demo.sh --reinit-hsm'." >&2
    exit 1
fi

if [ ! -f "$ROOT_CERT" ]; then
    echo "Error: Public Root CA certificate not found at ${ROOT_CERT}." >&2
    echo "Run ./scripts/hsm/init-hsm-root.sh first, or pass --root-cert /path/to/root-ca.pem." >&2
    exit 1
fi

PKCS11_LIB="$(resolve_pkcs11_module)"
CERTTOOL_BIN="$(resolve_certtool)"
READER_INFO="$(detect_hsm_reader || true)"
if [ -z "$READER_INFO" ]; then
    echo "Error: No smartcard/HSM detected. Please plug in your Identiv SmartCard-HSM and try again." >&2
    exit 1
fi

TOKEN_LABEL="${TOKEN_LABEL:-${HSM_TOKEN_LABEL:-$(get_hsm_token_field "token label" || echo "${HSM_DEFAULT_TOKEN_LABEL}")}}"
PRIVKEY_URI="$(build_pkcs11_uri "$TOKEN_LABEL" "$KEY_LABEL" "private")"

echo "============================================================"
echo "  External HSM Intermediate CA Signing Ceremony"
echo "============================================================"
echo "  Reader         : ${READER_INFO}"
echo "  Token Label    : ${TOKEN_LABEL}"
echo "  Root Key Label : ${KEY_LABEL}"
echo "  Root CA Cert   : ${ROOT_CERT}"
echo "  Intermediate   : ${CSR_PATH}"
echo "  CSR Subject    : $(openssl req -in "$CSR_PATH" -noout -subject)"
echo "  Validity       : ${EXPIRATION_DAYS} days (CA:TRUE, pathLen=0)"
echo "============================================================"

prompt_hsm_pin

INTERMEDIATE_CERT="${CEREMONY_DIR}/intermediate.cert.pem"
INTERMEDIATE_BUNDLE="${CEREMONY_DIR}/intermediate-bundle.pem"
TMPL_FILE="$(mktemp)"
trap 'rm -f "$TMPL_FILE"; clear_hsm_pin' EXIT

cat > "$TMPL_FILE" <<EOF
expiration_days = ${EXPIRATION_DAYS}
ca
path_len = 0
cert_signing_key
crl_signing_key
EOF

mkdir -p "${HSM_ROOT_DIR}"
printf '{"hsmOnline":true,"keyLabel":"%s","updatedAt":"%s"}\n' "$KEY_LABEL" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "${HSM_ROOT_DIR}/hsm-status.json"
chmod 644 "${HSM_ROOT_DIR}/hsm-status.json" 2>/dev/null || true

echo "[1/4] Signing Intermediate CA CSR directly on the Identiv HSM..."
"$CERTTOOL_BIN" --generate-certificate \
    --provider "$PKCS11_LIB" \
    --load-request "$CSR_PATH" \
    --load-ca-certificate "$ROOT_CERT" \
    --load-ca-privkey "$PRIVKEY_URI" \
    --template "$TMPL_FILE" \
    --hash sha384 \
    --outfile "$INTERMEDIATE_CERT"

clear_hsm_pin

echo "[2/4] Verifying signed Intermediate CA against External HSM Root CA..."
openssl verify -CAfile "$ROOT_CERT" "$INTERMEDIATE_CERT"

cat "$INTERMEDIATE_CERT" "$ROOT_CERT" > "$INTERMEDIATE_BUNDLE"
chmod 644 "$INTERMEDIATE_CERT" "$INTERMEDIATE_BUNDLE"

echo "[3/4] Importing signed Intermediate CA bundle into Vault (pki_int/)..."
if [ ! -f "$TOKEN_FILE" ]; then
    echo "Error: Ephemeral ceremony token not found at ${TOKEN_FILE}." >&2
    exit 1
fi

# Read the ceremony token inside the vault container (UID 100, owner of the token file)
# so host UID mismatch never causes EACCES and VAULT_TOKEN is never exposed in argv/env.
docker exec -e "VAULT_ADDR=${VAULT_ADDR_IN_CONTAINER}" \
    "$VAULT_CONTAINER" sh -c '
        set -e
        VAULT_TOKEN="$(tr -d "\r\n" < /vault/ceremony/ceremony-token)"
        export VAULT_TOKEN
        vault write pki_int/intermediate/set-signed certificate=@/vault/ceremony/intermediate-bundle.pem
        vault write pki_int/config/urls \
            issuing_certificates="http://vault:8200/v1/pki_int/ca" \
            crl_distribution_points="http://vault:8200/v1/pki_int/crl" \
            ocsp_servers="http://vault:8200/v1/pki_int/ocsp"
        vault write pki_int/roles/web-server \
            allowed_domains="example.com" \
            allow_subdomains=true \
            max_ttl=8760h key_type=ec key_bits=256 \
            require_cn=true allow_ip_sans=true \
            server_flag=true client_flag=false
        vault token revoke -self >/dev/null 2>&1 || true
    '

echo "[4/4] Cleaning up ephemeral ceremony artifacts..."
rm -f "$TOKEN_FILE" "$CSR_PATH"
printf '{"hsmOnline":false,"keyLabel":"%s","updatedAt":"%s"}\n' "$KEY_LABEL" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "${HSM_ROOT_DIR}/hsm-status.json"
chmod 644 "${HSM_ROOT_DIR}/hsm-status.json" 2>/dev/null || true

echo ""
echo "============================================================"
echo "  Signing Ceremony Complete!"
echo "  Vault pki_int/ is now active with your External HSM Root."
echo "  Vault has NO pki/ root mount and NO access to the Root key."
echo ""
echo "  >>> PLEASE PHYSICALLY UNPLUG YOUR IDENTIV HSM NOW <<<"
echo "============================================================"

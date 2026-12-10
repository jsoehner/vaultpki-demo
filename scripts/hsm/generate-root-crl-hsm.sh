#!/usr/bin/env bash
# Optional operator ceremony: issue or renew a signed Root CA CRL directly
# from the external Identiv SmartCard-HSM (180-day default validity).

set -euo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/hsm/hsm-common.sh
source "${SCRIPT_DIR}/hsm-common.sh"

trap clear_hsm_pin EXIT

KEY_LABEL=""
TOKEN_LABEL=""
ROOT_CERT=""
CRL_DAYS=180
OUT_CRL="${HSM_ROOT_DIR}/root-ca.crl"

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Generate or renew a signed Root CA CRL using the external Identiv SmartCard-HSM.

Options:
  --key-label LABEL       PKCS#11 private key object label on the HSM
  --token-label LABEL     PKCS#11 token label (default: auto-detected or SmartCard-HSM)
  --root-cert PATH        Path to the public Root CA PEM certificate
  --days N                CRL validity in days (default: ${CRL_DAYS})
  --out PATH              Output CRL file path (default: ${OUT_CRL})
  -h, --help              Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --key-label) KEY_LABEL="$2"; shift 2 ;;
        --token-label) TOKEN_LABEL="$2"; shift 2 ;;
        --root-cert) ROOT_CERT="$2"; shift 2 ;;
        --days) CRL_DAYS="$2"; shift 2 ;;
        --out) OUT_CRL="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

require_hsm_tools
load_hsm_metadata || true

KEY_LABEL="${KEY_LABEL:-${HSM_KEY_LABEL:-${HSM_DEFAULT_KEY_LABEL}}}"
ROOT_CERT="${ROOT_CERT:-${HSM_ROOT_CERT:-${HSM_ROOT_DIR}/root-ca.pem}}"

if [ ! -f "$ROOT_CERT" ]; then
    echo "Error: Public Root CA certificate not found at ${ROOT_CERT}." >&2
    exit 1
fi

PKCS11_LIB="$(resolve_pkcs11_module)"
CERTTOOL_BIN="$(resolve_certtool)"
if ! detect_hsm_reader >/dev/null 2>&1; then
    echo "Error: No smartcard/HSM detected. Please plug in your Identiv SmartCard-HSM." >&2
    exit 1
fi

TOKEN_LABEL="${TOKEN_LABEL:-${HSM_TOKEN_LABEL:-$(get_hsm_token_field "token label" || echo "${HSM_DEFAULT_TOKEN_LABEL}")}}"
PRIVKEY_URI="$(build_pkcs11_uri "$TOKEN_LABEL" "$KEY_LABEL" "private")"

prompt_hsm_pin

TMPL_FILE="$(mktemp)"
trap 'rm -f "$TMPL_FILE"; clear_hsm_pin' EXIT

cat > "$TMPL_FILE" <<EOF
crl_next_update = ${CRL_DAYS}
crl_number = $(date +%s)
EOF

mkdir -p "$(dirname "$OUT_CRL")"
"$CERTTOOL_BIN" --generate-crl \
    --provider "$PKCS11_LIB" \
    --load-ca-certificate "$ROOT_CERT" \
    --load-ca-privkey "$PRIVKEY_URI" \
    --template "$TMPL_FILE" \
    --hash sha384 \
    --outfile "$OUT_CRL"

chmod 644 "$OUT_CRL"
clear_hsm_pin

echo "Signed Root CA CRL written to ${OUT_CRL} (valid ${CRL_DAYS} days)."
echo ">>> Please unplug your Identiv HSM when finished. <<<"

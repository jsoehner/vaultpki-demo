#!/usr/bin/env bash
set -e

# ANSI Color Codes
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0;37m' # No Color
BOLD='\033[1m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/hsm/hsm-common.sh
if [ -f "${SCRIPT_DIR}/scripts/hsm/hsm-common.sh" ]; then
    source "${SCRIPT_DIR}/scripts/hsm/hsm-common.sh"
fi

MODE_ARG=""
HSM_ACTION=""
NON_INTERACTIVE=false
RESUME_HSM_STATE=false
FORCE_REINIT=false
HSM_KEY_LABEL_ARG=""
HSM_ROOT_CERT_ARG=""

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

HashiCorp Vault PKI Demo Orchestrator (Linux & macOS).

Options:
  --internal                Use Vault's internal Root CA (default for non-HSM users & CI)
  --hsm                     Use an external Identiv SmartCard-HSM Root CA (interactive)
  --hsm-existing            Use an existing Root CA key on the external HSM (signs fresh SubCA)
  --hsm-new                 Initialize a new ECC P-384 Root CA key on the external HSM
  --resume                  Resume existing HSM-signed Intermediate CA (HSM NOT required)
  --reinit-hsm              Wipe Vault state and perform a key-change ceremony (requires HSM)
  --hsm-key-label LABEL     Override PKCS#11 key label on the HSM
  --hsm-root-cert PATH      Override path to public Root CA PEM certificate
  --non-interactive         Skip interactive prompts (defaults to --internal unless --hsm* is set)
  -h, --help                Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --internal) MODE_ARG="internal"; FORCE_REINIT=true; shift ;;
        --hsm) MODE_ARG="external-hsm"; shift ;;
        --hsm-existing) MODE_ARG="external-hsm"; HSM_ACTION="existing"; FORCE_REINIT=true; shift ;;
        --hsm-new) MODE_ARG="external-hsm"; HSM_ACTION="new"; FORCE_REINIT=true; shift ;;
        --resume) MODE_ARG="external-hsm"; RESUME_HSM_STATE=true; shift ;;
        --reinit-hsm) MODE_ARG="external-hsm"; HSM_ACTION="existing"; FORCE_REINIT=true; shift ;;
        --hsm-key-label) HSM_KEY_LABEL_ARG="$2"; shift 2 ;;
        --hsm-root-cert) HSM_ROOT_CERT_ARG="$2"; shift 2 ;;
        --non-interactive) NON_INTERACTIVE=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo -e "${RED}Unknown option: $1${NC}" >&2; usage; exit 1 ;;
    esac
done

echo -e "${BLUE}${BOLD}======================================================${NC}"
echo -e "${BLUE}${BOLD}       HashiCorp Vault PKI Demo Orchestrator          ${NC}"
echo -e "${BLUE}${BOLD}======================================================${NC}"

# Check for docker
if ! command -v docker >/dev/null 2>&1; then
    echo -e "${RED}Error: docker is required but not installed.${NC}" >&2
    exit 1
fi

# Determine compose command
COMPOSE_CMD="docker compose"
if ! docker compose version >/dev/null 2>&1; then
    if command -v docker-compose >/dev/null 2>&1; then
        COMPOSE_CMD="docker-compose"
    else
        echo -e "${RED}Error: docker compose plugin or docker-compose is required but not installed.${NC}" >&2
        exit 1
    fi
fi

# Resolve PKI_ROOT_MODE (internal vs external-hsm)
if [ -n "$MODE_ARG" ]; then
    export PKI_ROOT_MODE="$MODE_ARG"
elif [ -n "${PKI_ROOT_MODE:-}" ]; then
    export PKI_ROOT_MODE
elif [ "$NON_INTERACTIVE" = "true" ] || [ "${CI:-false}" = "true" ] || [ ! -t 0 ]; then
    export PKI_ROOT_MODE="internal"
else
    # Interactive operator prompt: ask about external Root HSM on first run and re-runs
    DETECTED_READER=""
    if command -v detect_hsm_reader >/dev/null 2>&1; then
        DETECTED_READER="$(detect_hsm_reader 2>/dev/null || true)"
    fi
    if [ -n "$DETECTED_READER" ]; then
        echo -e "${GREEN}[HSM Detected] ${DETECTED_READER}${NC}"
    else
        echo -e "${YELLOW}[No External HSM Detected] Internal Vault Root CA will be used by default.${NC}"
    fi

    if [ -f "config/vault-keys.txt" ] && [ -f "${HSM_METADATA_FILE:-./hsm-root/hsm-metadata.env}" ]; then
        load_hsm_metadata || true
        echo ""
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        echo -e "${BLUE}${BOLD}  OPERATIONAL MODE: Existing HSM-Backed Vault Detected                ${NC}"
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        echo -e "  Current Root CA : ${GREEN}External Identiv HSM${NC} (label: ${BOLD}${HSM_KEY_LABEL:-unknown}${NC})"
        echo -e "  Vault Storage   : Persisted Raft (pki_int/ Intermediate CA only; NO Root key)"
        echo -e "  Note            : You do ${BOLD}NOT${NC} need the HSM plugged in for normal Day-2 runs."
        echo ""
        echo -e "  ${YELLOW}${BOLD}=== DAY-1 / KEY-CHANGE CEREMONIES (Destructive Reset) ===${NC}"
        echo -e "  ${YELLOW}${BOLD}1) Key Change / Fresh HSM Re-Initialization${NC}  [HSM Ceremony]"
        echo "     - Action : Wipes Vault Raft state and runs a fresh HSM signing ceremony."
        echo "     - Impact : Replaces Vault's Intermediate CA (pki_int/); next menu lets you"
        echo "                reuse your existing HSM Root CA OR mint a brand-new Root CA."
        echo "     - HSM    : REQUIRED (physical Identiv HSM + User PIN; unplug when done)."
        echo ""
        echo -e "  ${BLUE}${BOLD}2) Reset to Internal Vault Root CA${NC}  [Zero-HSM Mode]"
        echo "     - Action : Wipes Vault state and creates an internal Vault pki/ Root CA."
        echo "     - Impact : Disconnects Vault from the external HSM (leaves ./hsm-root/ and"
        echo "                the physical HSM token completely untouched)."
        echo "     - HSM    : NOT required."
        echo ""
        echo -e "  ${GREEN}${BOLD}=== DAY-2 OPERATIONS (Routine Runs — No HSM Required) ===${NC}"
        echo -e "  ${GREEN}${BOLD}3) Resume Existing HSM-Signed Stack${NC}  [Recommended]"
        echo "     - Action : Unseals Vault and resumes automated leaf certificate rotation."
        echo "     - Impact : Preserves Vault state & current Intermediate CA. No ceremony."
        echo "     - HSM    : NOT required (keep physical HSM unplugged / air-gapped)."
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        printf "Choice [1/2/3] (default: 3): "
        read -r RERUN_CHOICE
        case "$RERUN_CHOICE" in
            1)
                export PKI_ROOT_MODE="external-hsm"
                FORCE_REINIT=true
                ;;
            2)
                export PKI_ROOT_MODE="internal"
                FORCE_REINIT=true
                ;;
            *)
                export PKI_ROOT_MODE="external-hsm"
                RESUME_HSM_STATE=true
                ;;
        esac
    elif [ -f "${HSM_METADATA_FILE:-./hsm-root/hsm-metadata.env}" ]; then
        load_hsm_metadata || true
        echo ""
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        echo -e "${BLUE}${BOLD}  ROOT CA ARCHITECTURE SELECTION                                      ${NC}"
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        echo -e "  Saved HSM Config : External Root HSM metadata found (label: ${BOLD}${HSM_KEY_LABEL:-unknown}${NC})"
        echo "  - No (Default)   : Internal Vault Root CA (zero hardware; ML-DSA-65 / RSA-4096)."
        echo "  - Yes            : External Identiv SmartCard-HSM Root CA (Vault runs pki_int/"
        echo "                     ONLY; requires physical HSM + PIN once, then unplug)."
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        printf "Use an external Root HSM to initialize this demo? [y/N]: "
        read -r USE_HSM_REPLY
        case "$USE_HSM_REPLY" in
            y|Y|yes|YES) export PKI_ROOT_MODE="external-hsm" ;;
            *) export PKI_ROOT_MODE="internal" ;;
        esac
    else
        echo ""
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        echo -e "${BLUE}${BOLD}  ROOT CA ARCHITECTURE SELECTION                                      ${NC}"
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        echo "  - No (Default) : Internal Vault Root CA (zero hardware; ML-DSA-65 / RSA-4096)."
        echo "                   Fastest way to run the demo with no physical HSM required."
        echo "  - Yes          : External Identiv SmartCard-HSM Root CA (offline Root of Trust)."
        echo "                   Vault runs pki_int/ ONLY; requires physical HSM + PIN once,"
        echo "                   then unplug the HSM for repeatable Day-2 runs."
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        printf "Use an external Root HSM (e.g., Identiv SmartCard-HSM) to initialize this demo? [y/N]: "
        read -r USE_HSM_REPLY
        case "$USE_HSM_REPLY" in
            y|Y|yes|YES) export PKI_ROOT_MODE="external-hsm" ;;
            *) export PKI_ROOT_MODE="internal" ;;
        esac
    fi
fi

if [ "$PKI_ROOT_MODE" = "external-hsm" ] && [ "$RESUME_HSM_STATE" = "true" ]; then
    echo -e "${GREEN}Root CA Mode: External Identiv HSM (Resuming existing HSM-signed pki_int/ — HSM NOT required)${NC}"
elif [ "$PKI_ROOT_MODE" = "external-hsm" ]; then
    export VAULT_PERSIST_KEYS="true"
    if [ -z "$HSM_ACTION" ] && [ "$FORCE_REINIT" != "true" ] && [ -f "config/vault-keys.txt" ] && [ -f "${HSM_METADATA_FILE:-./hsm-root/hsm-metadata.env}" ] && [ "$NON_INTERACTIVE" != "true" ] && [ -t 0 ]; then
        load_hsm_metadata || true
        echo ""
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        echo -e "${BLUE}${BOLD}  EXTERNAL HSM MODE: Existing HSM-Backed Vault Detected               ${NC}"
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        echo -e "  Current Root CA : ${GREEN}External Identiv HSM${NC} (label: ${BOLD}${HSM_KEY_LABEL:-unknown}${NC})"
        echo -e "  Vault Storage   : Persisted Raft (pki_int/ Intermediate CA already signed)"
        echo ""
        echo -e "  ${YELLOW}${BOLD}=== DAY-1 / KEY-CHANGE CEREMONIES (Physical HSM + PIN Required) ===${NC}"
        echo -e "  ${YELLOW}${BOLD}1) Rotate Intermediate CA Only${NC}  [Keep Existing HSM Root CA]"
        echo "     - Action : Wipes Vault, generates a new pki_int/ CSR, and signs it with"
        echo "                your EXISTING HSM Root CA key (label: ${HSM_KEY_LABEL:-unknown})."
        echo "     - Impact : Root trust anchor stays unchanged; fresh SubCA issued."
        echo "     - HSM    : REQUIRED (physical Identiv HSM + User PIN; no new HSM key)."
        echo ""
        echo -e "  ${YELLOW}${BOLD}2) Full Root CA + Intermediate CA Rotation${NC}  [New HSM Root Keypair]"
        echo "     - Action : Generates a NEW non-exportable ECC P-384 Root CA keypair on"
        echo "                the HSM (new label), updates ./hsm-root/root-ca.pem, wipes"
        echo "                Vault, and signs a fresh pki_int/ Intermediate CA."
        echo "     - Impact : Brand-new Root trust anchor; existing HSM keys are NEVER wiped."
        echo "     - HSM    : REQUIRED (physical Identiv HSM + User PIN; uses a new key slot)."
        echo ""
        echo -e "  ${GREEN}${BOLD}=== DAY-2 OPERATIONS (Routine Runs — No HSM Required) ===${NC}"
        echo -e "  ${GREEN}${BOLD}3) Resume Existing HSM-Signed Stack${NC}  [Recommended]"
        echo "     - Action : Unseals Vault and resumes automated leaf certificate rotation."
        echo "     - Impact : Preserves Vault state & current Intermediate CA. No ceremony."
        echo "     - HSM    : NOT required (keep physical HSM unplugged / air-gapped)."
        echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
        printf "Choice [1/2/3] (default: 3): "
        read -r HSM_EXISTING_VAULT_CHOICE
        case "$HSM_EXISTING_VAULT_CHOICE" in
            1)
                HSM_ACTION="existing"
                FORCE_REINIT=true
                ;;
            2)
                HSM_ACTION="new"
                FORCE_REINIT=true
                ;;
            *)
                RESUME_HSM_STATE=true
                ;;
        esac
    fi

    if [ "$RESUME_HSM_STATE" = "true" ]; then
        echo -e "${GREEN}Root CA Mode: External Identiv HSM (Resuming existing HSM-signed pki_int/ — HSM NOT required)${NC}"
    else
        FORCE_REINIT=true
        echo -e "${BLUE}Root CA Mode: External Identiv HSM (Vault runs pki_int/ ONLY; unseal state preserved for HSM-unplugged re-runs)${NC}"
        if [ -z "$HSM_ACTION" ] && [ "$NON_INTERACTIVE" != "true" ] && [ -t 0 ]; then
            EXISTING_HSM_KEYS="$(list_hsm_public_keys 2>/dev/null || true)"
            DEFAULT_HSM_CHOICE="1"
            if [ -z "$EXISTING_HSM_KEYS" ] && [ ! -f "${HSM_ROOT_CERT:-./hsm-root/root-ca.pem}" ]; then
                echo -e "${YELLOW}[!] No existing public keys found on the attached HSM and no ./hsm-root/root-ca.pem present.${NC}"
                DEFAULT_HSM_CHOICE="2"
            fi
            echo ""
            echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
            echo -e "${BLUE}${BOLD}  DAY-1 CEREMONY — EXTERNAL HSM ROOT CA: Choose Root Key Source       ${NC}"
            echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
            echo "  Vault will be cleanly initialized with pki_int/ ONLY (no pki/ Root mount)."
            echo "  After this Day-1 ceremony, unplug the HSM for offline Day-2 operation."
            echo ""
            echo -e "  ${GREEN}${BOLD}1) Use an EXISTING Root CA Key & Certificate on the HSM${NC}"
            echo "     - Action : Signs a fresh Vault Intermediate CA (pki_int/) using a Root CA"
            echo "                keypair already on the Identiv HSM + its public PEM cert."
            echo "     - Impact : Keeps your existing Root trust anchor; writes NO new HSM key."
            echo "     - HSM    : REQUIRED (physical Identiv HSM + User PIN for SubCA signing)."
            echo ""
            echo -e "  ${YELLOW}${BOLD}2) Initialize a NEW Root CA Keypair (ECC P-384) on the HSM${NC}"
            echo "     - Action : Generates a new non-exportable ECC P-384 Root key on the HSM,"
            echo "                self-signs ./hsm-root/root-ca.pem, then signs Vault's pki_int/."
            echo "     - Impact : Creates a new Root trust anchor under a new key label (existing"
            echo "                HSM keys are NEVER overwritten or erased)."
            echo "     - HSM    : REQUIRED (physical Identiv HSM + User PIN for Root + SubCA)."
            echo -e "${BLUE}${BOLD}----------------------------------------------------------------------${NC}"
            printf "Choice [1/2] (default: %s): " "$DEFAULT_HSM_CHOICE"
            read -r HSM_CHOICE
            HSM_CHOICE="${HSM_CHOICE:-$DEFAULT_HSM_CHOICE}"
            case "$HSM_CHOICE" in
                2) HSM_ACTION="new" ;;
                *) HSM_ACTION="existing" ;;
            esac
        fi
        HSM_ACTION="${HSM_ACTION:-existing}"

        if [ "$HSM_ACTION" = "new" ]; then
            if [ -z "$HSM_KEY_LABEL_ARG" ] && [ "$NON_INTERACTIVE" != "true" ] && [ -t 0 ]; then
                HSM_EXISTING_LABELS="$(list_hsm_public_keys 2>/dev/null || true)"
                SUGGESTED_LABEL="${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}"
                if [ -n "$HSM_EXISTING_LABELS" ]; then
                    echo "Existing key labels on attached HSM:"
                    printf '%s\n' "$HSM_EXISTING_LABELS" | sed 's/^/  - /'
                    if printf '%s\n' "$HSM_EXISTING_LABELS" | grep -Fxq "$SUGGESTED_LABEL"; then
                        SUFFIX=2
                        while printf '%s\n' "$HSM_EXISTING_LABELS" | grep -Fxq "${SUGGESTED_LABEL}-v${SUFFIX}"; do
                            SUFFIX=$((SUFFIX + 1))
                        done
                        SUGGESTED_LABEL="${SUGGESTED_LABEL}-v${SUFFIX}"
                    fi
                fi
                printf "Enter NEW HSM Root CA key label [%s]: " "$SUGGESTED_LABEL"
                read -r HSM_KEY_LABEL_ARG
                HSM_KEY_LABEL_ARG="${HSM_KEY_LABEL_ARG:-$SUGGESTED_LABEL}"
            fi
            INIT_ARGS=()
            if [ -n "$HSM_KEY_LABEL_ARG" ]; then
                INIT_ARGS+=(--key-label "$HSM_KEY_LABEL_ARG")
            fi
            "${SCRIPT_DIR}/scripts/hsm/init-hsm-root.sh" "${INIT_ARGS[@]}"
        else
            load_hsm_metadata || true
            if [ -z "$HSM_KEY_LABEL_ARG" ] && [ -z "${HSM_KEY_LABEL:-}" ] && [ "$NON_INTERACTIVE" != "true" ] && [ -t 0 ]; then
                echo "Available public key labels on attached HSM:"
                HSM_KEYS_LIST="$(list_hsm_public_keys 2>/dev/null || true)"
                if [ -n "$HSM_KEYS_LIST" ]; then
                    printf '%s\n' "$HSM_KEYS_LIST" | sed 's/^/  - /'
                else
                    echo "  (none found on token)"
                fi
                printf "Enter HSM Root CA key label [%s]: " "${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}"
                read -r HSM_KEY_LABEL_ARG
                HSM_KEY_LABEL_ARG="${HSM_KEY_LABEL_ARG:-${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}}"
            fi
            RESOLVED_ROOT_CERT="${HSM_ROOT_CERT_ARG:-${HSM_ROOT_CERT:-./hsm-root/root-ca.pem}}"
            if [ -z "$HSM_ROOT_CERT_ARG" ] && [ ! -f "$RESOLVED_ROOT_CERT" ] && [ "$NON_INTERACTIVE" != "true" ] && [ -t 0 ]; then
                printf "Enter path to public Root CA PEM certificate [%s]: " "$RESOLVED_ROOT_CERT"
                read -r HSM_ROOT_CERT_ARG
                HSM_ROOT_CERT_ARG="${HSM_ROOT_CERT_ARG:-$RESOLVED_ROOT_CERT}"
                RESOLVED_ROOT_CERT="$HSM_ROOT_CERT_ARG"
            fi
            if [ ! -f "$RESOLVED_ROOT_CERT" ]; then
                echo -e "${RED}Error: Public Root CA certificate not found at ${RESOLVED_ROOT_CERT}.${NC}" >&2
                echo -e "${YELLOW}If this HSM does not have a Root CA yet, re-run with '--hsm-new' (or choose option 2) to initialize one.${NC}" >&2
                echo -e "${YELLOW}Otherwise, pass '--hsm-root-cert /path/to/root-ca.pem' pointing to your existing public Root CA cert.${NC}" >&2
                exit 1
            fi
        fi
    fi
else
    echo -e "${BLUE}Root CA Mode: Internal Vault Root CA (zero-hardware default)${NC}"
fi

# Determine and validate image registry prefix
if [ -z "${REGISTRY_PREFIX:-}" ]; then
    TRUSTED_PREFIX="oss.jsigroup.local:8080/virtual/docker-cache/"
    TRUSTED_IMAGE="${TRUSTED_PREFIX}hashicorp/vault:latest"
    if docker image inspect "$TRUSTED_IMAGE" >/dev/null 2>&1; then
        echo -e "${GREEN}Using locally cached images from trusted registry prefix: ${TRUSTED_PREFIX}${NC}"
        export REGISTRY_PREFIX="$TRUSTED_PREFIX"
    elif docker manifest inspect "$TRUSTED_IMAGE" >/dev/null 2>&1 || docker manifest inspect --insecure "$TRUSTED_IMAGE" >/dev/null 2>&1; then
        echo -e "${GREEN}Verified trusted registry: ${TRUSTED_PREFIX}${NC}"
        export REGISTRY_PREFIX="$TRUSTED_PREFIX"
    else
        echo -e "${YELLOW}[!] Note: Images not pullable from trusted registry '${TRUSTED_PREFIX}'.${NC}"
        echo -e "${YELLOW}    Gracefully falling back to Docker Hub upstream images.${NC}"
        export REGISTRY_PREFIX=""
    fi
fi

echo -e "${YELLOW}Stopping any existing containers and cleaning volumes...${NC}"
$COMPOSE_CMD down -v

# Clean leftover raft storage and ephemeral certs when resetting (always preserving ./hsm-root/)
clean_demo_state() {
    rm -rf data/* certs/* agent/roleid agent/secretid config/vault-keys.txt 2>/dev/null || true
    # If container-owned files (e.g., Vault UID 100 raft dir) remain, clean via container
    if [ -d "data" ] && [ -n "$(ls -A data 2>/dev/null)" ]; then
        docker run --rm -v "$(pwd)/data:/vault/file:z" --entrypoint /bin/sh \
            "${REGISTRY_PREFIX:-}hashicorp/vault:latest" -c 'rm -rf /vault/file/*' 2>/dev/null || true
    fi
}

if [ "$FORCE_REINIT" = "true" ]; then
    clean_demo_state
elif [ ! -f "config/vault-keys.txt" ] && [ -d "data" ]; then
    clean_demo_state
fi
mkdir -p certs/ceremony hsm-root hsm-root/bridge
chmod 777 certs certs/ceremony 2>/dev/null || true
if [ "${VAULT_PERSIST_KEYS:-false}" = "true" ] && [ ! -f "config/vault-keys.txt" ]; then
    touch config/vault-keys.txt
    chmod 666 config/vault-keys.txt 2>/dev/null || true
fi

# Stop any previous host HSM & lifecycle bridge before restarting containers
if [ -f "hsm-root/bridge/hsm-bridge.pid" ]; then
    OLD_BRIDGE_PID="$(cat hsm-root/bridge/hsm-bridge.pid 2>/dev/null || true)"
    if [ -n "$OLD_BRIDGE_PID" ] && kill -0 "$OLD_BRIDGE_PID" 2>/dev/null; then
        kill "$OLD_BRIDGE_PID" 2>/dev/null || true
        sleep 0.5
    fi
    rm -f hsm-root/bridge/hsm-bridge.pid hsm-root/bridge/hsm-bridge.sock
fi
if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 32 > hsm-root/bridge/bridge-token
else
    python3 -c 'import secrets; print(secrets.token_hex(32))' > hsm-root/bridge/bridge-token
fi
chmod 640 hsm-root/bridge/bridge-token 2>/dev/null || true

echo -e "${YELLOW}Spinning up the Vault PKI stack...${NC}"
$COMPOSE_CMD up -d

echo -e "${YELLOW}Waiting for Vault initialization and PKI configuration...${NC}"
MAX_WAIT=30
WAIT_COUNT=0
INIT_SUCCESS=false

while [ $WAIT_COUNT -lt $MAX_WAIT ]; do
    STATUS=$(docker inspect -f '{{.State.Status}}' vault-init 2>/dev/null || echo "not-found")
    
    if [ "$STATUS" = "exited" ]; then
        EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' vault-init)
        if [ "$EXIT_CODE" -eq 0 ]; then
            INIT_SUCCESS=true
            break
        else
            echo -e "${RED}vault-init service failed with exit code $EXIT_CODE${NC}"
            echo -e "${YELLOW}Showing vault-init logs:${NC}"
            docker logs vault-init
            exit 1
        fi
    elif [ "$STATUS" = "not-found" ]; then
        echo -e "${RED}Error: vault-init container not found.${NC}"
        exit 1
    fi
    
    sleep 1
    WAIT_COUNT=$((WAIT_COUNT + 1))
    printf "."
done
echo ""

if [ "$INIT_SUCCESS" = "false" ]; then
    echo -e "${RED}Error: Timeout waiting for vault-init to complete.${NC}"
    exit 1
fi

if [ -f "config/vault-keys.txt" ]; then
    # Group-readable (640) so vault-init (UID 100, GID 1000) can unseal on --resume runs while blocking other users
    chmod 640 config/vault-keys.txt 2>/dev/null || true
fi

if [ "$PKI_ROOT_MODE" = "external-hsm" ] && [ "$RESUME_HSM_STATE" != "true" ] && [ -f "certs/ceremony/intermediate.csr" ] && [ -f "certs/ceremony/ceremony-token" ]; then
    echo -e "${YELLOW}Starting External HSM Intermediate CA Signing Ceremony...${NC}"
    SIGN_ARGS=()
    if [ -n "$HSM_KEY_LABEL_ARG" ]; then
        SIGN_ARGS+=(--key-label "$HSM_KEY_LABEL_ARG")
    fi
    if [ -n "$HSM_ROOT_CERT_ARG" ]; then
        SIGN_ARGS+=(--root-cert "$HSM_ROOT_CERT_ARG")
    fi
    "${SCRIPT_DIR}/scripts/hsm/sign-intermediate-hsm.sh" "${SIGN_ARGS[@]}"

    echo -e "${YELLOW}Restarting vault-agent to issue initial NGINX certificate from HSM-rooted pki_int/...${NC}"
    $COMPOSE_CMD restart vault-agent >/dev/null 2>&1 || true
elif [ "$PKI_ROOT_MODE" = "external-hsm" ] && [ "$RESUME_HSM_STATE" = "true" ]; then
    echo -e "${GREEN}Vault unsealed with existing HSM-signed Intermediate CA (pki_int/). External HSM was NOT needed.${NC}"
fi

echo -e "${GREEN}Initialization complete!${NC}"
if command -v python3 >/dev/null 2>&1 && [ -f "${SCRIPT_DIR}/scripts/hsm/hsm-bridge.py" ]; then
    nohup python3 "${SCRIPT_DIR}/scripts/hsm/hsm-bridge.py" \
        --project-root "${SCRIPT_DIR}" \
        --host auto --port 8085 \
        --url-file "${SCRIPT_DIR}/hsm-root/bridge/bridge-url" \
        --token-file "${SCRIPT_DIR}/hsm-root/bridge/bridge-token" \
        </dev/null > hsm-root/bridge/hsm-bridge.log 2>&1 &
    echo $! > hsm-root/bridge/hsm-bridge.pid
    disown 2>/dev/null || true
    echo -e "${GREEN}Host HSM & Lifecycle Bridge started (live USB token detection + UI control panel active).${NC}"
fi
echo -e "${BLUE}Current container status:${NC}"
docker ps --filter name=vault- --filter name=demo-nginx --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"

echo -e "\n${GREEN}${BOLD}Demo stack is running and healthy!${NC}"
echo -e "${BLUE}Root CA Mode:                      ${NC}${YELLOW}${PKI_ROOT_MODE}${NC}"
echo -e "${BLUE}Access the monitoring dashboard at: ${NC}${YELLOW}http://127.0.0.1:8080${NC}"
echo -e "${BLUE}Access secure NGINX endpoint at:    ${NC}${YELLOW}https://127.0.0.1:8443${NC}"
echo -e "${BLUE}Watch rotation logs with:          ${NC}${YELLOW}./scripts/pki/watch-rotation.sh (or .\\scripts\\pki\\watch-rotation.ps1)${NC}"
echo -e "${BLUE}Check generated certificate with:  ${NC}${YELLOW}./scripts/pki/check-cert.sh (or .\\scripts\\pki\\check-cert.ps1)${NC}"
echo -e "${BLUE}${BOLD}======================================================${NC}"

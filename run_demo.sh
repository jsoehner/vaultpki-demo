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
        echo -e "${GREEN}[Existing HSM-Backed Vault Detected]${NC} Intermediate CA (pki_int/) is already signed by external HSM Root (label: ${HSM_KEY_LABEL:-unknown})."
        echo "You do NOT need the Identiv HSM plugged in to re-run this demo."
        echo "  1) Resume with EXISTING HSM-signed Intermediate CA (HSM NOT required — Day-2 operation)"
        echo "  2) Perform a KEY CHANGE / fresh re-initialization (requires physical Identiv HSM + PIN)"
        echo "  3) Reset to internal Vault Root CA (zero-HSM mode)"
        printf "Choice [1/2/3] (default: 1): "
        read -r RERUN_CHOICE
        case "$RERUN_CHOICE" in
            2)
                export PKI_ROOT_MODE="external-hsm"
                FORCE_REINIT=true
                ;;
            3)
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
        printf "An existing External Root HSM config was found (label: %s).\n" "${HSM_KEY_LABEL:-unknown}"
        printf "Do you have an existing Root HSM you would like to use to initialize this demo? [y/N]: "
        read -r USE_HSM_REPLY
        case "$USE_HSM_REPLY" in
            y|Y|yes|YES) export PKI_ROOT_MODE="external-hsm" ;;
            *) export PKI_ROOT_MODE="internal" ;;
        esac
    else
        printf "Do you have an external Root HSM (e.g., Identiv SmartCard-HSM) you would like to use to initialize this demo? [y/N]: "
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
    echo -e "${BLUE}Root CA Mode: External Identiv HSM (Vault runs pki_int/ ONLY; unseal state preserved for HSM-unplugged re-runs)${NC}"
    if [ -z "$HSM_ACTION" ] && [ "$NON_INTERACTIVE" != "true" ] && [ -t 0 ]; then
        echo "Select External HSM Root CA action:"
        echo "  1) Use an EXISTING Root CA key & certificate on the HSM"
        echo "  2) Initialize a NEW Root CA keypair (ECC P-384) & self-signed cert on the HSM"
        printf "Choice [1/2] (default: 1): "
        read -r HSM_CHOICE
        case "$HSM_CHOICE" in
            2) HSM_ACTION="new" ;;
            *) HSM_ACTION="existing" ;;
        esac
    fi
    HSM_ACTION="${HSM_ACTION:-existing}"

    if [ "$HSM_ACTION" = "new" ]; then
        INIT_ARGS=()
        if [ -n "$HSM_KEY_LABEL_ARG" ]; then
            INIT_ARGS+=(--key-label "$HSM_KEY_LABEL_ARG")
        fi
        "${SCRIPT_DIR}/scripts/hsm/init-hsm-root.sh" "${INIT_ARGS[@]}"
    else
        load_hsm_metadata || true
        if [ -z "$HSM_KEY_LABEL_ARG" ] && [ -z "${HSM_KEY_LABEL:-}" ] && [ -t 0 ]; then
            echo "Available public key labels on attached HSM:"
            list_hsm_public_keys 2>/dev/null | sed 's/^/  - /' || true
            printf "Enter HSM Root CA key label [%s]: " "${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}"
            read -r HSM_KEY_LABEL_ARG
            HSM_KEY_LABEL_ARG="${HSM_KEY_LABEL_ARG:-${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}}"
        fi
        if [ -z "$HSM_ROOT_CERT_ARG" ] && [ ! -f "${HSM_ROOT_CERT:-./hsm-root/root-ca.pem}" ] && [ -t 0 ]; then
            printf "Enter path to public Root CA PEM certificate [./hsm-root/root-ca.pem]: "
            read -r HSM_ROOT_CERT_ARG
            HSM_ROOT_CERT_ARG="${HSM_ROOT_CERT_ARG:-./hsm-root/root-ca.pem}"
        fi
    fi
else
    echo -e "${BLUE}Root CA Mode: Internal Vault Root CA (zero-hardware default)${NC}"
fi

# Determine and validate image registry prefix
if [ -z "${REGISTRY_PREFIX:-}" ]; then
    TRUSTED_PREFIX="oss.jsigroup.local:8080/"
    TRUSTED_IMAGE="${TRUSTED_PREFIX}hashicorp/vault:latest"
    if docker image inspect "$TRUSTED_IMAGE" >/dev/null 2>&1; then
        echo -e "${GREEN}Using locally cached images from trusted registry prefix: ${TRUSTED_PREFIX}${NC}"
        export REGISTRY_PREFIX="$TRUSTED_PREFIX"
    elif docker manifest inspect "$TRUSTED_IMAGE" >/dev/null 2>&1; then
        echo -e "${GREEN}Verified trusted registry: ${TRUSTED_PREFIX}${NC}"
        export REGISTRY_PREFIX="$TRUSTED_PREFIX"
    else
        echo -e "${YELLOW}[!] Note: Images not found on trusted registry 'oss.jsigroup.local:8080'.${NC}"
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
mkdir -p certs/ceremony hsm-root
chmod 777 certs certs/ceremony 2>/dev/null || true
if [ "${VAULT_PERSIST_KEYS:-false}" = "true" ] && [ ! -f "config/vault-keys.txt" ]; then
    touch config/vault-keys.txt
    chmod 666 config/vault-keys.txt 2>/dev/null || true
fi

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
    chmod 600 config/vault-keys.txt 2>/dev/null || true
fi

if [ "$PKI_ROOT_MODE" = "external-hsm" ] && [ "$RESUME_HSM_STATE" != "true" ] && [ -f "certs/ceremony/intermediate.csr" ]; then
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
echo -e "${BLUE}Current container status:${NC}"
docker ps --filter name=vault- --filter name=demo-nginx --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"

echo -e "\n${GREEN}${BOLD}Demo stack is running and healthy!${NC}"
echo -e "${BLUE}Root CA Mode:                      ${NC}${YELLOW}${PKI_ROOT_MODE}${NC}"
echo -e "${BLUE}Access the monitoring dashboard at: ${NC}${YELLOW}http://127.0.0.1:8080${NC}"
echo -e "${BLUE}Access secure NGINX endpoint at:    ${NC}${YELLOW}https://127.0.0.1:8443${NC}"
echo -e "${BLUE}Watch rotation logs with:          ${NC}${YELLOW}./scripts/pki/watch-rotation.sh (or .\\scripts\\pki\\watch-rotation.ps1)${NC}"
echo -e "${BLUE}Check generated certificate with:  ${NC}${YELLOW}./scripts/pki/check-cert.sh (or .\\scripts\\pki\\check-cert.ps1)${NC}"
echo -e "${BLUE}${BOLD}======================================================${NC}"

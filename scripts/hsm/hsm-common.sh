#!/usr/bin/env bash
# Shared PKCS#11 / Identiv SmartCard-HSM helper functions for vaultpki-demo.
# Sourced by scripts/hsm/*.sh and run_demo.sh.

HSM_ROOT_DIR="${HSM_ROOT_DIR:-./hsm-root}"
HSM_METADATA_FILE="${HSM_METADATA_FILE:-${HSM_ROOT_DIR}/hsm-metadata.env}"
HSM_DEFAULT_KEY_LABEL="${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}"
HSM_DEFAULT_TOKEN_LABEL="${HSM_DEFAULT_TOKEN_LABEL:-SmartCard-HSM}"

# Resolve OpenSC PKCS#11 library path across Fedora/RHEL, Debian/Ubuntu, and macOS
resolve_pkcs11_module() {
    if [ -n "${PKCS11_MODULE:-}" ] && [ -r "${PKCS11_MODULE}" ]; then
        printf '%s\n' "${PKCS11_MODULE}"
        return 0
    fi
    local candidate
    for candidate in \
        /usr/lib64/opensc-pkcs11.so \
        /usr/lib64/pkcs11/opensc-pkcs11.so \
        /usr/lib/x86_64-linux-gnu/opensc-pkcs11.so \
        /usr/lib/aarch64-linux-gnu/opensc-pkcs11.so \
        /usr/lib/opensc-pkcs11.so \
        /Library/OpenSC/lib/opensc-pkcs11.so \
        /opt/homebrew/lib/opensc-pkcs11.so \
        /usr/local/lib/opensc-pkcs11.so; do
        if [ -r "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

# Non-fatal check: returns 0 and prints reader summary if a smartcard/HSM is present
detect_hsm_reader() {
    if ! command -v opensc-tool >/dev/null 2>&1; then
        return 1
    fi
    local readers
    readers="$(opensc-tool -l 2>/dev/null | awk 'NR>2 && $2=="Yes" { $1=""; $2=""; sub(/^[ \t]+/, ""); print }')"
    if [ -n "$readers" ]; then
        printf '%s\n' "$readers"
        return 0
    fi
    return 1
}

# Resolve GnuTLS certtool (macOS Homebrew installs it as gnutls-certtool because
# /usr/bin/certtool on macOS is Apple's unrelated Security.framework tool).
resolve_certtool() {
    local bin
    for bin in "${GNUTLS_CERTTOOL:-}" gnutls-certtool certtool; do
        [ -n "$bin" ] || continue
        if command -v "$bin" >/dev/null 2>&1; then
            if "$bin" --version 2>&1 | grep -qi "gnutls"; then
                printf '%s\n' "$bin"
                return 0
            fi
        fi
    done
    return 1
}

# Verify required host CLI tools for external HSM ceremonies
require_hsm_tools() {
    local missing=""
    local tool
    for tool in opensc-tool pkcs11-tool openssl; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            missing="${missing} ${tool}"
        fi
    done
    if ! resolve_certtool >/dev/null 2>&1; then
        missing="${missing} gnutls-certtool(certtool)"
    fi
    if [ -n "$missing" ]; then
        echo "Error: Missing required HSM host tools:${missing}" >&2
        echo "  Fedora/RHEL  : sudo dnf install -y opensc gnutls-utils openssl pcsc-lite" >&2
        echo "  Debian/Ubuntu: sudo apt-get install -y opensc gnutls-bin openssl pcscd" >&2
        echo "  macOS        : brew install opensc gnutls openssl@3" >&2
        return 1
    fi
    if ! resolve_pkcs11_module >/dev/null 2>&1; then
        echo "Error: Could not locate opensc-pkcs11.so. Set PKCS11_MODULE=/path/to/opensc-pkcs11.so." >&2
        return 1
    fi
    return 0
}

# Read token metadata from pkcs11-tool -L (read-only, no PIN required)
get_hsm_token_field() {
    local field="$1"
    local module
    module="$(resolve_pkcs11_module)" || return 1
    pkcs11-tool --module "$module" -L 2>/dev/null \
        | awk -F':' -v key="$field" '$1 ~ key { sub(/^[ \t]+/, "", $2); print $2; exit }'
}

# List existing public key labels on the attached HSM token (read-only)
list_hsm_public_keys() {
    local module
    module="$(resolve_pkcs11_module)" || return 1
    pkcs11-tool --module "$module" -O --type pubkey 2>/dev/null \
        | awk -F':' '/^[ \t]*label:/ { sub(/^[ \t]+/, "", $2); print $2 }'
}

# Build a PKCS#11 URI for a given token label and key object label
build_pkcs11_uri() {
    local token_label="$1"
    local key_label="$2"
    local obj_type="${3:-private}"
    printf 'pkcs11:token=%s;object=%s;type=%s\n' "$token_label" "$key_label" "$obj_type"
}

# Load saved non-secret HSM metadata from ./hsm-root/hsm-metadata.env if present (Bash 3.2 safe)
load_hsm_metadata() {
    if [ -f "${HSM_METADATA_FILE}" ]; then
        local k v
        while IFS='=' read -r k v; do
            v="$(printf '%s' "$v" | tr -d '\r')"
            case "$k" in
                HSM_KEY_LABEL) export HSM_KEY_LABEL="$v" ;;
                HSM_TOKEN_LABEL) export HSM_TOKEN_LABEL="$v" ;;
                HSM_TOKEN_SERIAL) export HSM_TOKEN_SERIAL="$v" ;;
                HSM_PKCS11_URI) export HSM_PKCS11_URI="$v" ;;
                HSM_ROOT_CERT) export HSM_ROOT_CERT="$v" ;;
            esac
        done < "${HSM_METADATA_FILE}"
        return 0
    fi
    return 1
}

# Prompt interactively for SmartCard-HSM User PIN without echoing or persisting
prompt_hsm_pin() {
    if [ -n "${GNUTLS_PIN:-}" ]; then
        return 0
    fi
    if [ ! -t 0 ]; then
        echo "Error: Interactive TTY required to enter SmartCard-HSM PIN (never persist PINs in scripts)." >&2
        return 1
    fi
    local pin=""
    printf "Enter Identiv SmartCard-HSM User PIN: " >&2
    read -r -s pin
    printf "\n" >&2
    if [ -z "$pin" ]; then
        echo "Error: Empty PIN provided." >&2
        return 1
    fi
    export GNUTLS_PIN="$pin"
    unset pin
    return 0
}

clear_hsm_pin() {
    unset GNUTLS_PIN 2>/dev/null || true
}

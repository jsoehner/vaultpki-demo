# ADR-014: Optional External Identiv HSM Root CA (Cross-Platform)

- **Status:** Accepted
- **Date:** 2026-12-10
- **Supersedes:** None (extends [ADR-001](0001-automated-vault-initialization.md) and [ADR-010](0010-cross-platform-powershell-orchestration.md))

## Context

In the baseline `vaultpki-demo` architecture (ADR-001), open-source HashiCorp Vault (`hashicorp/vault:latest`) provisions both the Root CA (`pki/`) and the Intermediate CA (`pki_int/`) inside Vault's Raft storage. Because the Root private key resides inside Vault, any operator or compromised Vault Root Token can silently reissue the Root CA or mint unauthorized Intermediate CAs without physical operator presence.

At the same time, most users exploring `vaultpki-demo` on Linux, macOS, or Windows do not own a physical PKCS#11 Hardware Security Module (such as an Identiv `uTrust Token Flex` / `SmartCard-HSM`). Requiring hardware by default would break zero-friction local demos and automated CI pipelines.

## Decision

1. **Opt-In External HSM Root CA Mode (`PKI_ROOT_MODE=external-hsm`) with Zero-HSM Default (`internal`):**
   - Both `./run_demo.sh` (Linux/macOS, Bash 3.2 compatible) and `.\run_demo.ps1` (Windows PowerShell 5.1+/7+) default to `PKI_ROOT_MODE=internal` in non-interactive/CI contexts or when the operator declines HSM mode.
   - When run interactively, both orchestrators probe for an attached PC/SC smartcard/HSM reader, check for existing non-secret metadata in `./hsm-root/hsm-metadata.env`, and ask on every run whether the operator has an existing Root HSM they would like to use (or wants to initialize a new ECC P-384 Root CA key on the HSM).

2. **Strict Cryptographic Separation (Offline Host Ceremony + Vault OSS `pki_int/` Only):**
   - In `external-hsm` mode, `config/vault-init.sh` **never enables `pki/`** and Vault has **zero access** to `/run/pcscd`, USB devices, or the Root private key.
   - Vault generates an ECC P-384 Intermediate CA CSR (`pki_int/intermediate/generate/internal`) and exports it to `./certs/ceremony/intermediate.csr` along with a short-lived, least-privilege ephemeral ceremony token (`ttl=15m`, `num_uses=5`, scoped strictly to `pki_int/intermediate/set-signed`, `pki_int/config/urls`, and `pki_int/roles/web-server`).
   - Host ceremony scripts (`scripts/hsm/*.sh` on Linux/macOS and `scripts/hsm/*.ps1` on Windows) sign the Intermediate CSR directly on the Identiv SmartCard-HSM using GnuTLS `certtool` (`gnutls-certtool` on macOS Homebrew) + OpenSC PKCS#11 with `CA:TRUE`, `pathLen=0`, and SHA-384 (`secp384r1`), import the signed chain into `pki_int/`, revoke/delete the ephemeral ceremony token, and instruct the operator to physically unplug the HSM.

3. **Repeatable Day-2 Operation Without HSM Present (Two-Phase Lifecycle):**
   - Public Root CA certificates and non-secret metadata (token serial, key label, PKCS#11 URI — never the PIN or private key) are stored in gitignored `./hsm-root/`.
   - During initial `external-hsm` setup, Vault persists its local demo unseal state (`VAULT_PERSIST_KEYS=true` -> `config/vault-keys.txt` + `data/raft`) so that on **subsequent runs**, `./run_demo.sh` / `.\run_demo.ps1` offers to **resume with the existing HSM-signed `pki_int/` Intermediate CA** without plugging in the Identiv HSM (`--resume` / `-Resume`).
   - Vault operates indefinitely off the existing HSM-signed SubCA chain (rotating 1-minute NGINX leaf certs) and **cannot reissue the Root CA or sign a new SubCA** unless the operator explicitly chooses a key-change re-initialization (`--reinit-hsm` / `-ReinitHsm`) with the physical Identiv HSM and PIN.

```mermaid
flowchart LR
  P1["Phase 1: Ceremony\n(Identiv HSM Plugged In + PIN)\nSign Vault pki_int/ SubCA"] --> U["Unplug HSM\n(Offline Root of Trust)"] --> P2["Phase 2: Repeatable Demo Runs\n(HSM Unplugged)\nVault Uses Existing SubCA Only"]
  P2 -. "Key Change Only\n(--reinit-hsm)" .-> P1
```

4. **Why Offline Host Ceremony Instead of Vault Enterprise PKCS#11 Managed Keys:**
   - Native PKCS#11 Managed Keys (`kms_library "pkcs11"`) require a paid HashiCorp Vault Enterprise license and are unavailable in `hashicorp/vault:latest` (OSS).
   - Keeping the HSM mounted into a running Vault server with a stored PIN weakens physical operator-presence guarantees whenever the token remains attached.

## Consequences

- **Positive:** Vault is cryptographically incapable of reissuing the Root CA or signing new Intermediate CAs without physical operator presence (token insertion + interactive PIN entry).
- **Positive:** Works across Linux, macOS, and Windows without requiring Vault Enterprise, and preserves the zero-hardware default for all other users and CI.
- **Trade-off:** External HSM mode uses ECC P-384 / ECDSA (supported by SmartCard-HSM Firmware 4.1) rather than ML-DSA-65; operators must install OpenSC and GnuTLS on the host when opting into HSM mode.

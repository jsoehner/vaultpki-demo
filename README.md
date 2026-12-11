# HashiCorp Vault PKI Demonstration

[![Build Verification](https://img.shields.io/badge/build%20%26%20functional%20verification-2026--11--20%20passing-brightgreen)](docs/BUILD_VERIFICATION.md)

A robust, scalable demonstration of automated **Public Key Infrastructure (PKI)** using **HashiCorp Vault** as a private Certificate Authority (CA) to orchestrate real-time, zero-downtime certificate rotation for local services.

> **Latest Verification (`2026-11-20`):** Verified end-to-end (Docker build, 6-service Vault PKI stack, live certificate rotation, Vitest/Pytest suites, guided browser UI, and `curl` API probes) by **Jeffs' Automated build and deploy agent** — see [`docs/BUILD_VERIFICATION.md`](docs/BUILD_VERIFICATION.md).

![HashiCorp Vault PKI Architecture Overview](docs/images/vaultpki-architecture.jpg)

---

## Quick Start

1. **Run the orchestrator**:
   - **Linux / macOS**:
     ```bash
     ./run_demo.sh              # Interactive (asks if you have an external Root HSM; default: No)
     ./run_demo.sh --internal   # Zero-HSM default (non-interactive / CI)
     ./run_demo.sh --hsm        # External Identiv SmartCard-HSM Root CA ceremony
     ```
   - **Windows (PowerShell)**:
     ```powershell
     .\run_demo.ps1             # Interactive (asks if you have an external Root HSM; default: No)
     .\run_demo.ps1 -Internal   # Zero-HSM default (non-interactive / CI)
     .\run_demo.ps1 -Hsm        # External Identiv SmartCard-HSM Root CA ceremony
     ```
   On launch (and on every subsequent run), the orchestrator asks whether you have an **existing external Root HSM** (such as an Identiv `uTrust Token Flex` / `SmartCard-HSM`) you would like to use. Users without an HSM simply press Enter (`N`) to run the standard internal Vault Root CA demo (ML-DSA-65 with RSA-4096 fallback).

   When **External HSM Mode** is chosen, Vault **never creates a `pki/` Root CA mount** and never touches the Root private key. After the one-time signing ceremony, you **unplug the Identiv HSM** and can re-run the demo over and over (`./run_demo.sh` / `.\run_demo.ps1` -> option `3`, or `--resume` / `-Resume`) using only the existing HSM-signed `pki_int/` Intermediate CA—the physical HSM is **not needed again unless a Root/SubCA key change is required**.

### External HSM Root of Trust Lifecycle (Phase 1 Ceremony vs. Phase 2 HSM-Unplugged Operation)

![External Identiv HSM Root of Trust Lifecycle](docs/images/external-hsm-lifecycle.png)

#### Live Dashboard: Interactive PKI Operations Control Panel & HSM Insertion Detection

| Control Panel (HSM Inserted & All Services Online) | Offline Root CA Key-Change PIN Ceremony Modal |
| :---: | :---: |
| ![Dashboard Control Panel Online](docs/images/dashboard-control-panel-online.png) | ![Offline Root CA Key-Change Modal](docs/images/dashboard-key-change-modal.png) |

| Leaf Rotation Paused / Taken Offline (Greyed-Out Node State) | HSM Offline / Air-Gapped (Day-2 Operation) |
| :---: | :---: |
| ![Dashboard Control Panel Offline Nodes](docs/images/dashboard-control-panel-offline-nodes.png) | ![Dashboard HSM Offline](docs/images/dashboard-hsm-offline.png) |

```mermaid
flowchart TB
  subgraph Phase1["Phase 1: One-Time Initialization or Key Change (Physical HSM Plugged In)"]
    direction LR
    OP["Operator Presence\n(Identiv HSM + PIN)"]
    HSM["Identiv SmartCard-HSM\nNon-Exportable P-384 Root Key"]
    V1["Vault pki_int/ ONLY\n(No pki/ Root Mount)"]
    V1 -- "1. Export intermediate.csr" --> OP
    OP -- "2. Sign SubCA (CA:TRUE, pathLen=0)" --> HSM
    HSM -- "3. Import signed SubCA + Root chain" --> V1
  end

  UNPLUG["Physically UNPLUG & Store Identiv HSM Offline"]

  subgraph Phase2["Phase 2: Repeatable Day-2 Demo Runs (HSM Unplugged / Air-Gapped)"]
    direction LR
    V2["Vault pki_int/ (Persisted Raft)\nHolds ONLY HSM-Signed SubCA"]
    VA["Vault Agent\n(1m Leaf Rotation)"]
    NGX["NGINX + Dashboard\nChain: Leaf -> SubCA -> Offline HSM Root"]
    BLOCK["Cannot Reissue Root CA\nor Mint New SubCA\n(No Root Key in Vault)"]
    V2 --> VA --> NGX
    V2 -. "Blocked without HSM" .-> BLOCK
  end

  Phase1 --> UNPLUG --> Phase2
  Phase2 -. "Only on Key Change (--reinit-hsm / -ReinitHsm)" .-> Phase1
```

2. **Check the Live Dashboard**:
   Open [http://127.0.0.1:8080](http://127.0.0.1:8080) to view the live trust chain and real-time rotation monitoring.
   *Note: Ensure `DASHBOARD_API_KEY` is set in your environment or docker-compose file.*

3. **Watch rotation via CLI**:
   - **Linux / macOS**:
     ```bash
     ./scripts/pki/watch-rotation.sh
     ```
   - **Windows (PowerShell)**:
     ```powershell
     .\scripts\pki\watch-rotation.ps1
     ```

---

## Commands

| Command / Run Tool | Scope | Description |
|--------------------|-------|-------------|
| `./run_demo.sh` / `.\run_demo.ps1` | Orchestration | Starts the stack, prompts for optional External Root HSM vs. internal Root CA, and prints health status |
| `./scripts/hsm/init-hsm-root.sh` / `.\scripts\hsm\Init-HsmRoot.ps1` | External HSM | One-time ceremony to generate a non-exportable ECC P-384 Root CA on an Identiv SmartCard-HSM |
| `./scripts/hsm/sign-intermediate-hsm.sh` / `.\scripts\hsm\Sign-IntermediateHsm.ps1` | External HSM | Interactive ceremony to sign Vault's `pki_int/` Intermediate CSR using the Identiv SmartCard-HSM |
| `./scripts/hsm/generate-root-crl-hsm.sh` / `.\scripts\hsm\Generate-RootCrlHsm.ps1` | External HSM | Issues or renews a 180-day signed Root CA CRL directly from the Identiv SmartCard-HSM |
| `docker-compose up -d` | Docker Stack | Starts all services (Vault, NGINX, Vault Agent, Vault Init, Dashboard, Worker) |
| `docker-compose down` | Docker Stack | Stops and cleans up all active container resources |
| `./scripts/pki/setup-pki.sh` / `.\scripts\pki\setup-pki.ps1` | Shell / PowerShell | Manual wrapper for PKI configuration (fallback/alternative to `vault-init`) |
| `./scripts/pki/watch-rotation.sh` / `.\scripts\pki\watch-rotation.ps1` | Shell / PowerShell | CLI monitor that outputs certificate information on file updates |
| `./scripts/pki/check-cert.sh` / `.\scripts\pki\check-cert.ps1` | Shell / PowerShell | Checks the details of the generated leaf certificate |
| `npm ci` | Local Node.js | Installs development tools and type mappings deterministically |
| `npm run dashboard` | Local Node.js | Launches the monitoring dashboard backend server locally |
| `npm test` | Local Node.js | Runs Vitest unit tests for the dashboard and certificate manager |
| `npm run test:integration` | Local Python | Runs Pytest integration test suite for Vault initialization and worker signals |
| `npm run test:all` | Node.js & Pytest | Executes complete unit and integration test suites across Python and JavaScript |
| `npm run test:e2e` | Local Node.js | Runs automated browser UI tests via Puppeteer (`tests/e2e/dashboard_test.js`) |
| `python3 src/hamming_distance.py` | Python Script | Runs local test cases for the Hamming distance utility |
| `bash scripts/bom/generate_boms.sh` | Shell Script | Generates local CycloneDX/SPDX SBOMs and cbomkit CBOM |
| `bash scripts/bom/test_boms.sh oss` | Shell Script | Verifies SBOM and CBOM schema compliance and test harness |

---

## Architecture & Decisions

```mermaid
flowchart LR
  subgraph Control["1. PKI Control Plane"]
    INIT["vault-init<br/>(Init, Unseal, PQC ML-DSA-65 / RSA Fallback, AppRole)"]
    VAULT["HashiCorp Vault (:8200)<br/>pki/ Root CA -> pki_int/ Intermediate CA"]
    INIT --> VAULT
  end

  subgraph Rotation["2. Zero-Downtime Rotation Plane"]
    AGENT["Vault Agent<br/>(AppRole Auth, Shared PID Namespace)"]
    CERTS[("/certs Volume<br/>test.example.com.crt & .key")]
    NGINX["NGINX HTTPS (:8443)<br/>(Zero-Downtime SIGHUP Reload)"]
    VAULT --> AGENT
    AGENT --> CERTS
    AGENT -- "SIGHUP" --> NGINX
    CERTS --> NGINX
  end

  subgraph Monitor["3. Monitoring & Privilege Separation"]
    DASH["PKI Live Dashboard (:8080)<br/>(Real-Time SSE, X-API-KEY Auth)"]
    WORKER["Isolated Worker<br/>(Watches signal.txt)"]
    CERTS --> DASH
    DASH -- "signal.txt" --> WORKER
    WORKER -. "Trigger Rotation" .-> AGENT
  end
```

The demo environment consists of the following components:
1. **Vault (CA Host)**: Manages Root and Intermediate CAs.
2. **Vault Init**: Automatically provisions and configures engines, roles, policies, and credentials (see [ADR-001](file://docs/decisions/0001-automated-vault-initialization.md)).
3. **Vault Agent**: Securely caches credentials and automatically fetches new certificates when they are near expiration.
4. **NGINX**: Serves secure HTTPS traffic. It reloads certificates with zero-downtime upon receiving a reload signal from the Vault Agent.
5. **PKI Monitor Dashboard**: Exposes SSE stream of rotation events and includes manual triggers (see [ADR-002](file://docs/decisions/0002-real-time-pki-dashboard.md) and [ADR-005](file://docs/decisions/0005-interactive-rotation-and-puppeteer-testing.md)).
6. **Worker Service**: A dedicated, isolated service that handles privileged Docker daemon interactions (e.g., restarting the Vault Agent) based on signals from the Dashboard. This separates the web-facing UI from the Docker socket.
7. **TypeScript Template**: Prepared structure for compiled backend features (see [ADR-003](file://docs/decisions/0003-typescript-and-package-setup.md)).
8. **Hamming Distance Utility**: Standalone Python module for validation logic (see [ADR-004](file://docs/decisions/0004-hamming-distance-python-utility.md)).
9. **Automated UI Test Suite**: Puppeteer-based headless browser tests to verify UI responsiveness and SSE rotation triggers (see [ADR-005](file://docs/decisions/0005-interactive-rotation-and-puppeteer-testing.md)).

For in-depth architectural choices, context, and consequences, see our latest 4 Architecture Decision Records:
- [ADR-015: Interactive PKI Operations Control Panel & Host HSM Hardware Bridge](docs/decisions/0015-interactive-pki-control-panel-and-host-hsm-bridge.md) — Live Identiv SmartCard-HSM insertion detection, Day-2/Day-1 UI controls, offline/online node transitions, and PIN-protected key-change ceremonies via a localhost host bridge.
- [ADR-014: Optional External Identiv HSM Root CA (Cross-Platform)](docs/decisions/0014-optional-external-identiv-hsm-root-ca.md) — Opt-in offline Identiv SmartCard-HSM Root CA ceremony across Linux, macOS, and Windows with Vault OSS limited to `pki_int/`.
- [ADR-013: Application Security Remediation and Defense-in-Depth Hardening](docs/decisions/0013-security-remediation-and-defense-in-depth.md) — Dashboard auth, CSP/XSS hardening, container non-root execution, and script permission controls.
- [ADR-012: Worker Isolation Policy](docs/decisions/0012-worker-isolation-policy.md) — Privilege separation isolating Docker socket operations from the web-facing dashboard.

Browse all 14 architectural decisions in [docs/decisions/README.md](docs/decisions/README.md) and the security evaluation in [docs/security/SECURITY_POSTURE.md](docs/security/SECURITY_POSTURE.md).

---

## Security & Workflows

This project incorporates strict security practices:
1. **AppRole Secret Management**: The Vault Agent automatically destroys its local copy of the SecretID after reading it (`remove_secret_id_file_after_reading = true`).
2. **Network Isolation**: All forwarded ports (Vault on `8200`, NGINX on `8443`) bind to `127.0.0.1` inside `docker-compose.yml` to limit exposure to the local host interface.
3. **Privilege Separation**: The Dashboard is isolated from the Docker daemon. A dedicated Worker service handles container management via a signaling mechanism, preventing host-level command injection from the web UI.
4. **API Authentication**: The Dashboard API requires an `X-API-KEY` header for all sensitive actions (rotation, status, and streams).
5. **Vulnerability Scanning**: A weekly security workflow ([scan.yml](file://.github/workflows/scan.yml)) scans the repository and the built Docker image using Trivy, with all GitHub Action steps pinned to immutable commit SHAs for supply chain security.

## Gotchas & Lessons Learned

- **[Verifying Your SmartCard-HSM PIN & Retry Counter](docs/GOTCHAS.md#verifying-your-smartcard-hsm-pin--retry-counter):** Run `sc-hsm-tool` (read-only) and `pkcs11-tool --login -O` to verify your PIN safely before running the HSM ceremony.
- **[macOS `certtool` vs. Homebrew `gnutls-certtool`](docs/GOTCHAS.md#macos-certtool-vs-homebrew-gnutls-certtool):** Install `brew install opensc gnutls openssl@3`; HSM scripts automatically select `gnutls-certtool` over Apple's `/usr/bin/certtool`.
- **[Windows OpenSC & GnuTLS PKCS#11 Tooling](docs/GOTCHAS.md#windows-opensc--gnutls-pkcs11-tooling):** Install OpenSC (`winget install OpenSCProject.OpenSC`) and GnuTLS `certtool.exe` for `-Hsm` mode; default internal mode needs no extra tools.
- **[Windows CRLF Line Endings in Container Scripts](docs/GOTCHAS.md#windows-crlf-line-endings-in-container-scripts):** Shell scripts mounted into Linux containers require LF line endings (enforced via `.gitattributes`).

See the complete troubleshooting catalog in [docs/GOTCHAS.md](docs/GOTCHAS.md).

---

## 🔐 SBOM, CBOM & PQC Governance

This repository integrates the [`jsoehner/jsi-bom-actions`](https://github.com/jsoehner/jsi-bom-actions) GitHub Action ([`.github/workflows/sbom-cbom.yml`](.github/workflows/sbom-cbom.yml)) for automated Software Bill of Materials (SBOM), Cryptographic Bill of Materials (CBOM), and Post-Quantum Cryptography (PQC) readiness auditing.

- **Latest Audit Report:** [`docs/security/CRYPTOGRAPHIC_AUDIT.md`](docs/security/CRYPTOGRAPHIC_AUDIT.md)
- **Learn More:** [jsoehner/jsi-bom-actions](https://github.com/jsoehner/jsi-bom-actions)

# Security Assessment & Posture Report: vaultpki-demo

**Date**: 2026-12-05  
**Assessment Type**: Full-Scope Architectural, Code-Level, Container, and Supply Chain Security Assessment  
**Auditor**: Antigravity Security Governance & Orchestration  
**Status**: **Hardened & Verified (Internal Audit Ready)**  

---

## 1. Executive Summary

This security assessment evaluated the `vaultpki-demo` repository across its containerized infrastructure, software supply chain provenance, application code, cryptographic mechanisms, CI/CD governance, and operational compliance.

The demonstration stack features an automated HashiCorp Vault PKI engine, Vault Agent template renderer, NGINX SSL reverse proxy, an isolated worker daemon, and a Node.js monitoring dashboard. During the 2026-12-05 deep code-level audit, several drift items and vulnerabilities were identified between documented controls and runtime code—all of which have been remediated and verified via automated tests (see [ADR-013](../decisions/0013-security-remediation-and-defense-in-depth.md)):

1. **Elimination of Hardcoded Credentials & Timing Attacks (CWE-798 / CWE-208)**: Removed static default `DASHBOARD_API_KEY` fallback from `dashboard/server.js` and removed embedded API keys from `dashboard/public/app.js`. Implemented ephemeral random key generation, `crypto.timingSafeEqual` verification, and `HttpOnly; SameSite=Strict` browser session cookies with `X-Requested-With` CSRF protection.
2. **Path Traversal & DOM XSS Hardening (CWE-22 / CWE-79)**: Tightened static file boundary validation (`safeBase + path.sep` with URL decoding and null-byte rejection), replaced `innerHTML` rendering with safe DOM APIs, removed inline `onclick` handlers, and enforced strict HTTP security headers (`Content-Security-Policy: script-src 'self'`, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`).
3. **Worker Signal Integrity (ADR-012)**: Fixed `Date` object reference bug (`mtimeMs`) in `dashboard/worker.js` and enforced strict validation of the static `RESTART` signal payload before calling the Docker socket.
4. **Vault Script Credential Hygiene (CWE-312 / CWE-532 / CWE-94)**: Enforced `umask 077`, suppressed stdout logging and unconditional disk persistence of root tokens/unseal keys in `config/vault-init.sh` and `scripts/pki/setup-pki.sh`, replaced `source` with safe key parsing, restricted AppRole files to `0600`, and cleaned up temporary CSR/certificate files.
5. **Container, NGINX & CI/CD Hardening**: Demoted `dashboard` and `worker` containers to non-root UID/GID `1000:1000`, applied `no-new-privileges:true` across `docker-compose.yml`, pinned `Dockerfile` default base to `alpine:3.21`, hardened NGINX ciphers/headers, standardized CI on `.github/workflows/security-governance.yml` (replacing legacy `security-testing.yml`), and added `.github/CODEOWNERS`.

---

## 2. Software Supply Chain & Trusted Registry Migration

In accordance with enterprise supply chain governance standards (ADR-009), external component retrieval supports the local trusted mirror `oss.jsigroup.local:8080` with graceful upstream fallback for standalone clones:

| Component Layer | Upstream Source | Trusted Mirror Support | Verification File |
|:---|:---|:---|:---|
| **Container: Vault** | `hashicorp/vault:latest` | `${REGISTRY_PREFIX:-}hashicorp/vault:latest` | `docker-compose.yml` |
| **Container: NGINX** | `nginx:latest` | `${REGISTRY_PREFIX:-}nginx:latest` | `docker-compose.yml` |
| **Container: Node/Alpine** | `node:alpine` | `${REGISTRY_PREFIX:-}node:alpine` | `docker-compose.yml` |
| **Dockerfile Base** | `alpine:3.21` | `ARG BASE_IMAGE=alpine:3.21` | `Dockerfile` |
| **CI/CD Actions** | GitHub Actions | 40-char SHA-pinned, 7-day Dependabot cooldown | `.github/workflows/security-governance.yml`, `.github/dependabot.yml` |

---

## 3. STRIDE Threat Model & Attack Surface Analysis

```mermaid
flowchart TD
    User([Dashboard Browser User])
    subgraph DMZ["Untrusted / External Zone"]
        User
    end
    subgraph ContainerHost["Host Machine (Docker Bridge Network)"]
        Dashboard["Dashboard UI / HTTP Server<br/>(127.0.0.1:8080, UID 1000)"]
        Worker["Isolated Worker Service<br/>(signal.txt consumer, UID 1000)"]
        Nginx["NGINX Proxy<br/>(127.0.0.1:8443, TLS 1.2/1.3)"]
        Vault["HashiCorp Vault PKI<br/>(127.0.0.1:8200)"]
        VaultAgent["Vault Agent (UID 1001)"]
    end
    subgraph HostSystem["Host Operating System"]
        DockerSock["/var/run/docker.sock<br/>(Privileged Host Control)"]
    end

    User -->|HTTP + Session Cookie / API Key| Dashboard
    User -->|HTTPS TLS 1.2/1.3 + HSTS| Nginx
    Dashboard -->|RESTART signal file 0600| Worker
    Worker -->|Validated Restart Only| DockerSock
    VaultAgent -->|AppRole Auth 0600| Vault
    VaultAgent -->|Render Certs + SIGHUP| Nginx
```

### STRIDE Assessment Matrix

| Threat Category | Target Component | Identified Threat Vector | Applied Architectural Mitigation | Residual Risk |
|:---|:---|:---|:---|:---|
| **Spoofing** | Dashboard API (`/api/*`) | Hardcoded credentials, timing attacks, unauthenticated SSE stream. | Ephemeral random API key fallback, `crypto.timingSafeEqual`, `HttpOnly; SameSite=Strict` session cookies + `X-Requested-With` CSRF guard, authenticated `/api/stream`. | Low |
| **Tampering** | File System & Signal | Unvalidated signal file triggering restarts; `source` code execution in setup script. | Worker validates rigid `RESTART` token only (`mtimeMs` check); `setup-pki.sh` uses safe `grep`/`cut` parsing. | Negligible |
| **Repudiation** | Vault Operations | Unlogged unseal or rotation actions. | Structured console logging and Vault audit trail readiness. | Low |
| **Information Disclosure** | Vault Credentials & Static Files | Root token/unseal key printed to logs or written to disk; sibling-prefix path traversal. | `umask 077`, log/disk suppression by default (`VAULT_DEMO_PRINT_KEYS` / `VAULT_PERSIST_KEYS` opt-in), `safeBase + path.sep` traversal check, `0600` AppRole files. | Low |
| **Denial of Service** | SSE / HTTP Server / Worker | Unbounded SSE clients or worker `Date` comparison restart loop. | `MAX_SSE_CLIENTS = 50` cap (`429`), FIFO rotation buffer capped at 50, `mtimeMs` comparison. | Low |
| **Elevation of Privilege** | Container Runtime & Docker Socket | Root container execution or privilege escalation. | ADR-012 Worker Isolation, non-root UIDs (`1000:1000` dashboard/worker, `1001:1001` vault-agent/Dockerfile), `no-new-privileges:true`. | Low |

---

## 4. Static Code Analysis (SAST), Dependency Audit & Test Results

### 4.1 Python Codebase (Bandit SAST)
- **Files Audited**: `src/`, `scripts/`, `tests/` (1,301 lines of code)
- **High Severity Issues**: **0**
- **Medium Severity Issues**: **0**
- **Low Severity Issues**: 32 (confined to `assert` statements in tests and standard subprocess invocations)

### 4.2 JavaScript / TypeScript & Dependency Audit
- **NPM Audit (`--audit-level=high`)**: **0 vulnerabilities**
- **Unit & Integration Test Suite (34/34 passing)**:
  - `tests/unit/test_dashboard_backend.test.js`: 2/2 passed
  - `tests/unit/test_dashboard_security.test.js`: 13/13 passed (covers constant-time auth, fail-closed checks, CSRF header enforcement, path traversal + sibling-prefix/null-byte blocking, CSP & security headers, CORS rejection, worker `RESTART` validation)
  - `tests/unit/test_hamming_distance.py` & `test_powershell_scripts.py`: 13/13 passed
  - `tests/integration/test_vault_init.py` & `test_worker_signal.py`: 4/4 passed
  - `tests/integration/test_vault_api.test.js`: 2/2 passed
- **Shell Syntax Validation**: `sh -n config/vault-init.sh`, `bash -n scripts/pki/setup-pki.sh`, `bash -n run_demo.sh` all passed.

### 4.3 CI/CD Governance & Secret Hygiene
- Standardized on `.github/workflows/security-governance.yml` (40-char SHA-pinned Gitleaks, `npm audit`, Trivy container scan, Semgrep SAST).
- `.github/dependabot.yml` enforces `cooldown: default-days: 7` across `github-actions`, `docker`, and `npm`.
- `.github/CODEOWNERS` enforces maintainer review on security-sensitive paths.

---

## 5. Cryptographic Supply Chain & Post-Quantum Assessment

Per [CRYPTOGRAPHIC_AUDIT.md](CRYPTOGRAPHIC_AUDIT.md):
- **Post-Quantum Signatures**: Root and Intermediate CA initialization in `config/vault-init.sh` attempts NIST FIPS 204 **ML-DSA-65** with graceful fallback to RSA-4096.
- **Transport Security**: NGINX enforces `TLSv1.2` / `TLSv1.3`, `ssl_prefer_server_ciphers on`, AEAD cipher suites, `ssl_session_tickets off`, and HSTS (`max-age=31536000; includeSubDomains`).
- **Certificate Lifecycle**: Vault Agent auto-renews short-lived X.509 leaf certificates with zero-downtime NGINX `SIGHUP` reloads.

---

## 6. Compliance Alignment

| Framework | Control Ref | Requirement Description | Compliance Status | Implementation Evidence |
|:---|:---|:---|:---|:---|
| **SOC 2 Type II** | CC6.1 / CC6.3 | Logical boundary access control and least privilege | **Compliant** | ADR-012 Worker Isolation, non-root containers (`1000`/`1001`), `no-new-privileges`, constant-time API/session auth. |
| **SOC 2 Type II** | CC6.6 | Protection of data at rest & credential handling | **Compliant** | `umask 077`, credential log/disk suppression, `0600` AppRole files. |
| **PCI-DSS v4.0** | Req 2.2 / 6.2 / 7.1 | Removal of default credentials, secure coding, least privilege | **Compliant** | Zero hardcoded credentials, strict CSP/XSS defenses, worker isolation. |
| **OWASP Top 10** | A01 / A03 / A05 / A07 | Access control, XSS, security misconfiguration, auth | **Compliant** | Verified by `tests/unit/test_dashboard_security.test.js` and CI SAST gates. |

---

## 7. Operational Recommendations

1. **Production Secret Injection**: Provide `DASHBOARD_API_KEY` and `UNSEAL_KEY` via an external secrets manager rather than `.env` files.
2. **Production Vault TLS**: Enable TLS on the Vault TCP listener (`tls_disable = "false"`) when deploying beyond local demonstration environments.
3. **Centralized Audit Logging**: Forward container stdout/stderr streams and Vault audit logs to a centralized SIEM.

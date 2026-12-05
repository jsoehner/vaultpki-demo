# ADR-013: Application Security Remediation and Defense-in-Depth Hardening

## Status
Accepted

## Date
2026-12-05

## Context
A comprehensive security assessment on 2026-12-05 identified discrepancies between documented controls (ADR-009, ADR-012, `SECURITY_POSTURE.md`) and runtime implementation across the dashboard server, frontend UI, worker daemon, Vault initialization scripts, NGINX proxy, container definitions, and CI/CD workflows:

1. **Hardcoded Credentials & Timing Side-Channel (CWE-798 / CWE-208)**: `dashboard/server.js` fell back to a static default secret (`default_secret_key_change_me`) with non-constant-time comparison and fail-open logic, while `dashboard/public/app.js` embedded the same hardcoded secret in browser JavaScript.
2. **Path Traversal Sibling-Prefix Bypass (CWE-22)**: `dashboard/server.js` validated static paths with `filePath.startsWith(safeBase)` without a trailing path separator or URL decoding/null-byte validation.
3. **DOM XSS & Missing Security Headers (CWE-79 / OWASP A05)**: `dashboard/public/app.js` rendered rotation history via `innerHTML`, `index.html` relied on inline `onclick` handlers, and HTTP responses lacked CSP, `X-Frame-Options`, `X-Content-Type-Options`, and `Referrer-Policy`.
4. **Unvalidated Worker Signal & Restart Loop (CWE-20)**: `dashboard/worker.js` compared `Date` objects by reference (`curr.mtime !== prev.mtime`) and never validated that `signal.txt` contained the rigid `RESTART` token.
5. **Credential Exposure in Initialization Scripts (CWE-312 / CWE-532 / CWE-94)**: `config/vault-init.sh` printed unseal keys and root tokens to stdout logs and persisted `vault-keys.txt` unconditionally, while `scripts/pki/setup-pki.sh` used `source` on `vault-keys.txt` and wrote AppRole credentials without `chmod 600`.
6. **Container, NGINX & CI/CD Governance Gaps**: `dashboard` and `worker` containers ran as root without `no-new-privileges:true`, `Dockerfile` defaulted to unpinned `alpine:latest`, NGINX lacked HSTS/security headers, and CI still used legacy `security-testing.yml` without `.github/CODEOWNERS`.

## Threat Context (STRIDE & CIA Impact)
- **Spoofing / Elevation of Privilege**: Eliminated static default credentials and enforced constant-time verification plus `HttpOnly; SameSite=Strict` browser session cookies with `X-Requested-With` CSRF validation.
- **Tampering**: Enforced strict `RESTART` payload validation in `dashboard/worker.js` and replaced `source` with safe key-value parsing in `scripts/pki/setup-pki.sh`.
- **Information Disclosure**: Suppressed Vault root credential logging/persistence by default (`umask 077`), authenticated `/api/stream` (SSE), and closed sibling-directory path traversal.
- **Denial of Service**: Capped concurrent SSE connections (`MAX_SSE_CLIENTS = 50`) and eliminated the worker `Date` reference restart loop.
- **CIA Triad Impact**: High positive impact on Confidentiality and Integrity; preserves Availability with zero breaking changes to local demo workflows.

## Decision
1. **Authentication & Session Security (`dashboard/server.js`, `dashboard/public/app.js`, `dashboard/public/index.html`)**:
   - Generate a cryptographically random 32-byte ephemeral `API_KEY` when `DASHBOARD_API_KEY` is unset; never use static defaults.
   - Use `crypto.timingSafeEqual` for all credential comparisons and fail closed.
   - Issue a per-process `HttpOnly; SameSite=Strict` session cookie when serving `/` so browser clients authenticate without embedded secrets; require `X-Requested-With: VaultPKI-Dashboard` on cookie-authenticated `POST /api/rotate`.
   - Authenticate `/api/stream` (SSE) and enforce a maximum of 50 concurrent SSE clients.
   - Remove inline `onclick` handlers and `innerHTML` usage; enforce strict HTTP security headers including `Content-Security-Policy: script-src 'self'`.
2. **Static File Boundary (`dashboard/server.js`)**:
   - Decode URL pathnames, reject null bytes, and verify `filePath === safeBase || filePath.startsWith(safeBase + path.sep)`.
3. **Worker Signal Validation (`dashboard/worker.js`)**:
   - Compare `curr.mtimeMs !== prev.mtimeMs`, read and strictly validate `content.trim() === 'RESTART'`, and clear invalid/processed payloads with `0600` permissions.
4. **Vault Script Credential Hygiene (`config/vault-init.sh`, `scripts/pki/setup-pki.sh`)**:
   - Enforce `umask 077`, suppress stdout printing and disk persistence of unseal keys/root tokens unless explicitly opted in (`VAULT_DEMO_PRINT_KEYS=true`, `VAULT_PERSIST_KEYS=true`), `chmod 600` AppRole credential files, replace `source` with safe `grep`/`cut` parsing, and remove temporary CSR/cert artifacts.
5. **Infrastructure & CI/CD Governance (`config/nginx.conf`, `docker-compose.yml`, `Dockerfile`, `.github/`)**:
   - Harden NGINX with `server_tokens off`, `ssl_prefer_server_ciphers on`, AEAD cipher suites, and HSTS/security headers.
   - Run `dashboard` and `worker` containers as non-root UID/GID `1000:1000`, add `no-new-privileges:true` across services, and pin `Dockerfile` default base to `alpine:3.21`.
   - Standardize security CI on `.github/workflows/security-governance.yml` (decommissioning `security-testing.yml`) with SHA-pinned actions and `npm audit`, and add `.github/CODEOWNERS`.

## Compliance Traceability
- **OWASP Top 10 (2021)**: A01 (Broken Access Control), A02 (Cryptographic Failures), A03 (Injection / XSS), A05 (Security Misconfiguration), A07 (Identification & Authentication Failures).
- **SOC 2 Type II**: CC6.1, CC6.3, CC6.6, CC7.1.
- **PCI-DSS v4.0**: Req 2.2, Req 6.2, Req 7.1.

## Residual Risk & Consequences
- **Positive**: Eliminates all identified High/Medium application and script vulnerabilities, brings implementation into full alignment with ADR-009 and ADR-012, and adds 13 dedicated security unit tests.
- **Residual Risk**: Local demo Vault listener remains HTTP inside the Docker bridge network (`tls_disable = "true"`) for demonstration simplicity; production deployments must enable Vault listener TLS and inject `DASHBOARD_API_KEY` via an external secrets manager.
- **Operational Note**: Because `vault-init.sh` no longer writes `config/vault-keys.txt` by default, operators who want to unseal across container restarts should set `UNSEAL_KEY` in the environment or explicitly opt in with `VAULT_PERSIST_KEYS=true`.

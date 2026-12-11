# ADR-015: Interactive PKI Operations Control Panel & Host HSM Hardware Bridge

- **Status**: Accepted
- **Date**: 2026-12-11
- **Deciders**: Security Architecture & Platform Engineering
- **Extends**: [ADR-002](0002-real-time-pki-dashboard.md), [ADR-012](0012-worker-isolation-policy.md), [ADR-013](0013-security-remediation-and-defense-in-depth.md), [ADR-014](0014-optional-external-identiv-hsm-root-ca.md)

---

## 1. Context

The monitoring dashboard (`http://127.0.0.1:8080`) previously displayed read-only trust-chain telemetry and a single `Force Instant Rotation` button. Operators had to drop back to the CLI (`./run_demo.sh`) to:

1. Detect whether a physical Identiv SmartCard-HSM token was inserted or unplugged.
2. Start or stop the leaf rotation demo (`vault-agent` + `demo-nginx`) and Vault Intermediate CA (`pki_int/`) independently.
3. Perform an offline Root CA / Intermediate CA key-change ceremony (enter PIN, mint a new ECC P-384 Root CA or rotate `pki_int/`, re-sign with the offline HSM, and restart NGINX leaf rotation).

At the same time, [ADR-012](0012-worker-isolation-policy.md) and [ADR-013](0013-security-remediation-and-defense-in-depth.md) forbid mounting the Docker socket or host USB/PC/SC hardware directly into the web-facing `vault-pki-dashboard` container.

---

## 2. Decision

1. **Host HSM & Lifecycle Bridge Daemon (`scripts/hsm/hsm-bridge.py`)**:
   - Run a zero-dependency Python 3 stdlib daemon on the host alongside `run_demo.sh`, bound strictly to the private Docker Compose bridge gateway IP (`http://172.18.0.1:8085`, unreachable from LAN/WAN) and protected by a per-session 256-bit `X-Bridge-Token` (`hsm-root/bridge/bridge-token`, mode `0640`).
   - Poll SmartCard-HSM readers read-only every 2 seconds (**0 PIN attempts consumed**) via `opensc-tool`, `pkcs11-tool`, and `sc-hsm-tool`, atomically updating `./hsm-root/hsm-status.json` on physical token insertion or removal.
   - Expose strictly allowlisted actions (`resume-hsm`, `stop-leaf`, `start-leaf`, `rotate-leaf`, `stop-intermediate`, `start-intermediate`, `hsm-key-change`) with a single-flight concurrency lock (`HTTP 409` on overlapping jobs).
   - During `hsm-key-change`, pass the operator's User PIN **exclusively in child-process memory (`GNUTLS_PIN`)**, clear it immediately after signing, and never log or write it to disk.
2. **Dashboard Backend Proxy & Live SSE Status (`dashboard/server.js`)**:
   - Keep `vault-pki-dashboard` unprivileged (`user: 1000:1000`, `no-new-privileges:true`, no Docker socket, no USB access).
   - Add authenticated, CSRF-protected (`X-Requested-With: VaultPKI-Dashboard` + `HttpOnly; SameSite=Strict` session cookie or `X-API-KEY`) `GET /api/control/state` and `POST /api/control/action` endpoints, plus real-time SSE `hsm-status` broadcasts when `hsm-status.json` changes.
3. **Interactive Control Panel UI & Dynamic Responsive Layout (`dashboard/public/`)**:
   - Add a **PKI Operations & Offline HSM Control Panel** with live status indicators, Day-2 lifecycle buttons, a Day-1 **Change Offline Root / SubCA Key (PIN)** button that automatically unlocks and glows green on physical HSM insertion, a masked PIN ceremony modal with auto-suggested non-colliding key labels (`-v2`, `-v3`), and a live Operation Console.
   - Add live `ONLINE` / `OFFLINE` pill badges and greyed-out vs. bold-border visual transitions to the **Intermediate CA** and **Leaf Certificate (NGINX)** trust-chain cards so operators visually see services taken offline and brought back online during key rotation.
   - Add viewport-aware `applyResponsiveLayout()` sizing on page load/reload and window resize (`3` $\rightarrow$ `2` $\rightarrow$ `1` columns, dynamic scroll heights, and compact density mode).
4. **Cross-Platform CLI Hardening (`run_demo.sh`, `run_demo.ps1`, `sign-intermediate-hsm.sh`, `vault-init.sh`)**:
   - Group interactive CLI menus explicitly into **Day-1 / Key-Change Ceremonies** (starting at option `1`) and **Day-2 Operations** (`3) Resume` as safe default).
   - Fail fast on missing `root-ca.pem` and `ceremony-token` before Docker teardown or PIN entry; read `ceremony-token` inside `vault-pki-demo` (eliminating Linux UID `100`/`1000` `EACCES` and argv token exposure); set `config/vault-keys.txt` to `0640` for seamless `--resume` unsealing; target `oss.jsigroup.local:8080/virtual/docker-cache/` with `library/` official image names and graceful Docker Hub fallback.

---

## 3. Consequences

- **Positive**:
  - Operators can run the full Day-2 and Day-1 offline HSM key-change lifecycle directly from the browser UI with live USB token insertion/removal feedback and visual offline/online trust-chain transitions.
  - Strict privilege separation (`ADR-012`) and PIN hygiene (`ADR-014`) are preserved end-to-end.
- **Trade-offs**:
  - Live hardware detection and lifecycle buttons require `hsm-bridge.py` on the host (automatically started by `./run_demo.sh`); when the bridge is absent (e.g., standalone container or CI), the UI gracefully degrades to read-only monitoring.

# Gotchas & Lessons Learned

Full catalog of operational gotchas encountered across Linux, macOS, Windows, and GitHub Actions for `vaultpki-demo`.

### Verifying Your SmartCard-HSM PIN & Retry Counter
Before running the External HSM signing ceremony, you can safely check your token's remaining PIN retries **without consuming an attempt** and verify your User PIN interactively (never pass `--pin` on the command line where it is saved to shell history):

1. **Check PIN retry counter (read-only, 0 attempts used):**
   ```bash
   sc-hsm-tool
   ```
   Look for `User PIN tries left : 3` and `SO-PIN tries left : 15`.

2. **Verify your User PIN interactively (read-only login):**
   - **Linux:**
     ```bash
     pkcs11-tool --module /usr/lib64/opensc-pkcs11.so --login -O
     ```
   - **macOS:**
     ```bash
     pkcs11-tool --module /Library/OpenSC/lib/opensc-pkcs11.so --login -O
     ```
   - **Windows (PowerShell):**
     ```powershell
     & "C:\Program Files\OpenSC Project\OpenSC\tools\pkcs11-tool.exe" --module "C:\Program Files\OpenSC Project\OpenSC\pkcs11\opensc-pkcs11.dll" --login -O
     ```
   - A successful login lists token objects (e.g., `Profile object ...`) and resets `User PIN tries left` to `3`. Note that SmartCard-HSM tokens may print `WARNING: user PIN count low` before prompting because the default max retry count is `3`.
   - If the User PIN becomes locked (`0` tries left) and `User PIN reset with SO-PIN enabled` is set, unblock it with your SO-PIN:
     ```bash
     pkcs11-tool --module /usr/lib64/opensc-pkcs11.so --login --login-type so --init-pin
     ```

### macOS `certtool` vs. Homebrew `gnutls-certtool`
On macOS, `/usr/bin/certtool` is Apple's unrelated Security.framework tool—not GnuTLS. Homebrew installs GnuTLS's tool as `gnutls-certtool` (`brew install opensc gnutls openssl@3`). All `scripts/hsm/*.sh` scripts automatically prefer `gnutls-certtool` and verify `GnuTLS` in `--version` output before signing.

### Windows OpenSC & GnuTLS PKCS#11 Tooling
On Windows, install OpenSC (`winget install OpenSCProject.OpenSC`) for `opensc-tool.exe`, `pkcs11-tool.exe`, and `opensc-pkcs11.dll`, plus GnuTLS `certtool.exe` (e.g., via MSYS2 `pacman -S mingw-w64-ucrt-x86_64-gnutls`) when opting into `-Hsm` mode. Users without an HSM can run `.\run_demo.ps1` in default internal mode with zero extra host tools.

### Windows CRLF Line Endings in Container Scripts
When cloning or checking out files on Windows, Git may convert line endings to CRLF (`\r\n`). When shell scripts such as `config/vault-init.sh` are mounted into Linux containers, `/bin/sh` interprets the carriage return as part of command flags, leading to `set: line 2: illegal option -`. The repository enforces LF line endings for all shell scripts via `.gitattributes` (`*.sh text eol=lf`).

### Docker Build Context Permissions
If a CI workflow or local build runs `docker build .` while Vault is running, Docker attempts to copy `data/` (including root-owned `data/raft`) into the build context and fails with `permission denied`. Keep `data/`, `certs/`, `hsm-root/`, and `agent/` excluded in `.dockerignore`.

### Trusted Registry Image Resolution & Fallback
If the internal trusted registry (`oss.jsigroup.local:8080`) does not host the required container images or is unavailable, `docker-compose.yml` uses `${REGISTRY_PREFIX:-}` to enable fallback. Both `run_demo.ps1` and `run_demo.sh` probe registry availability and gracefully fall back to official upstream Docker Hub images (`hashicorp/vault:latest`, `nginx:latest`, `node:alpine`).

### GitHub Actions Node 20 Deprecation
When a GitHub Action runner warns about Node 20 deprecation, bump major versions of affected third-party actions (e.g., `actions/checkout@v7`, `docker/build-push-action@v7`) rather than only updating `setup-node`.

### Gitleaks Action Quirks
When upgrading `gitleaks/gitleaks-action` to `v3`, remove `with: args: ...` blocks—strict input validation rejects `args` because `detect` runs automatically.

### QEMU Cache Locking in Actions
Warnings like `Unable to reserve cache with key ... another job may be creating this cache` come from concurrent push/PR jobs saving the same QEMU cache and are benign.

### Setup-Trivy Action Resolution Errors
Pin `aquasecurity/trivy-action` to a release `>= v0.35.0` (SHA-pinned) to avoid deleted legacy `setup-trivy` tags.

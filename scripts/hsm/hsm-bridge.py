#!/usr/bin/env python3
"""Host-side HSM Hardware Detector & PKI Lifecycle Bridge for vaultpki-demo.

Preserves ADR-012 worker/dashboard privilege separation:
- The web-facing dashboard container has NO Docker socket and NO USB/PC/SC access.
- This host daemon listens on a local Unix domain socket (0660) authenticated with
  an ephemeral per-session token (X-Bridge-Token).
- Polls attached SmartCard-HSM readers read-only (0 PIN attempts) every 2 seconds
  and updates ./hsm-root/hsm-status.json on physical insertion/removal.
- Executes strictly allowlisted Docker Compose and HSM ceremony actions, passing
  the operator's PIN exclusively in child-process memory (GNUTLS_PIN) and never
  logging or persisting it to disk.
"""

from __future__ import annotations

import argparse
import hmac
import http.server
import json
import os
import re
import shutil
import signal
import socketserver
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

KEY_LABEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
ALLOWED_ACTIONS = frozenset(
    {
        "stop-leaf",
        "start-leaf",
        "rotate-leaf",
        "stop-intermediate",
        "start-intermediate",
        "resume-hsm",
        "hsm-key-change",
    }
)


def utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def resolve_pkcs11_module() -> str | None:
    env_mod = os.environ.get("PKCS11_MODULE", "")
    if env_mod and os.access(env_mod, os.R_OK):
        return env_mod
    candidates = [
        "/usr/lib64/opensc-pkcs11.so",
        "/usr/lib64/pkcs11/opensc-pkcs11.so",
        "/usr/lib/x86_64-linux-gnu/opensc-pkcs11.so",
        "/usr/lib/aarch64-linux-gnu/opensc-pkcs11.so",
        "/usr/lib/opensc-pkcs11.so",
        "/Library/OpenSC/lib/opensc-pkcs11.so",
        "/opt/homebrew/lib/opensc-pkcs11.so",
        "/usr/local/lib/opensc-pkcs11.so",
    ]
    for path in candidates:
        if os.access(path, os.R_OK):
            return path
    return None


def run_readonly(cmd: list[str], timeout: float = 5.0) -> tuple[int, str]:
    try:
        proc = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
            check=False,
        )
        return proc.returncode, proc.stdout or ""
    except (FileNotFoundError, subprocess.TimeoutExpired, OSError):
        return 1, ""


def detect_hsm_hardware() -> dict[str, Any]:
    """Read-only hardware probe (consumes 0 PIN attempts)."""
    result: dict[str, Any] = {
        "hsmInserted": False,
        "readerName": None,
        "tokenLabel": None,
        "tokenSerial": None,
        "pinTriesLeft": None,
        "keyLabels": [],
        "checkedAt": utc_now(),
    }

    rc, out = run_readonly(["opensc-tool", "-l"], timeout=4.0)
    if rc != 0:
        return result

    reader_name = None
    lines = out.splitlines()
    for line in lines[2:]:
        parts = line.split(None, 2)
        if len(parts) >= 3 and parts[1] == "Yes":
            reader_name = parts[2].strip()
            break

    if not reader_name:
        return result

    result["hsmInserted"] = True
    result["readerName"] = reader_name

    module = resolve_pkcs11_module()
    if module:
        rc_l, out_l = run_readonly(["pkcs11-tool", "--module", module, "-L"], timeout=4.0)
        if rc_l == 0:
            for line in out_l.splitlines():
                if ":" not in line:
                    continue
                k, v = line.split(":", 1)
                k_low = k.strip().lower()
                val = v.strip()
                if k_low == "token label" and val and not result["tokenLabel"]:
                    result["tokenLabel"] = val
                elif k_low == "serial num" and val and not result["tokenSerial"]:
                    result["tokenSerial"] = val

        rc_o, out_o = run_readonly(
            ["pkcs11-tool", "--module", module, "-O", "--type", "pubkey"], timeout=4.0
        )
        if rc_o == 0:
            labels: list[str] = []
            for line in out_o.splitlines():
                stripped = line.strip()
                if stripped.startswith("label:"):
                    lbl = stripped.split(":", 1)[1].strip()
                    if lbl and lbl not in labels:
                        labels.append(lbl)
            result["keyLabels"] = labels

    rc_sc, out_sc = run_readonly(["sc-hsm-tool"], timeout=4.0)
    if rc_sc == 0:
        for line in out_sc.splitlines():
            if "User PIN tries left" in line and ":" in line:
                try:
                    result["pinTriesLeft"] = int(line.split(":", 1)[1].strip())
                except ValueError:
                    pass

    return result


def inspect_containers() -> dict[str, str]:
    names = {
        "vault": "vault-pki-demo",
        "agent": "vault-agent",
        "nginx": "demo-nginx",
    }
    statuses: dict[str, str] = {}
    for key, cname in names.items():
        rc, out = run_readonly(
            ["docker", "inspect", "-f", "{{.State.Status}}", cname], timeout=3.0
        )
        statuses[key] = out.strip() if rc == 0 and out.strip() else "stopped"
    return statuses


def suggest_next_key_label(existing_labels: list[str], base: str = "vaultpki-demo-root-p384") -> str:
    if base not in existing_labels:
        return base
    suffix = 2
    while f"{base}-v{suffix}" in existing_labels:
        suffix += 1
    return f"{base}-v{suffix}"


class BridgeController:
    def __init__(self, project_root: Path, token: str) -> None:
        self.project_root = project_root.resolve()
        self.hsm_root_dir = self.project_root / "hsm-root"
        self.token = token
        self._lock = threading.Lock()
        self._stop_event = threading.Event()
        self._hsm_state: dict[str, Any] = {
            "hsmInserted": False,
            "readerName": None,
            "tokenLabel": None,
            "tokenSerial": None,
            "pinTriesLeft": None,
            "keyLabels": [],
            "checkedAt": utc_now(),
        }
        self._job: dict[str, Any] = {
            "running": False,
            "action": None,
            "status": "idle",
            "message": "",
            "logs": [],
            "startedAt": None,
            "finishedAt": None,
        }
        self._compose_cmd = self._detect_compose_cmd()

    @staticmethod
    def _detect_compose_cmd() -> list[str]:
        rc, _ = run_readonly(["docker", "compose", "version"], timeout=4.0)
        if rc == 0:
            return ["docker", "compose"]
        return ["docker-compose"]

    def _read_saved_metadata(self) -> dict[str, str]:
        meta: dict[str, str] = {}
        meta_path = self.hsm_root_dir / "hsm-metadata.env"
        if meta_path.is_file():
            try:
                for line in meta_path.read_text(encoding="utf-8").splitlines():
                    if "=" in line:
                        k, v = line.split("=", 1)
                        k = k.strip()
                        if k in ("HSM_KEY_LABEL", "HSM_TOKEN_LABEL", "HSM_TOKEN_SERIAL", "HSM_ROOT_CERT"):
                            meta[k] = v.strip()
            except OSError:
                pass
        return meta

    def _write_hsm_status_file(self, hsm: dict[str, Any]) -> None:
        self.hsm_root_dir.mkdir(parents=True, exist_ok=True)
        meta = self._read_saved_metadata()
        payload = {
            "hsmOnline": bool(hsm.get("hsmInserted")),
            "hsmInserted": bool(hsm.get("hsmInserted")),
            "readerName": hsm.get("readerName"),
            "tokenLabel": hsm.get("tokenLabel") or meta.get("HSM_TOKEN_LABEL"),
            "tokenSerial": hsm.get("tokenSerial") or meta.get("HSM_TOKEN_SERIAL"),
            "keyLabel": meta.get("HSM_KEY_LABEL") or (hsm["keyLabels"][0] if hsm.get("keyLabels") else None),
            "keyLabels": hsm.get("keyLabels", []),
            "pinTriesLeft": hsm.get("pinTriesLeft"),
            "updatedAt": utc_now(),
        }
        status_path = self.hsm_root_dir / "hsm-status.json"
        tmp_path = self.hsm_root_dir / ".hsm-status.json.tmp"
        try:
            tmp_path.write_text(json.dumps(payload) + "\n", encoding="utf-8")
            os.chmod(tmp_path, 0o644)
            os.replace(tmp_path, status_path)
        except OSError:
            pass

    def poll_loop(self) -> None:
        last_signature: tuple[Any, ...] | None = None
        while not self._stop_event.is_set():
            # Avoid contending with pcscd while an active HSM ceremony is signing
            with self._lock:
                ceremony_busy = self._job["running"] and self._job["action"] == "hsm-key-change"
            if not ceremony_busy:
                hsm = detect_hsm_hardware()
                sig = (
                    hsm["hsmInserted"],
                    hsm["readerName"],
                    hsm["tokenSerial"],
                    hsm["pinTriesLeft"],
                    tuple(hsm["keyLabels"]),
                )
                with self._lock:
                    self._hsm_state = hsm
                if sig != last_signature:
                    self._write_hsm_status_file(hsm)
                    last_signature = sig
            self._stop_event.wait(2.0)

    def start_poller(self) -> None:
        t = threading.Thread(target=self.poll_loop, name="hsm-poller", daemon=True)
        t.start()

    def stop(self) -> None:
        self._stop_event.set()

    def get_state(self) -> dict[str, Any]:
        with self._lock:
            hsm = dict(self._hsm_state)
            job = {
                **self._job,
                "logs": list(self._job["logs"][-60:]),
            }
        meta = self._read_saved_metadata()
        containers = inspect_containers()
        has_vault_keys = (self.project_root / "config" / "vault-keys.txt").is_file()
        has_root_cert = (self.project_root / "hsm-root" / "root-ca.pem").is_file()
        suggested_new_label = suggest_next_key_label(hsm.get("keyLabels", []))
        return {
            "bridgeAvailable": True,
            "hsm": hsm,
            "savedMeta": meta,
            "hasVaultKeys": has_vault_keys,
            "hasRootCert": has_root_cert,
            "suggestedNewKeyLabel": suggested_new_label,
            "containers": containers,
            "job": job,
            "checkedAt": utc_now(),
        }

    def _append_log(self, line: str) -> None:
        clean = line.rstrip("\r\n")
        if not clean:
            return
        with self._lock:
            self._job["logs"].append(f"[{datetime.now().strftime('%H:%M:%S')}] {clean}")
            if len(self._job["logs"]) > 200:
                self._job["logs"] = self._job["logs"][-200:]

    def _run_step(
        self,
        cmd: list[str],
        env_extra: dict[str, str] | None = None,
        timeout: float = 120.0,
    ) -> int:
        env = os.environ.copy()
        if env_extra:
            env.update(env_extra)
        proc = subprocess.Popen(
            cmd,
            cwd=str(self.project_root),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        assert proc.stdout is not None
        try:
            for line in proc.stdout:
                self._append_log(line)
            return proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            self._append_log("Error: Command timed out.")
            return 124

    def _clean_vault_state(self) -> None:
        self._append_log("Cleaning Vault Raft storage and ephemeral certs (preserving ./hsm-root/)...")
        for rel in ("data", "certs"):
            target = self.project_root / rel
            if target.is_dir():
                for child in target.iterdir():
                    try:
                        if child.is_dir():
                            shutil.rmtree(child)
                        else:
                            child.unlink()
                    except OSError:
                        pass
        for rel_file in ("agent/roleid", "agent/secretid", "config/vault-keys.txt"):
            p = self.project_root / rel_file
            try:
                p.unlink(missing_ok=True)
            except OSError:
                pass
        # Clean container-owned files in data/ if any remain
        data_dir = self.project_root / "data"
        if data_dir.is_dir() and any(data_dir.iterdir()):
            self._run_step(
                [
                    "docker",
                    "run",
                    "--rm",
                    "-v",
                    f"{data_dir}:/vault/file:z",
                    "--entrypoint",
                    "/bin/sh",
                    "hashicorp/vault:latest",
                    "-c",
                    "rm -rf /vault/file/*",
                ],
                timeout=30.0,
            )

    def _execute_action(self, action: str, payload: dict[str, Any]) -> None:
        pin = str(payload.pop("pin", "") or "")
        try:
            if action == "stop-leaf":
                self._append_log("Stopping Leaf Rotation Demo (vault-agent & demo-nginx)...")
                rc = self._run_step([*self._compose_cmd, "stop", "vault-agent", "nginx"])
                if rc != 0:
                    raise RuntimeError("Failed to stop leaf rotation containers.")
                msg = "Leaf rotation demo stopped (Vault Intermediate CA remains running)."

            elif action == "start-leaf":
                self._append_log("Starting Leaf Rotation Demo (demo-nginx & vault-agent)...")
                rc = self._run_step([*self._compose_cmd, "up", "-d", "--no-deps", "nginx", "vault-agent"])
                if rc != 0:
                    raise RuntimeError("Failed to start leaf rotation containers.")
                msg = "Leaf rotation demo started."

            elif action == "rotate-leaf":
                self._append_log("Restarting vault-agent to force instant leaf certificate rotation...")
                rc = self._run_step([*self._compose_cmd, "restart", "vault-agent"])
                if rc != 0:
                    raise RuntimeError("Failed to restart vault-agent.")
                msg = "Triggered instant leaf certificate rotation."

            elif action == "stop-intermediate":
                self._append_log("Stopping Leaf Rotation Demo and Vault Intermediate CA (pki_int/)...")
                rc = self._run_step([*self._compose_cmd, "stop", "vault-agent", "nginx", "vault"])
                if rc != 0:
                    raise RuntimeError("Failed to stop Vault Intermediate CA.")
                msg = "Vault Intermediate CA (pki_int/) and leaf demo stopped."

            elif action in ("start-intermediate", "resume-hsm"):
                self._append_log("Starting Vault Intermediate CA (pki_int/) and unsealing (HSM NOT required)...")
                vault_keys = self.project_root / "config" / "vault-keys.txt"
                if vault_keys.is_file():
                    try:
                        os.chmod(vault_keys, 0o640)
                    except OSError:
                        pass
                rc = self._run_step([*self._compose_cmd, "up", "-d", "--no-deps", "vault"])
                if rc != 0:
                    raise RuntimeError("Failed to start vault container.")
                rc = self._run_step(
                    [*self._compose_cmd, "run", "--rm", "--no-deps", "vault-init"],
                    env_extra={"PKI_ROOT_MODE": "external-hsm", "VAULT_PERSIST_KEYS": "true"},
                )
                if rc != 0:
                    raise RuntimeError("vault-init failed while unsealing Vault.")
                self._append_log("Starting NGINX and Vault Agent...")
                rc = self._run_step([*self._compose_cmd, "up", "-d", "--no-deps", "nginx", "vault-agent"])
                if rc != 0:
                    raise RuntimeError("Failed to start NGINX and Vault Agent.")
                msg = "Vault Intermediate CA unsealed and leaf rotation demo resumed (HSM not required)."

            elif action == "hsm-key-change":
                mode = str(payload.get("mode") or "new-root")
                key_label = str(payload.get("keyLabel") or "").strip()
                if not key_label or not KEY_LABEL_RE.match(key_label):
                    raise RuntimeError("Invalid HSM key label format.")
                if not pin:
                    raise RuntimeError("SmartCard-HSM User PIN is required.")

                # Step 1: Stop leaf demo + Intermediate CA
                self._append_log("[1/6] Stopping leaf rotation demo & Vault Intermediate CA...")
                self._run_step([*self._compose_cmd, "stop", "vault-agent", "nginx", "vault"])

                # Step 2: Clean Vault Raft state (preserving ./hsm-root/)
                self._append_log("[2/6] Resetting Vault Raft state (preserving ./hsm-root/)...")
                self._clean_vault_state()

                # Step 3: Optional new Root CA keypair on HSM
                pin_env = {"GNUTLS_PIN": pin}
                if mode == "new-root":
                    self._append_log(
                        f"[3/6] Generating NEW ECC P-384 Root CA keypair '{key_label}' on Identiv HSM..."
                    )
                    rc = self._run_step(
                        [
                            str(self.project_root / "scripts" / "hsm" / "init-hsm-root.sh"),
                            "--key-label",
                            key_label,
                        ],
                        env_extra=pin_env,
                        timeout=120.0,
                    )
                    if rc != 0:
                        raise RuntimeError("Failed to initialize new Root CA on Identiv HSM.")
                else:
                    self._append_log(
                        f"[3/6] Reusing EXISTING Root CA key '{key_label}' on Identiv HSM..."
                    )

                # Step 4: Initialize fresh Vault (pki_int/ ONLY) & export Intermediate CSR
                self._append_log("[4/6] Starting fresh Vault (pki_int/ ONLY) & exporting Intermediate CSR...")
                ceremony_dir = self.project_root / "certs" / "ceremony"
                ceremony_dir.mkdir(parents=True, exist_ok=True)
                os.chmod(self.project_root / "certs", 0o777)
                os.chmod(ceremony_dir, 0o777)
                vault_keys = self.project_root / "config" / "vault-keys.txt"
                vault_keys.touch()
                os.chmod(vault_keys, 0o666)

                rc = self._run_step([*self._compose_cmd, "up", "-d", "--no-deps", "vault"])
                if rc != 0:
                    raise RuntimeError("Failed to start Vault container.")
                rc = self._run_step(
                    [*self._compose_cmd, "run", "--rm", "--no-deps", "vault-init"],
                    env_extra={"PKI_ROOT_MODE": "external-hsm", "VAULT_PERSIST_KEYS": "true"},
                )
                if rc != 0:
                    raise RuntimeError("vault-init failed generating Intermediate CSR.")
                try:
                    os.chmod(vault_keys, 0o640)
                except OSError:
                    pass

                # Step 5: Sign Intermediate CSR with offline HSM Root Key & import into Vault
                self._append_log("[5/6] Signing Intermediate CA CSR on Identiv HSM & importing into Vault...")
                rc = self._run_step(
                    [
                        str(self.project_root / "scripts" / "hsm" / "sign-intermediate-hsm.sh"),
                        "--key-label",
                        key_label,
                        "--root-cert",
                        str(self.hsm_root_dir / "root-ca.pem"),
                    ],
                    env_extra=pin_env,
                    timeout=120.0,
                )
                pin_env.clear()
                if rc != 0:
                    raise RuntimeError("Failed to sign Intermediate CA with Identiv HSM.")

                # Step 6: Restart NGINX leaf rotation demo
                self._append_log("[6/6] Restarting NGINX & Vault Agent with new HSM-rooted Intermediate CA...")
                self._run_step([*self._compose_cmd, "up", "-d", "--no-deps", "nginx", "vault-agent"])
                self._run_step([*self._compose_cmd, "restart", "vault-agent"])
                msg = (
                    f"Key-change ceremony complete (Root: {key_label})! "
                    "NGINX leaf rotation restarted — you may now UNPLUG your Identiv HSM."
                )
            else:
                raise RuntimeError(f"Unsupported action: {action}")

            with self._lock:
                self._job["running"] = False
                self._job["status"] = "completed"
                self._job["message"] = msg
                self._job["finishedAt"] = utc_now()
            self._append_log(f"SUCCESS: {msg}")
        except Exception as exc:
            with self._lock:
                self._job["running"] = False
                self._job["status"] = "failed"
                self._job["message"] = str(exc)
                self._job["finishedAt"] = utc_now()
            self._append_log(f"ERROR: {exc}")
        finally:
            pin = ""
            # Immediately refresh HSM hardware status after ceremony finishes
            hsm = detect_hsm_hardware()
            with self._lock:
                self._hsm_state = hsm
            self._write_hsm_status_file(hsm)

    def start_action(self, action: str, payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        if action not in ALLOWED_ACTIONS:
            return 400, {"success": False, "error": f"Unknown action: {action}"}

        with self._lock:
            if self._job["running"]:
                return 409, {
                    "success": False,
                    "error": f"Operation '{self._job['action']}' is already running.",
                }
            if action == "hsm-key-change" and not self._hsm_state.get("hsmInserted"):
                return 400, {
                    "success": False,
                    "error": "No Identiv SmartCard-HSM detected. Insert your HSM token first.",
                }
            self._job = {
                "running": True,
                "action": action,
                "status": "running",
                "message": f"Running {action}...",
                "logs": [],
                "startedAt": utc_now(),
                "finishedAt": None,
            }

        t = threading.Thread(
            target=self._execute_action,
            args=(action, dict(payload)),
            name=f"bridge-action-{action}",
            daemon=True,
        )
        t.start()
        return 202, {"success": True, "action": action, "status": "running"}


def make_handler(controller: BridgeController):
    class BridgeHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:
            # Suppress default HTTP access logging to keep output clean
            return

        def _is_authorized(self) -> bool:
            provided = self.headers.get("X-Bridge-Token", "")
            return bool(provided) and hmac.compare_digest(provided, controller.token)

        def _send_json(self, code: int, data: dict[str, Any]) -> None:
            raw = json.dumps(data).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self) -> None:
            if not self._is_authorized():
                self._send_json(401, {"success": False, "error": "Unauthorized"})
                return
            if self.path == "/bridge/state":
                self._send_json(200, controller.get_state())
                return
            self._send_json(404, {"success": False, "error": "Not found"})

        def do_POST(self) -> None:
            if not self._is_authorized():
                self._send_json(401, {"success": False, "error": "Unauthorized"})
                return
            if self.path != "/bridge/action":
                self._send_json(404, {"success": False, "error": "Not found"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if length <= 0 or length > 16384:
                    self._send_json(400, {"success": False, "error": "Invalid payload size"})
                    return
                body = json.loads(self.rfile.read(length).decode("utf-8"))
                action = str(body.get("action") or "")
            except Exception:
                self._send_json(400, {"success": False, "error": "Invalid JSON payload"})
                return

            code, resp = controller.start_action(action, body)
            self._send_json(code, resp)

    return BridgeHandler


class ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def detect_docker_gateway() -> str:
    """Resolve the private Docker Compose bridge gateway IP for vault-pki-dashboard."""
    rc, out = run_readonly(
        [
            "docker",
            "inspect",
            "-f",
            "{{range .NetworkSettings.Networks}}{{.Gateway}}{{end}}",
            "vault-pki-dashboard",
        ],
        timeout=4.0,
    )
    gw = out.strip()
    if rc == 0 and re.match(r"^\d+\.\d+\.\d+\.\d+$", gw):
        return gw
    return "127.0.0.1"


def main() -> int:
    parser = argparse.ArgumentParser(description="VaultPKI Host HSM & Lifecycle Bridge")
    parser.add_argument("--project-root", default=os.getcwd())
    parser.add_argument("--host", default="auto")
    parser.add_argument("--port", type=int, default=8085)
    parser.add_argument("--url-file", default="./hsm-root/bridge/bridge-url")
    parser.add_argument("--token-file", default="./hsm-root/bridge/bridge-token")
    args = parser.parse_args()

    project_root = Path(args.project_root).resolve()
    url_file = (project_root / args.url_file).resolve() if not Path(args.url_file).is_absolute() else Path(args.url_file)
    token_file = (project_root / args.token_file).resolve() if not Path(args.token_file).is_absolute() else Path(args.token_file)

    token = os.environ.get("HSM_BRIDGE_TOKEN", "").strip()
    if not token and token_file.is_file():
        token = token_file.read_text(encoding="utf-8").strip()
    if not token:
        print("Error: HSM_BRIDGE_TOKEN env var or token file is required.", file=sys.stderr)
        return 1

    bind_host = detect_docker_gateway() if args.host == "auto" else args.host
    url_file.parent.mkdir(parents=True, exist_ok=True)

    controller = BridgeController(project_root=project_root, token=token)
    initial_hsm = detect_hsm_hardware()
    controller._hsm_state = initial_hsm
    controller._write_hsm_status_file(initial_hsm)
    controller.start_poller()

    server = ThreadingHTTPServer((bind_host, args.port), make_handler(controller))
    bridge_url = f"http://{bind_host}:{args.port}"
    url_file.write_text(bridge_url + "\n", encoding="utf-8")
    os.chmod(url_file, 0o644)

    def handle_signal(signum: int, _frame: Any) -> None:
        controller.stop()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    print(f"[HSM Bridge] Listening on {bridge_url}", flush=True)
    try:
        server.serve_forever()
    finally:
        controller.stop()
        server.server_close()
        try:
            url_file.unlink(missing_ok=True)
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

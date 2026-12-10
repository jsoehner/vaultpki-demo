import os
import re
import subprocess

ROOT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))

SHELL_SCRIPTS = [
    "run_demo.sh",
    os.path.join("config", "vault-init.sh"),
    os.path.join("scripts", "hsm", "hsm-common.sh"),
    os.path.join("scripts", "hsm", "init-hsm-root.sh"),
    os.path.join("scripts", "hsm", "sign-intermediate-hsm.sh"),
    os.path.join("scripts", "hsm", "generate-root-crl-hsm.sh"),
]

# Bash 4+ constructs that fail on macOS default /bin/bash (3.2)
BASH4_ONLY_PATTERNS = [
    r"\bdeclare\s+-A\b",
    r"\bmapfile\b",
    r"\breadarray\b",
    r"\$\{[A-Za-z_][A-Za-z0-9_]*,,\}",
    r"\$\{[A-Za-z_][A-Za-z0-9_]*\^\^\}",
]


def test_hsm_shell_scripts_exist_and_valid_syntax():
    for rel_path in SHELL_SCRIPTS:
        full_path = os.path.join(ROOT_DIR, rel_path)
        assert os.path.isfile(full_path), f"Missing script: {rel_path}"
        res = subprocess.run(["bash", "-n", full_path], capture_output=True, text=True)
        assert res.returncode == 0, f"bash -n failed for {rel_path}: {res.stderr}"


def test_macos_bash32_compatibility():
    for rel_path in SHELL_SCRIPTS:
        full_path = os.path.join(ROOT_DIR, rel_path)
        with open(full_path, "r", encoding="utf-8") as f:
            content = f.read()
        for pat in BASH4_ONLY_PATTERNS:
            assert not re.search(pat, content), (
                f"Bash 4+ syntax ({pat}) found in {rel_path}; breaks macOS Bash 3.2"
            )


def test_vault_init_external_hsm_isolates_root_ca():
    vault_init_path = os.path.join(ROOT_DIR, "config", "vault-init.sh")
    with open(vault_init_path, "r", encoding="utf-8") as f:
        content = f.read()

    # Verify external-hsm branch exists, skips pki/ root mount, and creates scoped ceremony token
    assert 'PKI_ROOT_MODE' in content
    assert '"external-hsm"' in content
    assert 'vault secrets enable -path=pki_int pki' in content
    assert '/vault/ceremony/intermediate.csr' in content
    assert '/vault/ceremony/ceremony-token' in content
    assert 'hsm-ceremony' in content

    # Extract external-hsm branch and ensure it never enables pki/ root or generates a root key
    m = re.search(
        r'if \[ "\$PKI_ROOT_MODE" = "external-hsm" \]; then(.*?)else',
        content,
        flags=re.DOTALL,
    )
    assert m, "Could not locate external-hsm branch in config/vault-init.sh"
    hsm_branch = m.group(1)
    assert 'vault secrets enable -path=pki pki' not in hsm_branch
    assert 'pki/root/generate' not in hsm_branch


def test_run_demo_sh_help_and_flags():
    run_demo_path = os.path.join(ROOT_DIR, "run_demo.sh")
    res = subprocess.run(["bash", run_demo_path, "--help"], capture_output=True, text=True)
    assert res.returncode == 0
    for flag in ("--internal", "--hsm", "--hsm-existing", "--hsm-new", "--resume", "--reinit-hsm", "--non-interactive"):
        assert flag in res.stdout


def test_hsm_common_resolves_gnutls_certtool_safely():
    common_path = os.path.join(ROOT_DIR, "scripts", "hsm", "hsm-common.sh")
    with open(common_path, "r", encoding="utf-8") as f:
        content = f.read()
    assert "gnutls-certtool" in content
    assert "/Library/OpenSC/lib/opensc-pkcs11.so" in content
    assert "resolve_certtool" in content

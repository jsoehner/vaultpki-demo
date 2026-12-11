## 🛡️ Cryptographic Bill of Materials (CBOM) & PQC Migration Assessment

**Format**: CycloneDX (v1.6) | **First-Party Code Crypto Assets**: 13 | **Total Tracked Crypto Assets**: 13

### 📊 Post-Quantum Migration Scorecard

| Metric | Count | Migration Status |
|---|---|---|
| **Post-Quantum Ready (PQC)** | **1** | 🟢 Quantum-Resistant (NIST FIPS 203/204/205) |
| **Quantum-Vulnerable (Backlog)** | **3** | 🔴 At Risk of 'Harvest Now, Decrypt Later' |
| **Classical Symmetric / Digest** | **9** | 🟡 Classical Security (Requires AES-256 / SHA-256+) |
| **Asymmetric PQC Migration Progress** | **25.0%** | (1 of 4 asymmetric/vulnerable primitives migrated) |

### 🎯 Cryptographic Supply Chain Coverage & Confidence

| Evaluation Layer | Coverage / Status | Audit Confidence Assessment |
|---|---|---|
| **First-Party Code (`src/`, `scripts/`)** | **100% Audited** (13 Crypto Primitive(s) Inventoried across Configuration (6), JavaScript (6), PowerShell (30), Python (3), Shell (28)) | 🟢 **HIGH** (Direct AST & SAST verified) |
| **Third-Party Supply Chain** | **91.3%** (21 of 23 dependencies cataloged) | 🟢 HIGH (Known profiles assimilated) |
| **Overall Audit Confidence Score** | **91.7%** | 🟢 HIGH (2 unassimilated supply chain dependencies) |

| **System OS Inventory** | **Pending Update** | 🟡 **Warning** (Local OS crypto components not yet inventoried) |

### ✅ Post-Quantum Ready Assets

| Component Name | Primitive | Key/Parameter Set | PQC Standard | Provenance / Location(s) |
|---|---|---|---|---|
| `ML-DSA-65` | signature | 65 | ML-DSA (FIPS 204) | First-Party Code (SAST/AST)<br>`run_demo.sh:154`<br>`run_demo.sh:169`<br>`run_demo.ps1:180`<br>`run_demo.ps1:191`<br>`config/vault-init.sh:130`<br>`config/vault-init.sh:132`<br>`config/vault-init.sh:162`<br>`config/vault-init.sh:191`<br>`scripts/pki/setup-pki.sh:67`<br>`scripts/pki/setup-pki.sh:69`<br>`scripts/pki/setup-pki.sh:98`<br>`scripts/pki/setup-pki.sh:130`<br>`scripts/pki/setup-pki.ps1:5`<br>`scripts/pki/setup-pki.ps1:79`<br>`scripts/pki/setup-pki.ps1:83`<br>`scripts/pki/setup-pki.ps1:112`<br>`scripts/pki/setup-pki.ps1:147` |

### ⚠️ Quantum-Vulnerable Assets & Remediation Plan

| Component / Algorithm | Type / Primitive | Key Length / Curve | Recommended Target | Provenance / Context |
|---|---|---|---|---|
| **`ECDSA-P384`**<br><sub>ECDSA-P384</sub> | algorithm / signature | secp384r1 | **ML-DSA-65 / Dilithium (FIPS 204)** | First-Party Code (SAST/AST)<br>`run_demo.sh:205`<br><sub><code>echo "     - Action : Generates a NEW non-exportable ECC P-384 Root CA keypair on"</code></sub><br><br>`run_demo.sh:259`<br><sub><code>echo -e "  ${YELLOW}${BOLD}2) Initialize a NEW Root CA Keypair (ECC P-384) on the HSM${NC}"</code></sub><br><br>`run_demo.sh:260`<br><sub><code>echo "     - Action : Generates a new non-exportable ECC P-384 Root key on the HSM,"</code></sub><br><br>`run_demo.sh:279`<br><sub><code>SUGGESTED_LABEL="${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}"</code></sub><br><br>`run_demo.sh:310`<br><sub><code>printf "Enter HSM Root CA key label [%s]: " "${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}"</code></sub><br><br>`run_demo.sh:312`<br><sub><code>HSM_KEY_LABEL_ARG="${HSM_KEY_LABEL_ARG:-${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}}"</code></sub><br><br>`run_demo.ps1:20`<br><sub><code>Initialize a new ECC P-384 Root CA keypair on the external HSM.</code></sub><br><br>`run_demo.ps1:224`<br><sub><code>Write-Host "     - Action : Generates a NEW non-exportable ECC P-384 Root CA keypair on"</code></sub><br><br>`run_demo.ps1:273`<br><sub><code>Write-Host "  2) Initialize a NEW Root CA Keypair (ECC P-384) on the HSM" -ForegroundColor Yellow</code></sub><br><br>`run_demo.ps1:274`<br><sub><code>Write-Host "     - Action : Generates a new non-exportable ECC P-384 Root key on the HSM,"</code></sub><br><br>`run_demo.ps1:289`<br><sub><code>$suggestedLabel = "vaultpki-demo-root-p384"</code></sub><br><br>`run_demo.ps1:318`<br><sub><code>$promptLabel = Read-Host "Enter HSM Root CA key label [vaultpki-demo-root-p384]"</code></sub><br><br>`run_demo.ps1:319`<br><sub><code>$HsmKeyLabel = if ($promptLabel) { $promptLabel } else { "vaultpki-demo-root-p384" }</code></sub><br><br>`dashboard/public/app.js:236`<br><sub><code>labelInput.value = controlState.suggestedNewKeyLabel \|\| 'vaultpki-demo-root-p384-v2';</code></sub><br><br>`dashboard/public/app.js:240`<br><sub><code>\|\| 'vaultpki-demo-root-p384';</code></sub><br><br>`scripts/hsm/hsm-bridge.py:172`<br><sub><code>def suggest_next_key_label(existing_labels: list[str], base: str = "vaultpki-demo-root-p384") -> str:</code></sub><br><br>`scripts/hsm/hsm-bridge.py:454`<br><sub><code>f"[3/6] Generating NEW ECC P-384 Root CA keypair '{key_label}' on Identiv HSM..."</code></sub><br><br>`scripts/hsm/Init-HsmRoot.ps1:3`<br><sub><code>One-time Windows operator ceremony: initialize a non-exportable ECC P-384 Root CA keypair</code></sub><br><br>`scripts/hsm/Init-HsmRoot.ps1:8`<br><sub><code>[string]$KeyLabel = "vaultpki-demo-root-p384",</code></sub><br><br>`scripts/hsm/Init-HsmRoot.ps1:42`<br><sub><code>Write-Host "  Algorithm    : ECC P-384 (secp384r1 / SHA384withECDSA)"</code></sub><br><br>`scripts/hsm/Init-HsmRoot.ps1:62`<br><sub><code>Write-Host "[1/3] Generating non-exportable ECC P-384 keypair inside SmartCard-HSM..." -ForegroundColor Yellow</code></sub><br><br>`scripts/hsm/Init-HsmRoot.ps1:63`<br><sub><code>& $pkcs11Tool --module $pkcs11Lib --login --pin $pin --keypairgen --key-type "EC:secp384r1" --id $KeyId --label $KeyLabe</code></sub><br><br>`scripts/hsm/hsm-common.sh:7`<br><sub><code>HSM_DEFAULT_KEY_LABEL="${HSM_DEFAULT_KEY_LABEL:-vaultpki-demo-root-p384}"</code></sub><br><br>`scripts/hsm/init-hsm-root.sh:30`<br><sub><code>Initialize a new non-exportable ECC P-384 Root CA keypair on an attached Identiv SmartCard-HSM</code></sub><br><br>`scripts/hsm/init-hsm-root.sh:75`<br><sub><code>echo "  Algorithm    : ECC P-384 (secp384r1 / SHA384withECDSA)"</code></sub><br><br>`scripts/hsm/init-hsm-root.sh:93`<br><sub><code>echo "[1/3] Generating non-exportable ECC P-384 keypair inside SmartCard-HSM..."</code></sub><br><br>`scripts/hsm/HsmCommon.ps1:8`<br><sub><code>$script:HsmDefaultKeyLabel = "vaultpki-demo-root-p384"</code></sub> |
| **`RSA-2048`**<br><sub>RSA-2048</sub> | algorithm / signature | 2048 | **ML-KEM-768 / Kyber (FIPS 203)** | First-Party Code (SAST/AST)<br>`config/vault-init.sh:136`<br><sub><code>ttl=87600h key_type=rsa key_bits=4096</code></sub><br><br>`config/vault-init.sh:157`<br><sub><code>key_type=rsa key_bits=4096 > /tmp/intermediate.csr</code></sub><br><br>`config/vault-init.sh:184`<br><sub><code>max_ttl=8760h key_type=rsa key_bits=2048 \</code></sub><br><br>`config/nginx.conf:9`<br><sub><code>ssl_ciphers ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-P</code></sub><br><br>`scripts/pki/setup-pki.sh:73`<br><sub><code>ttl=87600h key_type=rsa key_bits=4096</code></sub><br><br>`scripts/pki/setup-pki.sh:93`<br><sub><code>key_type=rsa key_bits=4096 \| jq -r ".data.csr" > intermediate.csr</code></sub><br><br>`scripts/pki/setup-pki.sh:123`<br><sub><code>max_ttl=8760h key_type=rsa key_bits=2048 \</code></sub><br><br>`scripts/pki/setup-pki.ps1:87`<br><sub><code>ttl=87600h key_type=rsa key_bits=4096</code></sub><br><br>`scripts/pki/setup-pki.ps1:107`<br><sub><code>key_type=rsa key_bits=4096</code></sub><br><br>`scripts/pki/setup-pki.ps1:140`<br><sub><code>max_ttl=8760h key_type=rsa key_bits=2048 `</code></sub> |
| **`RSA-4096`**<br><sub>RSA-4096</sub> | algorithm / signature | 4096 | **ML-KEM-768 / Kyber (FIPS 203)** | First-Party Code (SAST/AST)<br>`scripts/pki/setup-pki.ps1:6`<br><sub><code>graceful RSA-4096 fallback), signs intermediate certificates, creates PKI roles,</code></sub> |

### 🔒 Classical Symmetric & Digest Assets

| Component Name | Primitive | Key Length | Quantum Resistance Assessment | Provenance / Location(s) |
|---|---|---|---|---|
| `CSPRNG-DRBG` | drbg | 256 | Quantum-Resistant CSPRNG (NIST SP 800-90A) | First-Party Code (SAST/AST)<br>`run_demo.sh:387`<br>`dashboard/server.js:27`<br>`dashboard/server.js:29` |
| `TLS-1.3` | protocol | v1.3 | TLS 1.3 Transport (Enable hybrid X25519MLKEM768 via OpenSSL 3.5+) | First-Party Code (SAST/AST)<br>`config/nginx.conf:8` |
| `AES-128-GCM` | ae | 128 | Legacy bit-length (Recommend 256-bit upgrade) | First-Party Code (SAST/AST)<br>`config/nginx.conf:9` |
| `AES-256-GCM` | block-cipher | 256 | Quantum-Resistant (Grover's proof) | First-Party Code (SAST/AST)<br>`config/nginx.conf:9` |
| `ChaCha20-Poly1305` | stream-cipher | 256 | Quantum-Resistant (Grover's proof) | First-Party Code (SAST/AST)<br>`config/nginx.conf:9` |
| `SHA-384` | hash | 384 | Quantum-Resistant (Grover's proof) | First-Party Code (SAST/AST)<br>`config/nginx.conf:9`<br>`scripts/hsm/Generate-RootCrlHsm.ps1:55`<br>`scripts/hsm/Init-HsmRoot.ps1:80`<br>`scripts/hsm/Sign-IntermediateHsm.ps1:86` |
| `X.509-Certificate` | certificate | X.509 | Review key length for Grover resistance | First-Party Code (SAST/AST)<br>`dashboard/lib/cert_manager.js:18`<br>`dashboard/lib/cert_manager.js:25`<br>`scripts/pki/check-cert.ps1:44`<br>`scripts/pki/watch-rotation.ps1:56` |
| `HMAC-SHA256` | mac | 256 | Quantum-Resistant (Grover's proof) | First-Party Code (SAST/AST)<br>`scripts/hsm/hsm-bridge.py:588` |
| `SHA-256` | hash | 256 | Quantum-Resistant (Grover's proof) | First-Party Code (SAST/AST)<br>`scripts/hsm/Init-HsmRoot.ps1:96`<br>`scripts/hsm/init-hsm-root.sh:142` |

### ⚠️ Unassimilated Third-Party Binaries & Cryptographic Blind Spots

> ℹ️ *The following third-party dependencies do not have verified upstream CBOM attestations in the catalog. They lower the audit confidence score until explicit CBOMs or attestations are published.* 

| Dependency Name | Version | Package URL (purl) | Status |
|---|---|---|---|
| `undici-types` | 8.14.1 | `pkg:npm/undici-types@8.14.1` | 🟡 Unassimilated (No upstream CBOM) |
| `vaultpki-demo` | 1.1.0 | `pkg:npm/vaultpki-demo@1.1.0` | 🟡 Unassimilated (No upstream CBOM) |

### ⚛️ Post-Quantum Cryptography (PQC) Modernization Roadmap

NIST finalized the principal post-quantum cryptography standards in August 2024: **FIPS 203** (ML-KEM), **FIPS 204** (ML-DSA), and **FIPS 205** (SLH-DSA). Below is the recommended migration path for replacing quantum-vulnerable public key algorithms and hardening symmetric ciphers against Grover's algorithm.

#### 🗺️ Cryptographic Algorithm Replacement Matrix

| Classical Primitive | Threat Mechanism | Post-Quantum Replacement | NIST Security Level | Migration Guidance |
|---|---|---|---|---|
| **RSA / Diffie-Hellman / ECDH / X25519** (Key Exchange / KEM) | Broken by Shor's algorithm | **ML-KEM-768 / ML-KEM-1024** (FIPS 203) or Hybrid **X25519MLKEM768** | Level 3 (AES-192 equiv) / Level 5 (AES-256 equiv) | Primary general-purpose key encapsulation. For TLS 1.3 and SSH, deploy hybrid `X25519MLKEM768` for seamless interoperability. |
| **RSA-PSS / ECDSA / Ed25519** (Digital Signatures) | Broken by Shor's algorithm | **ML-DSA-65 / ML-DSA-87** (FIPS 204) | Level 3 / Level 5 | Primary general-purpose lattice signatures for PKI, X.509 certs, code signing, and API tokens. |
| **High-Assurance Root / CA Signatures** | Broken by Shor's algorithm | **SLH-DSA** (FIPS 205 / SPHINCS+) | Level 1, 3, 5 | Stateless hash-based signatures with zero lattice assumptions; ideal for long-lived root trust stores. |
| **Firmware / Secure Boot Signing** | Broken by Shor's algorithm | **LMS / XMSS** (RFC 8554 / RFC 8391, NIST SP 800-208) | Level 3 / Level 5 | Stateful hash-based signatures with minimal memory/code overhead; optimal for microcontrollers. |
| **AES-128 (Symmetric Encryption)** | Halved by Grover's (effective 64-bit security) | **AES-256-GCM** or **ChaCha20-Poly1305** | Level 5 (effective 128-bit quantum security) | Upgrade symmetric key lengths from 128-bit to 256-bit to preserve Grover resistance. |
| **SHA-1 / MD5 (Hash Functions)** | Broken classical collisions + quantum Grover | **SHA-256 / SHA-384 / SHA-512 / SHA-3-256** | Level 3 - 5 | Deprecate weak digests immediately. Use SHA-256 or SHA-3-256 as quantum-safe baseline. |

#### 💻 Multi-Language PQC Implementation Recipes

<details>
<summary><b>Swift (iOS, macOS, Server-side Swift)</b></summary>

```swift
import CryptoKit
// 1. Symmetric Grover resistance (use 256-bit keys)
let symmetricKey = SymmetricKey(size: .bits256)
let sealedBox = try AES.GCM.seal(data, using: symmetricKey)

// 2. Post-Quantum KEM via SwiftCrypto / liboqs-swift:
#if canImport(OQS)
import OQS
let kem = OQSKEM(algorithm: .mlkem768)
let (publicKey, secretKey) = try kem.generateKeyPair()
let (ciphertext, sharedSecretSender) = try kem.encapsulate(publicKey: publicKey)
let sharedSecretReceiver = try kem.decapsulate(ciphertext: ciphertext, secretKey: secretKey)
#endif
```
</details>

<details>
<summary><b>Go (Go 1.24+ crypto/mlkem & Hybrid TLS)</b></summary>

```go
package main

import (
    "crypto/mlkem" // Standard library in Go 1.24+
    "crypto/tls"
)

func main() {
    // 1. FIPS 203 ML-KEM-768 Key Encapsulation
    decapsKey, _ := mlkem.GenerateKey768()
    encapsKey := decapsKey.EncapsulationKey()
    ciphertext, sharedSecretClient := encapsKey.Encapsulate()
    sharedSecretServer, _ := decapsKey.Decapsulate(ciphertext)
    _ = sharedSecretServer

    // 2. Hybrid Post-Quantum TLS 1.3 Client
    tlsConfig := &tls.Config{
        MinVersion:       tls.VersionTLS13,
        CurvePreferences: []tls.CurveID{tls.X25519MLKEM768, tls.X25519},
    }
    _ = tlsConfig
}
```
</details>

<details>
<summary><b>Python (cryptography 44.0+ & liboqs-python)</b></summary>

```python
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

# 1. Grover-resistant 256-bit symmetric AEAD
key = AESGCM.generate_key(bit_length=256)
aesgcm = AESGCM(key)

# 2. FIPS 203 ML-KEM-768 via liboqs-python
import oqs
with oqs.KeyEncapsulation('ML-KEM-768') as kem:
    public_key = kem.generate_keypair()
    ciphertext, shared_secret_sender = kem.encap_secret(public_key)
    shared_secret_receiver = kem.decap_secret(ciphertext)
    assert shared_secret_sender == shared_secret_receiver
```
</details>

<details>
<summary><b>Rust (pqcrypto / aws-lc-rs)</b></summary>

```rust
use pqcrypto_kyber::kyber768; // FIPS 203 ML-KEM-768
use pqcrypto_traits::kem::{PublicKey, SecretKey, SharedSecret};

fn main() {
    let (pk, sk) = kyber768::keypair();
    let (ss_sender, ct) = kyber768::encapsulate(&pk);
    let ss_receiver = kyber768::decapsulate(&ct, &sk);
    assert_eq!(ss_sender.as_bytes(), ss_receiver.as_bytes());
}
```
</details>

<details>
<summary><b>Java / Kotlin (Bouncy Castle 1.78+)</b></summary>

```java
import org.bouncycastle.pqc.jcajce.provider.BouncyCastlePQCProvider;
import org.bouncycastle.pqc.jcajce.spec.MLKEMParameterSpec;
import java.security.*;

Security.addProvider(new BouncyCastlePQCProvider());
KeyPairGenerator kpg = KeyPairGenerator.getInstance("ML-KEM", "BCPQC");
kpg.initialize(MLKEMParameterSpec.ml_kem_768);
KeyPair kp = kpg.generateKeyPair();
```
</details>

<details>
<summary><b>TypeScript / Node.js</b></summary>

```typescript
import { mlkem768 } from '@noble/post-quantum/ml-kem';

const [aliceKeys, alicePub] = mlkem768.keygen();
const [ciphertext, sharedBob] = mlkem768.encapsulate(alicePub);
const sharedAlice = mlkem768.decapsulate(ciphertext, aliceKeys);
```
</details>

### 🌐 Open Source CBOM Intelligence & Supply Chain Attestation Locators

Third-party dependencies account for the vast majority of cryptographic attack surfaces. When upstream packages do not ship with explicit CBOM files, use the following sources and methods to uncover cryptographic metadata:

1. **OCI 1.1 / Sigstore Cosign Attestations (`application/vnd.cyclonedx+json`)**:
   - Many open-source container images and libraries attach CycloneDX CBOM attestations via Sigstore Cosign.
   - Query attestations using Cosign:
     ```bash
     cosign download attestation --predicate-type https://cyclonedx.org/bom ghcr.io/<org>/<image>:<tag> | jq -r .payload | base64 -d | jq .
     ```
2. **OpenSSF Security Insights (`SECURITY-INSIGHTS.yml`)**:
   - Repositories implementing OpenSSF Security Insights declare encryption standards and key management under `/.github/SECURITY-INSIGHTS.yml`.
3. **Package Registry Provenance & Hash Attestations**:
   - **PyPI (PEP 740)**: Inspect cryptographic provenance via `https://pypi.org/pypi/<package>/json`.
   - **npm Provenance**: Verify build provenance and sign-offs with `npm view <package> --json`.
   - **Swift Package Index**: Discover cryptography framework dependencies directly from SwiftPM manifests and DocC documentation.
4. **Direct Assimilation with `--external-cbom`**:
   - Ingest any vendor or upstream CycloneDX CBOM file directly into `jsi-bom-actions`:
     ```bash
     python scripts/analyze_cbom.py build/cbom.cyclonedx.json --sbom build/sbom.cyclonedx.json --external-cbom vendor.cbom.json
     ```
   - This directly credits verified dependencies and elevates the repository's **Audit Confidence Score**.

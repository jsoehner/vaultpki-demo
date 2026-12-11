<#
.SYNOPSIS
    HashiCorp Vault PKI Demo Orchestrator for Windows PowerShell.
.DESCRIPTION
    Stops any existing containers, optionally prompts to initialize using an external
    Identiv SmartCard-HSM Root CA (reusing an existing HSM Root key or initializing a new one),
    spins up the Vault PKI stack using Docker Compose, waits for vault-init, and prints
    access information and endpoint status.
.PARAMETER MaxWaitSeconds
    Maximum time in seconds to wait for vault-init to complete (default: 30).
.PARAMETER RegistryPrefix
    Optional container registry prefix (e.g. 'oss.jsigroup.local:8080/').
.PARAMETER Internal
    Force internal Vault Root CA mode (default for users without an HSM and CI).
.PARAMETER Hsm
    Enable external Identiv SmartCard-HSM Root CA mode (interactive).
.PARAMETER HsmExisting
    Use an existing Root CA key on the external HSM.
.PARAMETER HsmNew
    Initialize a new ECC P-384 Root CA keypair on the external HSM.
.PARAMETER HsmKeyLabel
    Override PKCS#11 key label on the HSM.
.PARAMETER HsmRootCert
    Override path to public Root CA PEM certificate.
.PARAMETER NonInteractive
    Skip interactive prompts (defaults to internal mode unless -Hsm* is passed).
.EXAMPLE
    .\run_demo.ps1
.EXAMPLE
    .\run_demo.ps1 -HsmExisting
.EXAMPLE
    .\run_demo.ps1 -Internal -MaxWaitSeconds 45
#>
[CmdletBinding()]
param(
    [int]$MaxWaitSeconds = 30,
    [string]$RegistryPrefix = "",
    [switch]$Internal,
    [switch]$Hsm,
    [switch]$HsmExisting,
    [switch]$HsmNew,
    [switch]$Resume,
    [switch]$ReinitHsm,
    [string]$HsmKeyLabel = "",
    [string]$HsmRootCert = "",
    [switch]$NonInteractive
)

$ErrorActionPreference = "Stop"

$hsmCommonPath = Join-Path $PSScriptRoot "scripts\hsm\HsmCommon.ps1"
if (Test-Path $hsmCommonPath) {
    . $hsmCommonPath
}

Write-Host "======================================================" -ForegroundColor Cyan
Write-Host "       HashiCorp Vault PKI Demo Orchestrator          " -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan

# Check for docker
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Host "Error: docker is required but not installed or not in PATH." -ForegroundColor Red
    exit 1
}

# Determine compose command
$UseDockerComposeStandalone = $false
try {
    $null = & docker compose version 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "docker compose failed"
    }
} catch {
    if (Get-Command docker-compose -ErrorAction SilentlyContinue) {
        $UseDockerComposeStandalone = $true
    } else {
        Write-Host "Error: docker compose plugin or docker-compose is required but not installed." -ForegroundColor Red
        exit 1
    }
}

function Invoke-Compose {
    if ($UseDockerComposeStandalone) {
        & docker-compose @args
    } else {
        & docker compose @args
    }
}

# Resolve PKI_ROOT_MODE (internal vs external-hsm)
$hsmAction = ""
$resumeHsmState = $false
$forceReinit = $false
if ($Internal) {
    $env:PKI_ROOT_MODE = "internal"
    $forceReinit = $true
} elseif ($Resume) {
    $env:PKI_ROOT_MODE = "external-hsm"
    $resumeHsmState = $true
} elseif ($ReinitHsm) {
    $env:PKI_ROOT_MODE = "external-hsm"
    $hsmAction = "existing"
    $forceReinit = $true
} elseif ($HsmNew) {
    $env:PKI_ROOT_MODE = "external-hsm"
    $hsmAction = "new"
    $forceReinit = $true
} elseif ($HsmExisting) {
    $env:PKI_ROOT_MODE = "external-hsm"
    $hsmAction = "existing"
    $forceReinit = $true
} elseif ($Hsm) {
    $env:PKI_ROOT_MODE = "external-hsm"
} elseif ($env:PKI_ROOT_MODE) {
    # Honor pre-set environment variable
} elseif ($NonInteractive -or $env:CI -eq "true") {
    $env:PKI_ROOT_MODE = "internal"
} else {
    $detectedReader = $null
    if (Get-Command Test-HsmReader -ErrorAction SilentlyContinue) {
        $detectedReader = Test-HsmReader
    }
    if ($detectedReader) {
        Write-Host "[HSM Detected] $detectedReader" -ForegroundColor Green
    } else {
        Write-Host "[No External HSM Detected] Internal Vault Root CA will be used by default." -ForegroundColor Yellow
    }

    $meta = @{}
    if (Get-Command Import-HsmMetadata -ErrorAction SilentlyContinue) {
        $meta = Import-HsmMetadata
    }
    if ((Test-Path "config/vault-keys.txt") -and ($meta.Count -gt 0)) {
        $savedLabel = if ($meta["HSM_KEY_LABEL"]) { $meta["HSM_KEY_LABEL"] } else { "unknown" }
        Write-Host ""
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host "  OPERATIONAL MODE: Existing HSM-Backed Vault Detected                " -ForegroundColor Cyan
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host "  Current Root CA : External Identiv HSM (label: $savedLabel)" -ForegroundColor Green
        Write-Host "  Vault Storage   : Persisted Raft (pki_int/ Intermediate CA only; NO Root key)"
        Write-Host "  Note            : You do NOT need the HSM plugged in for normal Day-2 runs."
        Write-Host ""
        Write-Host "  === DAY-1 / KEY-CHANGE CEREMONIES (Destructive Reset) ===" -ForegroundColor Yellow
        Write-Host "  1) Key Change / Fresh HSM Re-Initialization  [HSM Ceremony]" -ForegroundColor Yellow
        Write-Host "     - Action : Wipes Vault Raft state and runs a fresh HSM signing ceremony."
        Write-Host "     - Impact : Replaces Vault's Intermediate CA (pki_int/); next menu lets you"
        Write-Host "                reuse your existing HSM Root CA OR mint a brand-new Root CA."
        Write-Host "     - HSM    : REQUIRED (physical Identiv HSM + User PIN; unplug when done)."
        Write-Host ""
        Write-Host "  2) Reset to Internal Vault Root CA  [Zero-HSM Mode]" -ForegroundColor Cyan
        Write-Host "     - Action : Wipes Vault state and creates an internal Vault pki/ Root CA."
        Write-Host "     - Impact : Disconnects Vault from the external HSM (leaves .\hsm-root\ and"
        Write-Host "                the physical HSM token completely untouched)."
        Write-Host "     - HSM    : NOT required."
        Write-Host ""
        Write-Host "  === DAY-2 OPERATIONS (Routine Runs — No HSM Required) ===" -ForegroundColor Green
        Write-Host "  3) Resume Existing HSM-Signed Stack  [Recommended]" -ForegroundColor Green
        Write-Host "     - Action : Unseals Vault and resumes automated leaf certificate rotation."
        Write-Host "     - Impact : Preserves Vault state & current Intermediate CA. No ceremony."
        Write-Host "     - HSM    : NOT required (keep physical HSM unplugged / air-gapped)."
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        $rerunChoice = Read-Host "Choice [1/2/3] (default: 3)"
        if ($rerunChoice -eq "1") {
            $env:PKI_ROOT_MODE = "external-hsm"
            $forceReinit = $true
        } elseif ($rerunChoice -eq "2") {
            $env:PKI_ROOT_MODE = "internal"
            $forceReinit = $true
        } else {
            $env:PKI_ROOT_MODE = "external-hsm"
            $resumeHsmState = $true
        }
    } elseif ($meta.Count -gt 0) {
        $savedLabel = if ($meta["HSM_KEY_LABEL"]) { $meta["HSM_KEY_LABEL"] } else { "unknown" }
        Write-Host ""
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host "  ROOT CA ARCHITECTURE SELECTION                                      " -ForegroundColor Cyan
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host "  Saved HSM Config : External Root HSM metadata found (label: $savedLabel)"
        Write-Host "  - No (Default)   : Internal Vault Root CA (zero hardware; ML-DSA-65 / RSA-4096)."
        Write-Host "  - Yes            : External Identiv SmartCard-HSM Root CA (Vault runs pki_int/"
        Write-Host "                     ONLY; requires physical HSM + PIN once, then unplug)."
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        $reply = Read-Host "Use an external Root HSM to initialize this demo? [y/N]"
        $env:PKI_ROOT_MODE = if ($reply -match '^(y|yes)$') { "external-hsm" } else { "internal" }
    } else {
        Write-Host ""
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host "  ROOT CA ARCHITECTURE SELECTION                                      " -ForegroundColor Cyan
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host "  - No (Default) : Internal Vault Root CA (zero hardware; ML-DSA-65 / RSA-4096)."
        Write-Host "                   Fastest way to run the demo with no physical HSM required."
        Write-Host "  - Yes          : External Identiv SmartCard-HSM Root CA (offline Root of Trust)."
        Write-Host "                   Vault runs pki_int/ ONLY; requires physical HSM + PIN once,"
        Write-Host "                   then unplug the HSM for repeatable Day-2 runs."
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        $reply = Read-Host "Use an external Root HSM (e.g., Identiv SmartCard-HSM) to initialize this demo? [y/N]"
        $env:PKI_ROOT_MODE = if ($reply -match '^(y|yes)$') { "external-hsm" } else { "internal" }
    }
}

if ($env:PKI_ROOT_MODE -eq "external-hsm" -and $resumeHsmState) {
    Write-Host "Root CA Mode: External Identiv HSM (Resuming existing HSM-signed pki_int/ — HSM NOT required)" -ForegroundColor Green
} elseif ($env:PKI_ROOT_MODE -eq "external-hsm") {
    $env:VAULT_PERSIST_KEYS = "true"
    $existingMeta = if (Get-Command Import-HsmMetadata -ErrorAction SilentlyContinue) { Import-HsmMetadata } else { @{} }
    if (-not $hsmAction -and -not $forceReinit -and (Test-Path "config/vault-keys.txt") -and ($existingMeta.Count -gt 0) -and -not $NonInteractive) {
        $savedLabel = if ($existingMeta["HSM_KEY_LABEL"]) { $existingMeta["HSM_KEY_LABEL"] } else { "unknown" }
        Write-Host ""
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host "  EXTERNAL HSM MODE: Existing HSM-Backed Vault Detected               " -ForegroundColor Cyan
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host "  Current Root CA : External Identiv HSM (label: $savedLabel)" -ForegroundColor Green
        Write-Host "  Vault Storage   : Persisted Raft (pki_int/ Intermediate CA already signed)"
        Write-Host ""
        Write-Host "  === DAY-1 / KEY-CHANGE CEREMONIES (Physical HSM + PIN Required) ===" -ForegroundColor Yellow
        Write-Host "  1) Rotate Intermediate CA Only  [Keep Existing HSM Root CA]" -ForegroundColor Yellow
        Write-Host "     - Action : Wipes Vault, generates a new pki_int/ CSR, and signs it with"
        Write-Host "                your EXISTING HSM Root CA key (label: $savedLabel)."
        Write-Host "     - Impact : Root trust anchor stays unchanged; fresh SubCA issued."
        Write-Host "     - HSM    : REQUIRED (physical Identiv HSM + User PIN; no new HSM key)."
        Write-Host ""
        Write-Host "  2) Full Root CA + Intermediate CA Rotation  [New HSM Root Keypair]" -ForegroundColor Yellow
        Write-Host "     - Action : Generates a NEW non-exportable ECC P-384 Root CA keypair on"
        Write-Host "                the HSM (new label), updates .\hsm-root\root-ca.pem, wipes"
        Write-Host "                Vault, and signs a fresh pki_int/ Intermediate CA."
        Write-Host "     - Impact : Brand-new Root trust anchor; existing HSM keys are NEVER wiped."
        Write-Host "     - HSM    : REQUIRED (physical Identiv HSM + User PIN; uses a new key slot)."
        Write-Host ""
        Write-Host "  === DAY-2 OPERATIONS (Routine Runs — No HSM Required) ===" -ForegroundColor Green
        Write-Host "  3) Resume Existing HSM-Signed Stack  [Recommended]" -ForegroundColor Green
        Write-Host "     - Action : Unseals Vault and resumes automated leaf certificate rotation."
        Write-Host "     - Impact : Preserves Vault state & current Intermediate CA. No ceremony."
        Write-Host "     - HSM    : NOT required (keep physical HSM unplugged / air-gapped)."
        Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
        $hsmVaultChoice = Read-Host "Choice [1/2/3] (default: 3)"
        if ($hsmVaultChoice -eq "1") {
            $hsmAction = "existing"
            $forceReinit = $true
        } elseif ($hsmVaultChoice -eq "2") {
            $hsmAction = "new"
            $forceReinit = $true
        } else {
            $resumeHsmState = $true
        }
    }

    if ($resumeHsmState) {
        Write-Host "Root CA Mode: External Identiv HSM (Resuming existing HSM-signed pki_int/ — HSM NOT required)" -ForegroundColor Green
    } else {
        $forceReinit = $true
        Write-Host "Root CA Mode: External Identiv HSM (Vault runs pki_int/ ONLY; unseal state preserved for HSM-unplugged re-runs)" -ForegroundColor Cyan
        if (-not $hsmAction -and -not $NonInteractive) {
            $existingLabels = Get-HsmPublicKeyLabels
            $defaultChoice = "1"
            if (($existingLabels.Count -eq 0) -and -not (Test-Path ".\hsm-root\root-ca.pem")) {
                Write-Host "[!] No existing public keys found on the attached HSM and no .\hsm-root\root-ca.pem present." -ForegroundColor Yellow
                $defaultChoice = "2"
            }
            Write-Host ""
            Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
            Write-Host "  DAY-1 CEREMONY — EXTERNAL HSM ROOT CA: Choose Root Key Source       " -ForegroundColor Cyan
            Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
            Write-Host "  Vault will be cleanly initialized with pki_int/ ONLY (no pki/ Root mount)."
            Write-Host "  After this Day-1 ceremony, unplug the HSM for offline Day-2 operation."
            Write-Host ""
            Write-Host "  1) Use an EXISTING Root CA Key & Certificate on the HSM" -ForegroundColor Green
            Write-Host "     - Action : Signs a fresh Vault Intermediate CA (pki_int/) using a Root CA"
            Write-Host "                keypair already on the Identiv HSM + its public PEM cert."
            Write-Host "     - Impact : Keeps your existing Root trust anchor; writes NO new HSM key."
            Write-Host "     - HSM    : REQUIRED (physical Identiv HSM + User PIN for SubCA signing)."
            Write-Host ""
            Write-Host "  2) Initialize a NEW Root CA Keypair (ECC P-384) on the HSM" -ForegroundColor Yellow
            Write-Host "     - Action : Generates a new non-exportable ECC P-384 Root key on the HSM,"
            Write-Host "                self-signs .\hsm-root\root-ca.pem, then signs Vault's pki_int/."
            Write-Host "     - Impact : Creates a new Root trust anchor under a new key label (existing"
            Write-Host "                HSM keys are NEVER overwritten or erased)."
            Write-Host "     - HSM    : REQUIRED (physical Identiv HSM + User PIN for Root + SubCA)."
            Write-Host "----------------------------------------------------------------------" -ForegroundColor Cyan
            $choice = Read-Host "Choice [1/2] (default: $defaultChoice)"
            if ([string]::IsNullOrWhiteSpace($choice)) { $choice = $defaultChoice }
            $hsmAction = if ($choice -eq "2") { "new" } else { "existing" }
        }
        if (-not $hsmAction) { $hsmAction = "existing" }

        if ($hsmAction -eq "new") {
            if (-not $HsmKeyLabel -and -not $NonInteractive) {
                $existingLabels = Get-HsmPublicKeyLabels
                $suggestedLabel = "vaultpki-demo-root-p384"
                if ($existingLabels.Count -gt 0) {
                    Write-Host "Existing key labels on attached HSM:"
                    foreach ($lbl in $existingLabels) { Write-Host "  - $lbl" }
                    if ($existingLabels -contains $suggestedLabel) {
                        $suffix = 2
                        while ($existingLabels -contains "${suggestedLabel}-v${suffix}") {
                            $suffix++
                        }
                        $suggestedLabel = "${suggestedLabel}-v${suffix}"
                    }
                }
                $promptNewLabel = Read-Host "Enter NEW HSM Root CA key label [$suggestedLabel]"
                $HsmKeyLabel = if ($promptNewLabel) { $promptNewLabel } else { $suggestedLabel }
            }
            $initScript = Join-Path $PSScriptRoot "scripts\hsm\Init-HsmRoot.ps1"
            $initParams = @{}
            if ($HsmKeyLabel) { $initParams["KeyLabel"] = $HsmKeyLabel }
            & $initScript @initParams
        } else {
            $meta = Import-HsmMetadata
            if (-not $HsmKeyLabel -and -not $meta["HSM_KEY_LABEL"] -and -not $NonInteractive) {
                $labels = Get-HsmPublicKeyLabels
                Write-Host "Available public key labels on attached HSM:"
                if ($labels.Count -gt 0) {
                    foreach ($lbl in $labels) { Write-Host "  - $lbl" }
                } else {
                    Write-Host "  (none found on token)"
                }
                $promptLabel = Read-Host "Enter HSM Root CA key label [vaultpki-demo-root-p384]"
                $HsmKeyLabel = if ($promptLabel) { $promptLabel } else { "vaultpki-demo-root-p384" }
            }
            $defaultCert = if ($meta["HSM_ROOT_CERT"]) { $meta["HSM_ROOT_CERT"] } else { ".\hsm-root\root-ca.pem" }
            $resolvedCert = if ($HsmRootCert) { $HsmRootCert } else { $defaultCert }
            if (-not $HsmRootCert -and -not (Test-Path $resolvedCert) -and -not $NonInteractive) {
                $promptCert = Read-Host "Enter path to public Root CA PEM certificate [$resolvedCert]"
                $HsmRootCert = if ($promptCert) { $promptCert } else { $resolvedCert }
                $resolvedCert = $HsmRootCert
            }
            if (-not (Test-Path $resolvedCert)) {
                Write-Host "Error: Public Root CA certificate not found at $resolvedCert." -ForegroundColor Red
                Write-Host "If this HSM does not have a Root CA yet, re-run with '-HsmNew' (or choose option 2) to initialize one." -ForegroundColor Yellow
                Write-Host "Otherwise, pass '-HsmRootCert C:\path\to\root-ca.pem' pointing to your existing public Root CA cert." -ForegroundColor Yellow
                exit 1
            }
        }
    }
} else {
    Write-Host "Root CA Mode: Internal Vault Root CA (zero-hardware default)" -ForegroundColor Cyan
}

# Determine and validate image registry prefix
if ($RegistryPrefix) {
    $env:REGISTRY_PREFIX = $RegistryPrefix
} elseif (-not $env:REGISTRY_PREFIX) {
    $trustedPrefix = "oss.jsigroup.local:8080/virtual/docker-cache/"
    $trustedImage = "${trustedPrefix}hashicorp/vault:latest"
    $null = (& docker image inspect $trustedImage 2>$null)
    
    if ($LASTEXITCODE -eq 0) {
        Write-Host "Using locally cached images from trusted registry prefix: $trustedPrefix" -ForegroundColor Green
        $env:REGISTRY_PREFIX = $trustedPrefix
    } else {
        $null = (& docker manifest inspect $trustedImage 2>&1)
        if ($LASTEXITCODE -ne 0) {
            $null = (& docker manifest inspect --insecure $trustedImage 2>&1)
        }
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Verified trusted registry: $trustedPrefix" -ForegroundColor Green
            $env:REGISTRY_PREFIX = $trustedPrefix
        } else {
            Write-Host "[!] Note: Images not pullable from trusted registry '$trustedPrefix'." -ForegroundColor Yellow
            Write-Host "    Gracefully falling back to Docker Hub upstream images." -ForegroundColor Yellow
            $env:REGISTRY_PREFIX = ""
        }
    }
}

Write-Host "Stopping any existing containers and cleaning volumes..." -ForegroundColor Yellow
Invoke-Compose down -v

# Clean leftover raft storage and ephemeral certs when resetting (always preserving .\hsm-root\)
if ($forceReinit) {
    Remove-Item -Path "data/*" -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "certs/*" -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "agent/roleid", "agent/secretid", "config/vault-keys.txt" -Force -ErrorAction SilentlyContinue
} elseif (-not (Test-Path "config/vault-keys.txt") -and (Test-Path "data")) {
    Remove-Item -Path "data/*" -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "certs/*" -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "agent/roleid", "agent/secretid" -Force -ErrorAction SilentlyContinue
}
New-Item -ItemType Directory -Force -Path "certs/ceremony", "hsm-root" | Out-Null

Write-Host "Spinning up the Vault PKI stack..." -ForegroundColor Yellow
Invoke-Compose up -d

Write-Host "Waiting for Vault initialization and PKI configuration..." -ForegroundColor Yellow
$waitCount = 0
$initSuccess = $false

while ($waitCount -lt $MaxWaitSeconds) {
    $status = (& docker inspect -f '{{.State.Status}}' vault-init 2>$null)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($status)) {
        $status = "not-found"
    } else {
        $status = $status.Trim()
    }

    if ($status -eq "exited") {
        $exitCodeRaw = (& docker inspect -f '{{.State.ExitCode}}' vault-init 2>$null)
        $exitCode = [int]($exitCodeRaw.Trim())
        if ($exitCode -eq 0) {
            $initSuccess = $true
            break
        } else {
            Write-Host ""
            Write-Host "vault-init service failed with exit code $exitCode" -ForegroundColor Red
            Write-Host "Showing vault-init logs:" -ForegroundColor Yellow
            & docker logs vault-init
            exit 1
        }
    } elseif ($status -eq "not-found") {
        Write-Host ""
        Write-Host "Error: vault-init container not found." -ForegroundColor Red
        exit 1
    }

    Start-Sleep -Seconds 1
    $waitCount++
    Write-Host -NoNewline "."
}
Write-Host ""

if (-not $initSuccess) {
    Write-Host "Error: Timeout waiting for vault-init to complete." -ForegroundColor Red
    exit 1
}

if ($env:PKI_ROOT_MODE -eq "external-hsm" -and -not $resumeHsmState -and (Test-Path "certs/ceremony/intermediate.csr") -and (Test-Path "certs/ceremony/ceremony-token")) {
    Write-Host "Starting External HSM Intermediate CA Signing Ceremony..." -ForegroundColor Yellow
    $signScript = Join-Path $PSScriptRoot "scripts\hsm\Sign-IntermediateHsm.ps1"
    $signParams = @{}
    if ($HsmKeyLabel) { $signParams["KeyLabel"] = $HsmKeyLabel }
    if ($HsmRootCert) { $signParams["RootCert"] = $HsmRootCert }
    & $signScript @signParams

    Write-Host "Restarting vault-agent to issue initial NGINX certificate from HSM-rooted pki_int/..." -ForegroundColor Yellow
    Invoke-Compose restart vault-agent | Out-Null
} elseif ($env:PKI_ROOT_MODE -eq "external-hsm" -and $resumeHsmState) {
    Write-Host "Vault unsealed with existing HSM-signed Intermediate CA (pki_int/). External HSM was NOT needed." -ForegroundColor Green
}

Write-Host "Initialization complete!" -ForegroundColor Green
Write-Host "Current container status:" -ForegroundColor Cyan
& docker ps --filter name=vault- --filter name=demo-nginx --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"

Write-Host "`nDemo stack is running and healthy!" -ForegroundColor Green
Write-Host "Root CA Mode:                      " -NoNewline -ForegroundColor Cyan
Write-Host "$($env:PKI_ROOT_MODE)" -ForegroundColor Yellow
Write-Host "Access the monitoring dashboard at: " -NoNewline -ForegroundColor Cyan
Write-Host "http://127.0.0.1:8080" -ForegroundColor Yellow
Write-Host "Access secure NGINX endpoint at:    " -NoNewline -ForegroundColor Cyan
Write-Host "https://127.0.0.1:8443" -ForegroundColor Yellow
Write-Host "Watch rotation logs with:          " -NoNewline -ForegroundColor Cyan
Write-Host ".\scripts\pki\watch-rotation.ps1 (or ./scripts/pki/watch-rotation.sh)" -ForegroundColor Yellow
Write-Host "Check generated certificate with:  " -NoNewline -ForegroundColor Cyan
Write-Host ".\scripts\pki\check-cert.ps1 (or ./scripts/pki/check-cert.sh)" -ForegroundColor Yellow
Write-Host "======================================================" -ForegroundColor Cyan

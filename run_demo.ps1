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
        Write-Host "[Existing HSM-Backed Vault Detected] Intermediate CA (pki_int/) is already signed by external HSM Root (label: $savedLabel)." -ForegroundColor Green
        Write-Host "You do NOT need the Identiv HSM plugged in to re-run this demo." -ForegroundColor Cyan
        Write-Host "  1) Resume with EXISTING HSM-signed Intermediate CA (HSM NOT required — Day-2 operation)"
        Write-Host "  2) Perform a KEY CHANGE / fresh re-initialization (requires physical Identiv HSM + PIN)"
        Write-Host "  3) Reset to internal Vault Root CA (zero-HSM mode)"
        $rerunChoice = Read-Host "Choice [1/2/3] (default: 1)"
        if ($rerunChoice -eq "2") {
            $env:PKI_ROOT_MODE = "external-hsm"
            $forceReinit = $true
        } elseif ($rerunChoice -eq "3") {
            $env:PKI_ROOT_MODE = "internal"
            $forceReinit = $true
        } else {
            $env:PKI_ROOT_MODE = "external-hsm"
            $resumeHsmState = $true
        }
    } elseif ($meta.Count -gt 0) {
        $savedLabel = if ($meta["HSM_KEY_LABEL"]) { $meta["HSM_KEY_LABEL"] } else { "unknown" }
        Write-Host "An existing External Root HSM config was found (label: $savedLabel)." -ForegroundColor Cyan
        $reply = Read-Host "Do you have an existing Root HSM you would like to use to initialize this demo? [y/N]"
        $env:PKI_ROOT_MODE = if ($reply -match '^(y|yes)$') { "external-hsm" } else { "internal" }
    } else {
        $reply = Read-Host "Do you have an external Root HSM (e.g., Identiv SmartCard-HSM) you would like to use to initialize this demo? [y/N]"
        $env:PKI_ROOT_MODE = if ($reply -match '^(y|yes)$') { "external-hsm" } else { "internal" }
    }
}

if ($env:PKI_ROOT_MODE -eq "external-hsm" -and $resumeHsmState) {
    Write-Host "Root CA Mode: External Identiv HSM (Resuming existing HSM-signed pki_int/ — HSM NOT required)" -ForegroundColor Green
} elseif ($env:PKI_ROOT_MODE -eq "external-hsm") {
    $env:VAULT_PERSIST_KEYS = "true"
    Write-Host "Root CA Mode: External Identiv HSM (Vault runs pki_int/ ONLY; unseal state preserved for HSM-unplugged re-runs)" -ForegroundColor Cyan
    if (-not $hsmAction -and -not $NonInteractive) {
        Write-Host "Select External HSM Root CA action:"
        Write-Host "  1) Use an EXISTING Root CA key & certificate on the HSM"
        Write-Host "  2) Initialize a NEW Root CA keypair (ECC P-384) & self-signed cert on the HSM"
        $choice = Read-Host "Choice [1/2] (default: 1)"
        $hsmAction = if ($choice -eq "2") { "new" } else { "existing" }
    }
    if (-not $hsmAction) { $hsmAction = "existing" }

    if ($hsmAction -eq "new") {
        $initScript = Join-Path $PSScriptRoot "scripts\hsm\Init-HsmRoot.ps1"
        $initParams = @{}
        if ($HsmKeyLabel) { $initParams["KeyLabel"] = $HsmKeyLabel }
        & $initScript @initParams
    } else {
        $meta = Import-HsmMetadata
        if (-not $HsmKeyLabel -and -not $meta["HSM_KEY_LABEL"] -and -not $NonInteractive) {
            $labels = Get-HsmPublicKeyLabels
            if ($labels.Count -gt 0) {
                Write-Host "Available public key labels on attached HSM:"
                foreach ($lbl in $labels) { Write-Host "  - $lbl" }
            }
            $promptLabel = Read-Host "Enter HSM Root CA key label [vaultpki-demo-root-p384]"
            $HsmKeyLabel = if ($promptLabel) { $promptLabel } else { "vaultpki-demo-root-p384" }
        }
        $defaultCert = if ($meta["HSM_ROOT_CERT"]) { $meta["HSM_ROOT_CERT"] } else { ".\hsm-root\root-ca.pem" }
        if (-not $HsmRootCert -and -not (Test-Path $defaultCert) -and -not $NonInteractive) {
            $promptCert = Read-Host "Enter path to public Root CA PEM certificate [.\hsm-root\root-ca.pem]"
            $HsmRootCert = if ($promptCert) { $promptCert } else { ".\hsm-root\root-ca.pem" }
        }
    }
} else {
    Write-Host "Root CA Mode: Internal Vault Root CA (zero-hardware default)" -ForegroundColor Cyan
}

# Determine and validate image registry prefix
if ($RegistryPrefix) {
    $env:REGISTRY_PREFIX = $RegistryPrefix
} elseif (-not $env:REGISTRY_PREFIX) {
    $trustedPrefix = "oss.jsigroup.local:8080/"
    $trustedImage = "${trustedPrefix}hashicorp/vault:latest"
    $null = (& docker image inspect $trustedImage 2>$null)
    
    if ($LASTEXITCODE -eq 0) {
        Write-Host "Using locally cached images from trusted registry prefix: $trustedPrefix" -ForegroundColor Green
        $env:REGISTRY_PREFIX = $trustedPrefix
    } else {
        $null = (& docker manifest inspect $trustedImage 2>&1)
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Verified trusted registry: $trustedPrefix" -ForegroundColor Green
            $env:REGISTRY_PREFIX = $trustedPrefix
        } else {
            Write-Host "[!] Note: Images not found on trusted registry 'oss.jsigroup.local:8080'." -ForegroundColor Yellow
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

if ($env:PKI_ROOT_MODE -eq "external-hsm" -and -not $resumeHsmState -and (Test-Path "certs/ceremony/intermediate.csr")) {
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

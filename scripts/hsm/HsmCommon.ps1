<#
.SYNOPSIS
    Shared PKCS#11 / Identiv SmartCard-HSM helpers for Windows PowerShell (5.1+ / pwsh).
#>

$script:HsmRootDir = ".\hsm-root"
$script:HsmMetadataFile = Join-Path $script:HsmRootDir "hsm-metadata.env"
$script:HsmDefaultKeyLabel = "vaultpki-demo-root-p384"
$script:HsmDefaultTokenLabel = "SmartCard-HSM"

function Resolve-Pkcs11Module {
    if ($env:PKCS11_MODULE -and (Test-Path $env:PKCS11_MODULE)) {
        return $env:PKCS11_MODULE
    }
    $candidates = @(
        "C:\Program Files\OpenSC Project\OpenSC\pkcs11\opensc-pkcs11.dll",
        "C:\Program Files (x86)\OpenSC Project\OpenSC\pkcs11\opensc-pkcs11.dll",
        "/usr/lib64/opensc-pkcs11.so",
        "/Library/OpenSC/lib/opensc-pkcs11.so",
        "/opt/homebrew/lib/opensc-pkcs11.so"
    )
    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) {
            return $candidate
        }
    }
    return $null
}

function Resolve-HsmTool {
    param(
        [Parameter(Mandatory = $true)][string]$ToolName,
        [string[]]$ExtraPaths = @()
    )
    $cmd = Get-Command $ToolName -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    foreach ($p in $ExtraPaths) {
        if (Test-Path $p) {
            return $p
        }
    }
    return $null
}

function Resolve-OpenScTool {
    return Resolve-HsmTool -ToolName "opensc-tool" -ExtraPaths @(
        "C:\Program Files\OpenSC Project\OpenSC\tools\opensc-tool.exe",
        "C:\Program Files (x86)\OpenSC Project\OpenSC\tools\opensc-tool.exe"
    )
}

function Resolve-Pkcs11Tool {
    return Resolve-HsmTool -ToolName "pkcs11-tool" -ExtraPaths @(
        "C:\Program Files\OpenSC Project\OpenSC\tools\pkcs11-tool.exe",
        "C:\Program Files (x86)\OpenSC Project\OpenSC\tools\pkcs11-tool.exe"
    )
}

function Resolve-GnutlsCerttool {
    $candidates = @()
    if ($env:GNUTLS_CERTTOOL) { $candidates += $env:GNUTLS_CERTTOOL }
    foreach ($name in @("gnutls-certtool", "certtool")) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd) { $candidates += $cmd.Source }
    }
    $candidates += @(
        "C:\msys64\ucrt64\bin\certtool.exe",
        "C:\msys64\mingw64\bin\certtool.exe",
        "C:\Program Files\GnuTLS\bin\certtool.exe"
    )
    foreach ($bin in $candidates) {
        if ($bin -and (Test-Path $bin)) {
            try {
                $ver = & $bin --version 2>&1 | Out-String
                if ($ver -match "GnuTLS") {
                    return $bin
                }
            } catch {
                continue
            }
        }
    }
    return $null
}

function Resolve-OpenSsl {
    return Resolve-HsmTool -ToolName "openssl" -ExtraPaths @(
        "C:\Program Files\Git\usr\bin\openssl.exe",
        "C:\Program Files\OpenSSL-Win64\bin\openssl.exe"
    )
}

function Test-HsmReader {
    $opensc = Resolve-OpenScTool
    if (-not $opensc) { return $null }
    try {
        $lines = & $opensc -l 2>$null
        foreach ($line in $lines) {
            if ($line -match '^\s*\d+\s+Yes\s+(.+)$') {
                return $Matches[1].Trim()
            }
        }
    } catch {
        return $null
    }
    return $null
}

function Assert-HsmTools {
    $missing = @()
    if (-not (Resolve-OpenScTool)) { $missing += "opensc-tool" }
    if (-not (Resolve-Pkcs11Tool)) { $missing += "pkcs11-tool" }
    if (-not (Resolve-GnutlsCerttool)) { $missing += "certtool (GnuTLS)" }
    if (-not (Resolve-OpenSsl)) { $missing += "openssl" }
    if (-not (Resolve-Pkcs11Module)) { $missing += "opensc-pkcs11.dll" }

    if ($missing.Count -gt 0) {
        Write-Host "Error: Missing required Windows HSM host tools: $($missing -join ', ')" -ForegroundColor Red
        Write-Host "  Install OpenSC : winget install OpenSCProject.OpenSC" -ForegroundColor Yellow
        Write-Host "  Install GnuTLS : winget install MSYS2.MSYS2  (then: pacman -S mingw-w64-ucrt-x86_64-gnutls)" -ForegroundColor Yellow
        Write-Host "  Install OpenSSL: winget install ShiningLight.OpenSSL.Light (or Git for Windows)" -ForegroundColor Yellow
        throw "Required HSM tools are not installed."
    }
}

function Get-HsmTokenField {
    param([Parameter(Mandatory = $true)][string]$FieldName)
    $pkcs11Tool = Resolve-Pkcs11Tool
    $module = Resolve-Pkcs11Module
    if (-not $pkcs11Tool -or -not $module) { return $null }
    $lines = & $pkcs11Tool --module $module -L 2>$null
    foreach ($line in $lines) {
        if ($line -match "^\s*$([regex]::Escape($FieldName))\s*:\s*(.+)$") {
            return $Matches[1].Trim()
        }
    }
    return $null
}

function Get-HsmPublicKeyLabels {
    $pkcs11Tool = Resolve-Pkcs11Tool
    $module = Resolve-Pkcs11Module
    if (-not $pkcs11Tool -or -not $module) { return @() }
    $labels = @()
    $lines = & $pkcs11Tool --module $module -O --type pubkey 2>$null
    foreach ($line in $lines) {
        if ($line -match '^\s*label:\s*(.+)$') {
            $labels += $Matches[1].Trim()
        }
    }
    return $labels
}

function Import-HsmMetadata {
    param([string]$Path = $script:HsmMetadataFile)
    $meta = @{}
    if (-not (Test-Path $Path)) { return $meta }
    $allowed = @("HSM_KEY_LABEL", "HSM_TOKEN_LABEL", "HSM_TOKEN_SERIAL", "HSM_PKCS11_URI", "HSM_ROOT_CERT")
    foreach ($line in (Get-Content -Path $Path -Encoding UTF8)) {
        if ($line -match '^([A-Z0-9_]+)=(.*)$') {
            $k = $Matches[1]
            $v = $Matches[2].Trim()
            if ($allowed -contains $k) {
                $meta[$k] = $v
            }
        }
    }
    return $meta
}

function Set-OwnerOnlyAcl {
    param([Parameter(Mandatory = $true)][string]$FilePath)
    if ($IsWindows -or $env:OS -eq "Windows_NT") {
        $icacls = Get-Command icacls -ErrorAction SilentlyContinue
        if ($icacls -and (Test-Path $FilePath)) {
            $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            & icacls $FilePath /inheritance:r /grant:r "${user}:(R,W)" 2>&1 | Out-Null
        }
    }
}

function Read-HsmPinPlaintext {
    if ($env:GNUTLS_PIN) {
        return $env:GNUTLS_PIN
    }
    $sec = Read-Host -Prompt "Enter Identiv SmartCard-HSM User PIN" -AsSecureString
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try {
        $plain = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    if ([string]::IsNullOrEmpty($plain)) {
        throw "Empty PIN provided."
    }
    return $plain
}

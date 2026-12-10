<#
.SYNOPSIS
    Optional Windows operator ceremony: issue or renew a 180-day signed Root CA CRL
    directly from the external Identiv SmartCard-HSM.
#>
[CmdletBinding()]
param(
    [string]$KeyLabel = "",
    [string]$TokenLabel = "",
    [string]$RootCert = "",
    [int]$CrlDays = 180,
    [string]$OutCrl = ".\hsm-root\root-ca.crl"
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "HsmCommon.ps1")

Assert-HsmTools
$meta = Import-HsmMetadata

if (-not $KeyLabel) { $KeyLabel = if ($meta["HSM_KEY_LABEL"]) { $meta["HSM_KEY_LABEL"] } else { $script:HsmDefaultKeyLabel } }
if (-not $RootCert) { $RootCert = if ($meta["HSM_ROOT_CERT"]) { $meta["HSM_ROOT_CERT"] } else { Join-Path $script:HsmRootDir "root-ca.pem" } }

if (-not (Test-Path $RootCert)) {
    throw "Public Root CA certificate not found at $RootCert."
}

$pkcs11Lib = Resolve-Pkcs11Module
$certtool = Resolve-GnutlsCerttool

if (-not (Test-HsmReader)) {
    throw "No smartcard/HSM detected. Please plug in your Identiv SmartCard-HSM."
}

if (-not $TokenLabel) {
    $TokenLabel = if ($meta["HSM_TOKEN_LABEL"]) { $meta["HSM_TOKEN_LABEL"] } else { Get-HsmTokenField -FieldName "token label" }
    if (-not $TokenLabel) { $TokenLabel = $script:HsmDefaultTokenLabel }
}

$privKeyUri = "pkcs11:token=$TokenLabel;object=$KeyLabel;type=private"
$pin = Read-HsmPinPlaintext
$tmplFile = [System.IO.Path]::GetTempFileName()

try {
    $env:GNUTLS_PIN = $pin
    $crlNum = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    @(
        "crl_next_update = $CrlDays",
        "crl_number = $crlNum"
    ) | Set-Content -Path $tmplFile -Encoding ASCII

    $outDir = Split-Path -Parent $OutCrl
    if ($outDir) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }

    & $certtool --generate-crl --provider $pkcs11Lib --load-ca-certificate $RootCert --load-ca-privkey $privKeyUri --template $tmplFile --hash sha384 --outfile $OutCrl
    if ($LASTEXITCODE -ne 0) { throw "certtool generate-crl failed with exit code $LASTEXITCODE" }
} finally {
    Remove-Item Env:GNUTLS_PIN -ErrorAction SilentlyContinue
    $pin = $null
    if (Test-Path $tmplFile) { Remove-Item -Path $tmplFile -Force -ErrorAction SilentlyContinue }
}

Write-Host "Signed Root CA CRL written to $OutCrl (valid $CrlDays days)." -ForegroundColor Green
Write-Host ">>> Please unplug your Identiv HSM when finished. <<<" -ForegroundColor Yellow

<#
.SYNOPSIS
    One-time Windows operator ceremony: initialize a non-exportable ECC P-384 Root CA keypair
    and self-signed Root CA certificate on an external Identiv SmartCard-HSM.
#>
[CmdletBinding()]
param(
    [string]$KeyLabel = "vaultpki-demo-root-p384",
    [string]$CommonName = "VaultPKI Demo External HSM Root CA",
    [string]$Organization = "VaultPKI Demo",
    [int]$ExpirationDays = 3650,
    [string]$KeyId = ""
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "HsmCommon.ps1")

Assert-HsmTools

$pkcs11Lib = Resolve-Pkcs11Module
$pkcs11Tool = Resolve-Pkcs11Tool
$certtool = Resolve-GnutlsCerttool
$openssl = Resolve-OpenSsl

$reader = Test-HsmReader
if (-not $reader) {
    throw "No smartcard/HSM detected. Please plug in your Identiv SmartCard-HSM and try again."
}

$tokenLabel = Get-HsmTokenField -FieldName "token label"
if (-not $tokenLabel) { $tokenLabel = $script:HsmDefaultTokenLabel }
$tokenSerial = Get-HsmTokenField -FieldName "serial num"
if (-not $tokenSerial) { $tokenSerial = "unknown" }

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  External HSM Root CA Initialization Ceremony (Windows)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Reader       : $reader"
Write-Host "  Token Label  : $tokenLabel"
Write-Host "  Token Serial : $tokenSerial"
Write-Host "  Key Label    : $KeyLabel"
Write-Host "  Algorithm    : ECC P-384 (secp384r1 / SHA384withECDSA)"
Write-Host "  Validity     : $ExpirationDays days"
Write-Host "============================================================" -ForegroundColor Cyan

$existingLabels = Get-HsmPublicKeyLabels
if ($existingLabels -contains $KeyLabel) {
    throw "Key label '$KeyLabel' already exists on token '$tokenLabel'. Use a different -KeyLabel or run Sign-IntermediateHsm.ps1 to reuse it."
}

if (-not $KeyId) {
    $bytes = New-Object byte[] 2
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $KeyId = ($bytes | ForEach-Object { $_.ToString("x2") }) -join ""
}

$pin = Read-HsmPinPlaintext
$tmplFile = [System.IO.Path]::GetTempFileName()
try {
    $env:GNUTLS_PIN = $pin

    Write-Host "[1/3] Generating non-exportable ECC P-384 keypair inside SmartCard-HSM..." -ForegroundColor Yellow
    & $pkcs11Tool --module $pkcs11Lib --login --pin $pin --keypairgen --key-type "EC:secp384r1" --id $KeyId --label $KeyLabel
    if ($LASTEXITCODE -ne 0) { throw "pkcs11-tool keypairgen failed with exit code $LASTEXITCODE" }

    New-Item -ItemType Directory -Force -Path $script:HsmRootDir | Out-Null
    $rootCertPath = Join-Path $script:HsmRootDir "root-ca.pem"
    $privKeyUri = "pkcs11:token=$tokenLabel;object=$KeyLabel;type=private"

    @(
        "organization = `"$Organization`"",
        "cn = `"$CommonName`"",
        "expiration_days = $ExpirationDays",
        "ca",
        "cert_signing_key",
        "crl_signing_key"
    ) | Set-Content -Path $tmplFile -Encoding ASCII

    Write-Host "[2/3] Self-signing Root CA certificate directly on the HSM..." -ForegroundColor Yellow
    & $certtool --generate-self-signed --provider $pkcs11Lib --load-privkey $privKeyUri --template $tmplFile --hash sha384 --outfile $rootCertPath
    if ($LASTEXITCODE -ne 0) { throw "certtool self-sign failed with exit code $LASTEXITCODE" }

    Write-Host "[3/3] Saving non-secret HSM metadata to $($script:HsmMetadataFile)..." -ForegroundColor Yellow
    @(
        "HSM_KEY_LABEL=$KeyLabel",
        "HSM_TOKEN_LABEL=$tokenLabel",
        "HSM_TOKEN_SERIAL=$tokenSerial",
        "HSM_PKCS11_URI=$privKeyUri",
        "HSM_ROOT_CERT=$rootCertPath"
    ) | Set-Content -Path $script:HsmMetadataFile -Encoding UTF8
    Set-OwnerOnlyAcl -FilePath $script:HsmMetadataFile

    Write-Host "`nExternal HSM Root CA initialized successfully!" -ForegroundColor Green
    Write-Host "  Public Root CA Cert : $rootCertPath"
    Write-Host "  Metadata File       : $($script:HsmMetadataFile)"
    & $openssl x509 -in $rootCertPath -noout -subject -fingerprint -sha256
} finally {
    Remove-Item Env:GNUTLS_PIN -ErrorAction SilentlyContinue
    $pin = $null
    if (Test-Path $tmplFile) { Remove-Item -Path $tmplFile -Force -ErrorAction SilentlyContinue }
}

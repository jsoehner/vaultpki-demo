<#
.SYNOPSIS
    Interactive Windows operator ceremony: sign Vault's pki_int Intermediate CA CSR using
    the external Identiv SmartCard-HSM Root CA key and import the signed bundle into Vault.
#>
[CmdletBinding()]
param(
    [string]$KeyLabel = "",
    [string]$TokenLabel = "",
    [string]$RootCert = "",
    [string]$CsrPath = ".\certs\ceremony\intermediate.csr",
    [int]$ExpirationDays = 1825
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "HsmCommon.ps1")

Assert-HsmTools

$meta = Import-HsmMetadata
if (-not $KeyLabel) { $KeyLabel = if ($meta["HSM_KEY_LABEL"]) { $meta["HSM_KEY_LABEL"] } else { $script:HsmDefaultKeyLabel } }
if (-not $RootCert) { $RootCert = if ($meta["HSM_ROOT_CERT"]) { $meta["HSM_ROOT_CERT"] } else { Join-Path $script:HsmRootDir "root-ca.pem" } }

$ceremonyDir = Split-Path -Parent $CsrPath
$tokenFile = Join-Path $ceremonyDir "ceremony-token"

if (-not (Test-Path $CsrPath)) {
    throw "Intermediate CSR not found at $CsrPath. Run vault-init in PKI_ROOT_MODE=external-hsm first."
}
if (-not (Test-Path $tokenFile)) {
    throw "Ephemeral ceremony token not found at $tokenFile. Use '.\run_demo.ps1 -Resume' for Day-2 runs or '.\run_demo.ps1 -ReinitHsm' for a fresh ceremony."
}
if (-not (Test-Path $RootCert)) {
    throw "Public Root CA certificate not found at $RootCert. Run .\scripts\hsm\Init-HsmRoot.ps1 or pass -RootCert."
}

$pkcs11Lib = Resolve-Pkcs11Module
$certtool = Resolve-GnutlsCerttool
$openssl = Resolve-OpenSsl

$reader = Test-HsmReader
if (-not $reader) {
    throw "No smartcard/HSM detected. Please plug in your Identiv SmartCard-HSM and try again."
}

if (-not $TokenLabel) {
    $TokenLabel = if ($meta["HSM_TOKEN_LABEL"]) { $meta["HSM_TOKEN_LABEL"] } else { Get-HsmTokenField -FieldName "token label" }
    if (-not $TokenLabel) { $TokenLabel = $script:HsmDefaultTokenLabel }
}

$privKeyUri = "pkcs11:token=$TokenLabel;object=$KeyLabel;type=private"
$csrSubject = (& $openssl req -in $CsrPath -noout -subject 2>&1 | Out-String).Trim()

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  External HSM Intermediate CA Signing Ceremony (Windows)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Reader         : $reader"
Write-Host "  Token Label    : $TokenLabel"
Write-Host "  Root Key Label : $KeyLabel"
Write-Host "  Root CA Cert   : $RootCert"
Write-Host "  Intermediate   : $CsrPath"
Write-Host "  CSR Subject    : $csrSubject"
Write-Host "  Validity       : $ExpirationDays days (CA:TRUE, pathLen=0)"
Write-Host "============================================================" -ForegroundColor Cyan

$pin = Read-HsmPinPlaintext
$tmplFile = [System.IO.Path]::GetTempFileName()
$intermediateCert = Join-Path $ceremonyDir "intermediate.cert.pem"
$intermediateBundle = Join-Path $ceremonyDir "intermediate-bundle.pem"

try {
    $env:GNUTLS_PIN = $pin

    @(
        "expiration_days = $ExpirationDays",
        "ca",
        "path_len = 0",
        "cert_signing_key",
        "crl_signing_key"
    ) | Set-Content -Path $tmplFile -Encoding ASCII

    New-Item -ItemType Directory -Force -Path $script:HsmRootDir | Out-Null
    @{ hsmOnline = $true; keyLabel = $KeyLabel; updatedAt = (Get-Date).ToUniversalTime().ToString("o") } | ConvertTo-Json -Compress | Set-Content -Path (Join-Path $script:HsmRootDir "hsm-status.json") -Encoding UTF8

    Write-Host "[1/4] Signing Intermediate CA CSR directly on the Identiv HSM..." -ForegroundColor Yellow
    & $certtool --generate-certificate --provider $pkcs11Lib --load-request $CsrPath --load-ca-certificate $RootCert --load-ca-privkey $privKeyUri --template $tmplFile --hash sha384 --outfile $intermediateCert
    if ($LASTEXITCODE -ne 0) { throw "certtool sign-intermediate failed with exit code $LASTEXITCODE" }
} finally {
    Remove-Item Env:GNUTLS_PIN -ErrorAction SilentlyContinue
    $pin = $null
    if (Test-Path $tmplFile) { Remove-Item -Path $tmplFile -Force -ErrorAction SilentlyContinue }
}

Write-Host "[2/4] Verifying signed Intermediate CA against External HSM Root CA..." -ForegroundColor Yellow
& $openssl verify -CAfile $RootCert $intermediateCert
if ($LASTEXITCODE -ne 0) { throw "OpenSSL chain verification failed." }

$bundleContent = (Get-Content -Path $intermediateCert -Raw) + "`n" + (Get-Content -Path $RootCert -Raw)
Set-Content -Path $intermediateBundle -Value $bundleContent -Encoding ASCII

Write-Host "[3/4] Importing signed Intermediate CA bundle into Vault (pki_int/)..." -ForegroundColor Yellow
if (-not (Test-Path $tokenFile)) {
    throw "Ephemeral ceremony token not found at $tokenFile."
}
$vaultCmd = @'
set -e
VAULT_TOKEN="$(tr -d '\r\n' < /vault/ceremony/ceremony-token)"
export VAULT_TOKEN
vault write pki_int/intermediate/set-signed certificate=@/vault/ceremony/intermediate-bundle.pem
vault write pki_int/config/urls issuing_certificates="http://vault:8200/v1/pki_int/ca" crl_distribution_points="http://vault:8200/v1/pki_int/crl" ocsp_servers="http://vault:8200/v1/pki_int/ocsp"
vault write pki_int/roles/web-server allowed_domains="example.com" allow_subdomains=true max_ttl=8760h key_type=ec key_bits=256 require_cn=true allow_ip_sans=true server_flag=true client_flag=false
vault token revoke -self >/dev/null 2>&1 || true
'@

& docker exec -e "VAULT_ADDR=http://127.0.0.1:8200" vault-pki-demo sh -c $vaultCmd
if ($LASTEXITCODE -ne 0) { throw "Failed to import signed intermediate certificate into Vault." }

Write-Host "[4/4] Cleaning up ephemeral ceremony artifacts..." -ForegroundColor Yellow
Remove-Item -Path $tokenFile, $CsrPath -Force -ErrorAction SilentlyContinue
@{ hsmOnline = $false; keyLabel = $KeyLabel; updatedAt = (Get-Date).ToUniversalTime().ToString("o") } | ConvertTo-Json -Compress | Set-Content -Path (Join-Path $script:HsmRootDir "hsm-status.json") -Encoding UTF8

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Signing Ceremony Complete!" -ForegroundColor Green
Write-Host "  Vault pki_int/ is now active with your External HSM Root." -ForegroundColor Green
Write-Host "  Vault has NO pki/ root mount and NO access to the Root key." -ForegroundColor Green
Write-Host ""
Write-Host "  >>> PLEASE PHYSICALLY UNPLUG YOUR IDENTIV HSM NOW <<<" -ForegroundColor Yellow
Write-Host "============================================================" -ForegroundColor Green

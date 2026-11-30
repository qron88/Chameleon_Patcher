<#
.SYNOPSIS
  Explicitly trusts the driver-patch signing certificate on THIS machine.

.DESCRIPTION
  Kept deliberately separate from setup.exe / setup.cfg - this changes what your machine treats
  as a trusted certificate authority, machine-wide, for everything, not just this driver. That
  should be something you consciously run and see happen, not a side effect of installing a
  graphics driver. Nothing else in this toolkit calls this automatically.

  WHICH STORES, AND WHY:

    Root             Required. A self-signed certificate IS its own root, so this is what makes
                     the signature chain at all.
    TrustedPublisher Optional but recommended. Without it, installing the driver pops a
                     "Would you like to install this device software?" trust prompt; with it,
                     Windows already considers the publisher trusted and installs quietly.

  This deliberately no longer writes to the intermediate "CA" store. Earlier versions of this
  script did, but for a self-signed certificate there is no intermediate to chain through - the
  Root entry is what does the work, so the CA copy was a redundant second trusted-authority
  entry with no benefit. If a previous run put one there, Remove-DriverPatchCert.ps1 cleans it up.

  Requires an elevated PowerShell session (writing machine trust stores needs admin rights).

.PARAMETER CerPath
  Path to the certificate to trust. Defaults to the certificate the pipeline signs with: among
  the .cer files in the "Certificates" folder next to "Scripts" (DriverPatchSigning_<thumbprint>.cer
  newest first, then the legacy DriverPatchSigning.cer), the first whose private key is in
  Cert:\CurrentUser\My - or, when no key is here, simply the first that exists. No key being
  here is the normal case since 1.3.0 (a one-time key is deleted after signing), and the newest
  .cer is then the certificate of the most recent run.

.PARAMETER SkipTrustedPublisher
  Only add the Root entry. You will get a device-software trust prompt during install.

.PARAMETER KeepOlderTrustedCerts
  Do not remove the older project certificates from Root and TrustedPublisher. By default,
  trusting a certificate here replaces them: with one-time keys every package has its own
  certificate, and without this each one would stay behind as one more self-signed root. Only
  certificates that pass the project identity check (self-signed, Code Signing, not a CA, project
  subject) are removed, they are listed before you confirm, and a package signed with a removed
  certificate can no longer be installed until that certificate is trusted again.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [string]$CerPath,
    [switch]$SkipTrustedPublisher,
    [switch]$KeepOlderTrustedCerts
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot "PatchToolDiscovery.ps1")

# $PSScriptRoot is unreliable inside a param() default value when this script is launched as a
# fresh process (powershell.exe -File ..., e.g. double-clicked or run via "Run with PowerShell")
# - confirmed empty there even though it's reliably set by this point in the script body. This
# script is specifically meant to be run standalone/directly, so this would otherwise bite real
# usage every time.
if (-not $CerPath) {
    # The same candidate order the pipeline signs with. On the machine that signs, the certificate
    # to trust is the one whose key is here - not merely the newest or the legacy-named file, which
    # can be an older certificate the pipeline no longer uses. On a machine without the key (the
    # target PC, with only the .cer files copied over) the first existing candidate is used.
    $existing = @(Get-SigningCerCandidates -CertificatesDir (Join-Path (Split-Path $PSScriptRoot -Parent) "Certificates") |
        Where-Object { Test-Path -LiteralPath $_ })
    $withKey = Resolve-SigningCertificate -CerPathCandidates $existing
    if ($withKey) {
        $CerPath = @($existing | Where-Object { (Get-CerThumbprint -Path $_) -eq $withKey.Thumbprint })[0]
    }
    elseif ($existing.Count -gt 0) {
        $CerPath = $existing[0]
    }
    if (-not $CerPath) {
        throw "No DriverPatchSigning*.cer found in the Certificates folder. Pass -CerPath, or run the pipeline once on the signing machine - it re-exports the .cer of the certificate it signs with."
    }
}

if (-not (Test-Path -LiteralPath $CerPath)) { throw "Certificate not found: $CerPath" }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    throw "This needs an elevated session - machine trust stores can't be written without admin rights. Re-run from an Administrator PowerShell."
}

$cert = Get-PfxCertificate -FilePath $CerPath

# Only a certificate shaped like the ones this toolkit mints goes into Root from here: self-signed,
# Code Signing, not a CA. On a target PC the default is "the newest .cer in Certificates", and a
# file dropped there must not become a machine-wide root because it was newest.
$notOurs = Test-ProjectSigningCertificate -Certificate $cert
if ($notOurs) {
    throw "Refusing to trust $(Split-Path $CerPath -Leaf): $notOurs. This script only trusts the self-signed code-signing certificate the patch toolkit mints."
}

# Root trust is what lets Plug and Play accept the re-signed catalog. It is all the package needs:
# the driver binaries keep NVIDIA's own signatures, so Test Signing is not required (up to 1.2.1
# this script warned that it was - see Get-BootSigningAdvice for the measurement). The only advice
# left is the reverse: Test Signing that is on is not needed here.
#
# Read from the registry (Get-BootSigningState), not from bcdedit's output: bcdedit prints the value
# in the display language and needs elevation to answer at all.
try {
    foreach ($w in (Get-BootSigningAdvice -State (Get-BootSigningState))) { Write-Warning $w }
}
catch { }

$stores = @('Root')
if (-not $SkipTrustedPublisher) { $stores += 'TrustedPublisher' }

Write-Host "About to trust this certificate machine-wide:" -ForegroundColor Yellow
Write-Host "  Subject:    $($cert.Subject)"
Write-Host "  Issuer:     $($cert.Issuer)"
Write-Host "  Thumbprint: $($cert.Thumbprint)   <- compare with the thumbprint the signing run printed"
Write-Host "  Expires:    $($cert.NotAfter)"
Write-Host "  Stores:     $($stores -join ', ') (LocalMachine)"
Write-Host ""
Write-Host "Adding to Root means ALL software on this machine will accept code signed by this" -ForegroundColor Yellow
Write-Host "certificate, not just the patched driver, for as long as it stays in the store." -ForegroundColor Yellow
Write-Host ""

# The older project certificates this one replaces. Both trust stores are looked at whatever
# -SkipTrustedPublisher says: that switch is about what gets ADDED. Shown before the confirmation,
# so one answer covers the whole change.
$superseded = @()
$trustedNow = @()
if (-not $KeepOlderTrustedCerts) {
    $trustedNow = @(Get-TrustedPatchStoreCertificates)
    $superseded = @(Select-SupersededPatchCertificate -Certificate @($trustedNow | ForEach-Object { $_.Certificate }) -KeepThumbprint $cert.Thumbprint)
}
if ($superseded.Count) {
    Write-Host "It REPLACES these older project certificates, which are removed from Root and TrustedPublisher:" -ForegroundColor Yellow
    foreach ($old in $superseded) {
        Write-Host ("  " + $old.Thumbprint + "  " + $old.Subject + "  (expires " + $old.NotAfter + ")")
    }
    Write-Host "A package signed with one of them can then no longer be installed. -KeepOlderTrustedCerts leaves them in place." -ForegroundColor Yellow
    Write-Host ""
}

if ($PSCmdlet.ShouldProcess("$($stores -join ' and ') certificate store(s) on this machine", "Add certificate $($cert.Thumbprint)" + $(if ($superseded.Count) { " and remove $($superseded.Count) older project certificate(s)" } else { "" }))) {
    foreach ($store in $stores) {
        & (Get-SystemToolPath 'certutil.exe') -addstore $store $CerPath
        if ($LASTEXITCODE -ne 0) { throw "certutil -addstore $store failed with exit code $LASTEXITCODE." }
    }
    # Only after the new certificate is in: a failure above leaves the old trust as it was.
    foreach ($old in $superseded) {
        foreach ($store in @($trustedNow | Where-Object { $_.Certificate.Thumbprint -eq $old.Thumbprint } | ForEach-Object { $_.StoreName } | Select-Object -Unique)) {
            & (Get-SystemToolPath 'certutil.exe') -delstore $store $old.Thumbprint | Out-Null
            if ($LASTEXITCODE -ne 0) { Write-Warning "certutil -delstore $store $($old.Thumbprint) failed with exit code $LASTEXITCODE - remove it with Remove-DriverPatchCert.ps1 -Thumbprint $($old.Thumbprint)." }
            else { Write-Host "  removed older certificate $($old.Thumbprint) from $store" -ForegroundColor DarkGray }
        }
    }
    Write-Host "`nDone. The driver catalog signed with this certificate will now pass signature" -ForegroundColor Green
    Write-Host "verification, so the patched package can be installed. Test Signing mode is not" -ForegroundColor Green
    Write-Host "needed: the driver binaries carry NVIDIA's own signatures (see README.md)." -ForegroundColor Green
    Write-Host ""
    Write-Host "To undo this later, including any stores older versions of this script wrote to:" -ForegroundColor DarkGray
    Write-Host "  .\Remove-DriverPatchCert.ps1 -Thumbprint $($cert.Thumbprint)"
}
else {
    Write-Host "Cancelled - no changes made." -ForegroundColor Yellow
}

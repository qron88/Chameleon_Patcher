<#
.SYNOPSIS
  Adds an opt-in "Chameleon GPU cert." component to a driver package's Custom Install screen,
  wired so it runs before Display.Driver if the person installing leaves it checked.

  The row's label comes from the `title` string in templates\GpuUnlockCert.nvi.template, in both
  the neutral and the per-locale <strings> blocks. Edit it there, not here. The sub-package's
  internal name stays "GpuUnlockCert" - that identifier is what setup.cfg's dependency wiring and
  the component folder are keyed on, and it is never displayed.

.DESCRIPTION
  Verified working on 595.79 / installer engine 2.1002.x: adding a sub-package with
  hidden="false" hasDriver="true" renders as its own row in the Custom Installation Options
  screen with correct version columns. disposition="default" (what this script writes unless
  -Unchecked is passed) starts the row ticked; disposition="optional" starts it unticked. Either
  way the user can toggle it.

  Left ticked, the component runs certutil to add the certificate to the machine's Root store
  (so the self-signed catalog chains) and TrustedPublisher store (so the driver installs without
  a "Would you like to install this device software?" prompt) - the same two stores
  Approve-DriverPatchCert.ps1 writes.

  This is the automated version of what was hand-built and confirmed against a real install of
  Patched_Nvidia_595.79-desktop-win10-win11-64bit-international-dch-whql on 2026-08-05: a
  GpuUnlockCert sub-package + a Display.Driver "after" dependency on it.

  HOW THE EDIT IS MADE. setup.cfg is XML, but it is edited surgically with whitespace- and
  attribute-order-tolerant regexes rather than by round-tripping through an XML parser. Two
  reasons: re-serialising the document would reformat the whole file and produce an enormous diff
  against what NVIDIA shipped, and earlier versions of this script matched byte-exact literals
  (`"<install>`r`n`t`t<search dir=`".`">"`) that would silently stop matching the moment NVIDIA
  changed indentation, line endings, or attribute order. The anchors now tolerate all of those
  while still touching only the two places that need to change, and the result is verified
  structurally afterwards.

  Left CHECKED through a full install, observed once (621.40, 2026-11-30, see the changelog for
  1.3.0): certutil ran under the installer's elevated context, the embedded certificate ended up
  in Root and TrustedPublisher, and the older project certificates listed in the .nvi were
  removed. One install on one machine - not more than that.

.PARAMETER PackageRoot
  Root of the unpacked driver package (contains setup.exe, setup.cfg).

.PARAMETER CerPath
  Certificate to embed (the same one used to sign nv_disp.cat for this package).
.PARAMETER ExpectThumbprint
  Thumbprint of the certificate that signed this package's catalog. Left unset, the script reads it
  from the nv_disp*.cat inside the package and requires -CerPath to match it, because everything
  downstream installs this certificate into the machine-wide Root store. Set it only to say
  deliberately that the catalog was re-signed with a different certificate.

.EXAMPLE
  .\Add-SetupCertOption.ps1 -PackageRoot "D:\NVIDIA\610.xx_Patched" -CerPath "..\Certificates\DriverPatchSigning_<thumbprint>.cer"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$PackageRoot,

    [Parameter(Mandatory = $true)]
    [string]$CerPath,

    # Which certificate this one has to be. Defaults to the certificate that signed this package's
    # nv_disp*.cat, the only certificate with a claim on the driver being installed; pass it
    # explicitly only to override that on purpose.
    [ValidatePattern('^[0-9A-Fa-f]{40}$')]
    [string]$ExpectThumbprint,

    # disposition="default" pre-ticks the row; "optional" leaves it unticked. Either way the user
    # can toggle it, unlike "critical" which locks it on.
    #
    # This defaults to pre-ticked because the package is built by the same person who installs it,
    # and a driver signed with a certificate the machine does not trust will not load - so an
    # unticked box is a trap you walk into once and then have to redo the install. Worth being
    # deliberate about it though: leaving it ticked adds a self-signed certificate to the
    # machine-wide Root store, which affects what ALL software on the box will accept, not just
    # this driver. Pass -Unchecked to restore the opt-in behaviour.
    [switch]$Unchecked,

    # Leave the older project certificates in the machine's trust stores. By default the row also
    # REMOVES them (certutil -delstore, after the new certificate is added): with one-time keys
    # every package has its own certificate, and each install would otherwise leave one more
    # self-signed root behind.
    [switch]$KeepOlderTrustedCerts,

    # The thumbprints the row removes. Left unset, they come from two places, both read now:
    # THIS machine's LocalMachine\Root and TrustedPublisher, and the DriverPatchSigning*.cer files
    # in -CertificatesDir. Every certificate that passes the project identity check is taken,
    # except the one being embedded. The list is fixed here, at build time, and written into the
    # .nvi as plain thumbprints.
    [string[]]$SupersededThumbprint,

    # The folder the pipeline writes every package's public certificate to. Its .cer files are
    # the certificates of the packages this patcher built before - which is what lets a package
    # installed on ANOTHER PC remove the certificates of its predecessors there; the build PC's
    # trust stores say nothing about that machine. Defaults to "Certificates" next to "Scripts".
    [string]$CertificatesDir,

    # Also add a second row, "Chameleon cert. cleanup", that runs AFTER Display.Driver and takes
    # this package's own certificate out of Root and TrustedPublisher again. Off by default. The
    # certificate is needed while Plug and Play imports the package; a staged package was measured
    # to keep working without it (device reinstall from the driver store and a reboot, 1.3.0), but
    # not across a Windows feature update, and installing the package again needs trust again.
    [switch]$RemoveAfterInstall
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot "PatchToolDiscovery.ps1")

function Add-NviPhaseLines {
    # Appends <exe> phases to an .nvi manifest as the LAST phases, written back through the
    # reader's state (BOM, newlines), and checks the result is still XML. Used for both
    # components this script writes.
    param([Parameter(Mandatory = $true)][string]$NviPath, [string[]]$PhaseLines = @())
    $state = Get-InfTextFile -Path $NviPath
    $nl = if ($state.Text -match "`r`n") { "`r`n" } else { "`n" }
    $phaseText = ($PhaseLines -join $nl) + $nl
    $closeRx = [regex]'([ \t]*)</phases>'
    if (-not $closeRx.IsMatch($state.Text)) { throw "$(Split-Path $NviPath -Leaf) has no </phases> element to add phases to." }
    # A MatchEvaluator, not a replacement string: the phase text contains "${{...}}", which a
    # replacement string would read as a group reference.
    $text = $closeRx.Replace($state.Text, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $phaseText + $m.Value }, 1)
    Write-InfText -Path $NviPath -Text $text -State $state
    try { [void][xml]((Get-InfTextFile -Path $NviPath).Text) }
    catch { throw "$(Split-Path $NviPath -Leaf) is no longer valid XML after adding phases. Error: $_" }
}

$setupCfgPath = Join-Path $PackageRoot "setup.cfg"
if (-not (Test-Path -LiteralPath $setupCfgPath)) { throw "setup.cfg not found under $PackageRoot" }
if (-not (Test-Path -LiteralPath $CerPath)) { throw "Certificate not found: $CerPath" }
# --- Bind the certificate to the package's own signature -----------------------------------------
# This option ends with the certificate in LocalMachine\Root and TrustedPublisher, which decides
# what ALL software on the machine accepts afterwards, not just this driver. If the .cer handed in
# here is not the certificate nv_disp*.cat is signed with, the run trusts a certificate that has no
# connection to the driver being installed - and the install then fails on the catalog for no
# visible reason, with a stray root left behind. The package itself already states who signed it, so read that
# and refuse on a mismatch instead of trusting whatever .cer happened to be on the command line.
$displayDriver = Join-Path $PackageRoot "Display.Driver"
$catalogs = @(Get-ChildItem -LiteralPath $displayDriver -Filter "nv_disp*.cat" -File -ErrorAction SilentlyContinue)
if ($catalogs.Count -eq 0) {
    Write-Warning "No nv_disp*.cat under $displayDriver, so the certificate cannot be checked against this package's signature. Embedding $(Split-Path $CerPath -Leaf) unverified; the catalogs are normally signed before this step."
}
else {
    $signers = @()
    foreach ($cat in $catalogs) {
        $signer = (Get-AuthenticodeSignature -LiteralPath $cat.FullName).SignerCertificate
        if ($signer) { $signers += $signer.Thumbprint }
    }
    $signers = @($signers | Select-Object -Unique)
    if ($signers.Count -eq 0) {
        throw "None of the $($catalogs.Count) catalog(s) under $displayDriver is signed, so the package states no certificate to bind $(Split-Path $CerPath -Leaf) to. Sign the catalogs (Inf2Cat, then signtool) before embedding a certificate in the installer."
    }
    if ($signers.Count -gt 1) {
        throw "The package catalogs disagree about who signed them ($($signers -join ", ")). Embedding one certificate would bless a package that is not internally consistent - re-run the signing step for this package."
    }
    $expected = if ($ExpectThumbprint) { $ExpectThumbprint.ToUpperInvariant() } else { $signers[0] }
    $actual = Get-CerThumbprint -Path $CerPath
    if (-not $actual) {
        throw "$(Split-Path $CerPath -Leaf) does not contain a readable certificate, so it cannot be checked against the catalog signature (expected thumbprint $expected). Pass the .cer that matches the certificate which signed this package's catalog."
    }
    if ($actual -ne $expected) {
        throw @"
The certificate to embed is not the certificate that signed this package.

  certificate to embed : $(Split-Path $CerPath -Leaf) = $actual
  signed the catalogs  : $expected

Embedding it would add a certificate to the machine's Root and TrustedPublisher stores that has nothing to do with the driver being installed, while the catalog stays untrusted. Use the .cer matching $expected, or pass -ExpectThumbprint $actual to say the catalogs were re-signed deliberately.
"@
    }
    Write-Host "  Certificate matches the package catalog signature ($actual)." -ForegroundColor DarkGreen
}


$componentDir = Join-Path $PackageRoot "GpuUnlockCert"

# Read as UTF8 explicitly: the file has no BOM, and Windows PowerShell 5.1's auto-detection falls
# back to the system ANSI codepage without one, which would corrupt any non-ASCII text.
# Read through the shared reader so the BOM, the codepage and the trailing newline of this file are
# known before anything edits it, and keep its bytes for the rollback in section 5. A writer that
# always emits BOM-less UTF-8 would quietly rewrite bytes no part of this patch intended to touch.
$cfgState = Get-InfTextFile -Path $setupCfgPath
$cfg = $cfgState.Text
$cfgOriginalBytes = [System.IO.File]::ReadAllBytes($setupCfgPath)

# --- State classification -----------------------------------------------------------------------
# This operation touches two independent things on disk: a component FOLDER and setup.cfg. There
# is no way to change both in one atomic step, so instead of pretending otherwise this recovers
# from either half-done state rather than refusing to run.
#
# The write order below is deliberate: files first, setup.cfg last. A crash in between leaves an
# unreferenced folder, which is harmless because nothing in setup.cfg points at it and the package
# still installs. The reverse order would leave setup.cfg declaring a sub-package whose files are
# missing, which breaks the installer. So the risky window is the cheap one - and the old
# "folder exists, refuse" guard turned that harmless leftover into a hard block that needed manual
# cleanup before the step could be retried.
$dirPresent = Test-Path -LiteralPath $componentDir
$cfgPresent = $cfg -match 'name\s*=\s*"GpuUnlockCert"'

if ($dirPresent -and $cfgPresent) {
    throw "This package already has the cert option: setup.cfg declares GpuUnlockCert and $componentDir exists. Re-run against a fresh copy of the package rather than double-patching."
}
if ($cfgPresent -and -not $dirPresent) {
    Write-Warning "setup.cfg already declares GpuUnlockCert but $componentDir is missing - a previous run was interrupted after the setup.cfg edit. Restoring the component files; setup.cfg is left as it is."
}
if ($dirPresent -and -not $cfgPresent) {
    Write-Warning "$componentDir exists but setup.cfg does not declare it - a previous run was interrupted before the setup.cfg edit. Refreshing the files and completing the edit."
}

Write-Host "Adding GpuUnlockCert component to $PackageRoot" -ForegroundColor Cyan

$templatePath = Join-Path $PSScriptRoot "templates\GpuUnlockCert.nvi.template"
if (-not (Test-Path -LiteralPath $templatePath)) { throw "Template not found: $templatePath" }

# Defined BEFORE the if/else below, not inside the else-branch: the structural verification after
# the commit compares the written disposition against this variable, and it runs on BOTH paths -
# including the restore path, where setup.cfg already declares the component and the else-branch
# never executes. Defined only in the else-branch, it was $null on that path and the check
# always threw, and the rollback then deleted the folder the script had just restored.
$disposition = if ($Unchecked) { 'optional' } else { 'default' }

# --- Which older certificates the row removes ---------------------------------------------------
# Decided here, before anything is written. Nothing is removed unless the certificate being
# embedded is readable: without knowing what stays, nothing may go.
$removeThumbprints = @()
$embeddedThumbprint = Get-CerThumbprint -Path $CerPath
if (-not $KeepOlderTrustedCerts -and $embeddedThumbprint) {
    if ($PSBoundParameters.ContainsKey('SupersededThumbprint')) {
        $removeThumbprints = @($SupersededThumbprint | ForEach-Object { ([string]$_ -replace '[^0-9A-Fa-f]', '').ToUpperInvariant() } |
            Where-Object { $_ -and $_ -ne $embeddedThumbprint } | Select-Object -Unique)
    }
    else {
        # $PSScriptRoot is resolved here, not in the param() default (empty there under -File).
        if (-not $CertificatesDir) { $CertificatesDir = Join-Path (Split-Path $PSScriptRoot -Parent) "Certificates" }
        $candidates = @(Get-TrustedPatchStoreCertificates | ForEach-Object { $_.Certificate }) +
                      @(Get-PatchCertificatesFromFolder -CertificatesDir $CertificatesDir)
        $removeThumbprints = @(Select-SupersededPatchCertificate -KeepThumbprint $embeddedThumbprint -Certificate $candidates |
            ForEach-Object { $_.Thumbprint })
    }
}

if ($cfgPresent) {
    Write-Host "  setup.cfg already declares the component - only the files need restoring." -ForegroundColor DarkGray
}
else {

# --- 1. Declare the sub-package as a child of <install> ----------------------------------------
# Tolerates any whitespace/newline style after <install> and does not care what element comes
# first inside it. $2 is the existing indentation of the first child, reused verbatim so the
# inserted line lines up with its siblings whatever NVIDIA's indentation happens to be.
$installRx = [regex]'(<install\s*>)(\s*)'
$installMatch = $installRx.Match($cfg)
if (-not $installMatch.Success) {
    throw "Could not find an <install> element in setup.cfg. This package's format differs from what this script was verified against - inspect setup.cfg manually and adjust before proceeding (do not guess at a different insertion point blindly)."
}

$subPackageXml = '<sub-package disposition="' + $disposition + '" hidden="false" name="GpuUnlockCert"><properties/><options/><constraints/></sub-package>'
$indent = $installMatch.Groups[2].Value
$cfg = $installRx.Replace(
    $cfg,
    ('$1' + $indent + $subPackageXml + '$2'),
    1)   # first occurrence only

# --- 2. Make Display.Driver depend on it, so certutil runs first --------------------------------
# Attribute order is not assumed: the name attribute may sit before or after disposition.
$ddRx = [regex]'(<sub-package\b[^>]*?\bname\s*=\s*"Display\.Driver"[^>]*?>)(\s*)'
$ddMatch = $ddRx.Match($cfg)
if (-not $ddMatch.Success) {
    throw "Could not find the Display.Driver sub-package element in setup.cfg - inspect manually rather than guessing at a different insertion point."
}
if ($ddMatch.Groups[1].Value.TrimEnd().EndsWith('/>')) {
    throw "The Display.Driver sub-package is self-closing and has no children, so a <dependencies> block cannot be added to it. This package's format differs from what this script was verified against."
}

$childIndent = $ddMatch.Groups[2].Value
# Match the file's own indent character rather than always appending a tab, so a space-indented
# setup.cfg doesn't end up with a stray tab mixed in. Cosmetic, but this file is meant to stay
# readable as a near-verbatim copy of what NVIDIA shipped.
$indentUnit = if ($childIndent -match "`t") { "`t" } else { "    " }
$deeperIndent = $childIndent + $indentUnit
$packageLine = '<package package="GpuUnlockCert" type="after"/>'

# Display.Driver may already carry a <dependencies> block (other sub-packages in this file do), and
# it need not be the first child. Add to it wherever it sits inside this sub-package rather than
# emitting a second, sibling <dependencies>.
$bodyStart = $ddMatch.Index + $ddMatch.Length
$ddEnd = $cfg.IndexOf('</sub-package>', $bodyStart)
if ($ddEnd -lt 0) { $ddEnd = $cfg.Length }
$depMatch = [regex]::Match($cfg.Substring($bodyStart, $ddEnd - $bodyStart), '(\s*)<dependencies\s*>')
if ($depMatch.Success) {
    $insertAt = $bodyStart + $depMatch.Index + $depMatch.Length
    $depIndent = if ($depMatch.Groups[1].Length -gt 0) { $depMatch.Groups[1].Value } else { $childIndent }
    $depDeeper = $depIndent + $indentUnit
    $cfg = $cfg.Substring(0, $insertAt) + $depDeeper + $packageLine + $cfg.Substring($insertAt)
    Write-Host "  Display.Driver already had a <dependencies> block - added the GpuUnlockCert entry to it." -ForegroundColor DarkGray
}
else {
    $dependenciesXml = '<dependencies>' + $deeperIndent + $packageLine + $childIndent + '</dependencies>'
    $cfg = $ddRx.Replace($cfg, ('$1' + $childIndent + $dependenciesXml + '$2'), 1)
}

}   # end: if (-not $cfgPresent)

# --- 3. Commit, with rollback ------------------------------------------------------------------
# Everything above was computed in memory; nothing on disk has changed yet. Files go first and
# setup.cfg last, so an abrupt kill leaves at worst an unreferenced folder. Anything this script
# can actually catch gets undone, so a failure leaves the package exactly as it was found rather
# than half-patched.
$createdDir = $false
$wroteCfg = $false

try {
    if (-not (Test-Path -LiteralPath $componentDir)) {
        New-Item -ItemType Directory -Path $componentDir | Out-Null
        $createdDir = $true
    }
    # -Force so a leftover folder from an interrupted run is refreshed rather than colliding.
    Copy-Item -LiteralPath $CerPath -Destination (Join-Path $componentDir "GpuUnlockCert.cer") -Force
    $nviDest = Join-Path $componentDir "GpuUnlockCert.nvi"
    Copy-Item -LiteralPath $templatePath -Destination $nviDest -Force
    # The component declares its disposition in two places, its own .nvi and the setup.cfg
    # sub-package. Keep them in step rather than betting on which one the installer prefers.
    if ($Unchecked) {
        # Written back through the reader's state, so the .nvi that leaves this step is the file the
        # template was, with one attribute changed and nothing else.
        $nviState = Get-InfTextFile -Path $nviDest
        $nviText = [regex]::Replace($nviState.Text, '(<nvi\b[^>]*?)disposition="default"', '$1disposition="optional"', 1)
        Write-InfText -Path $nviDest -Text $nviText -State $nviState
    }

    # Older project certificates the row takes out again, after it has added this one. Appended
    # as the LAST phases, so the new certificate is trusted before an old one goes.
    if ($removeThumbprints.Count) {
        Add-NviPhaseLines -NviPath $nviDest -PhaseLines @(Get-NviCertRemovalPhases -Thumbprint $removeThumbprints)
        $nviState = Get-InfTextFile -Path $nviDest
        $nviText = $nviState.Text
        $note = @{
            '0x0409' = " It also removes $($removeThumbprints.Count) older certificate(s) of this project from those stores."
            '0x0415' = " Usuwa tez starsze certyfikaty tego projektu z tych magazynow (sztuk: $($removeThumbprints.Count))."
        }
        foreach ($locale in $note.Keys) {
            $textRx = [regex]('(?s)(<localized locale="' + $locale + '">.*?<string name="InstallOnlyText" value="[^"]*)(")')
            $add = $note[$locale]
            $nviText = $textRx.Replace($nviText, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $m.Groups[1].Value + $add + $m.Groups[2].Value }, 1)
        }
        Write-InfText -Path $nviDest -Text $nviText -State $nviState
        try { [void][xml]((Get-InfTextFile -Path $nviDest).Text) }
        catch { throw "GpuUnlockCert.nvi is no longer valid XML after adding the certificate-removal phases. Error: $_" }
    }

    if (-not $cfgPresent) {
        Write-InfText -Path $setupCfgPath -Text $cfg -State $cfgState
        $wroteCfg = $true
    }

    # --- 4. Verify the result structurally, not just that it still parses ----------------------
    try {
        $xml = [xml]((Get-InfTextFile -Path $setupCfgPath).Text)
    }
    catch {
        throw "setup.cfg is no longer valid XML after patching. Error: $_"
    }

    $declared = $xml.SelectSingleNode("//sub-package[@name='GpuUnlockCert']")
    if (-not $declared) {
        throw "setup.cfg parses but contains no GpuUnlockCert sub-package - the insertion did not take effect."
    }
    $dependency = $xml.SelectSingleNode("//sub-package[@name='Display.Driver']/dependencies/package[@package='GpuUnlockCert']")
    if (-not $dependency) {
        throw "setup.cfg parses and declares GpuUnlockCert, but Display.Driver does not depend on it, so certutil would not run before the driver installs."
    }
    if ($dependency.type -ne 'after') {
        throw "The GpuUnlockCert dependency on Display.Driver has type='$($dependency.type)' instead of 'after'."
    }
    if ($declared.disposition -ne $disposition) {
        throw "GpuUnlockCert has disposition='$($declared.disposition)' but '$disposition' was intended."
    }
    foreach ($needed in @("GpuUnlockCert.cer", "GpuUnlockCert.nvi")) {
        if (-not (Test-Path -LiteralPath (Join-Path $componentDir $needed))) {
            throw "$needed is missing from $componentDir after the copy."
        }
    }
}
catch {
    Write-Warning "Failed partway through - rolling back so the package is left as it was found."
    if ($wroteCfg) {
        try {
            [System.IO.File]::WriteAllBytes($setupCfgPath, $cfgOriginalBytes)
            Write-Warning "  setup.cfg restored to its previous contents."
        }
        catch { Write-Warning "  COULD NOT restore setup.cfg - re-copy it from the source package." }
    }
    if ($createdDir) {
        try {
            Remove-Item -LiteralPath $componentDir -Recurse -Force -ErrorAction Stop
            Write-Warning "  $componentDir removed."
        }
        catch { Write-Warning "  COULD NOT remove $componentDir - delete it by hand before retrying." }
    }
    throw
}

# --- 5. Optional: remove this package's own certificate again after the driver is installed -----
# A second component, declared the same way as the first and ordered the other way round: it
# depends on Display.Driver with type="after", so its certutil -delstore phases run once the
# driver package has been imported and installed. Same commit order (files, then setup.cfg) and
# the same kind of rollback as above; the first component is already complete and verified, so a
# failure here undoes only this part and then fails the step.
$cleanupAdded = $false
if ($RemoveAfterInstall) {
    if (-not $embeddedThumbprint) {
        throw "-RemoveAfterInstall needs a readable certificate in -CerPath: the cleanup row removes that certificate by thumbprint."
    }
    $cleanupDir = Join-Path $PackageRoot "GpuUnlockCertCleanup"
    $cleanupTemplate = Join-Path $PSScriptRoot "templates\GpuUnlockCertCleanup.nvi.template"
    if (-not (Test-Path -LiteralPath $cleanupTemplate)) { throw "Template not found: $cleanupTemplate" }

    $cfgState2 = Get-InfTextFile -Path $setupCfgPath
    $cfg2 = $cfgState2.Text
    $cfg2Bytes = [System.IO.File]::ReadAllBytes($setupCfgPath)
    $cleanupDeclared = $cfg2 -match 'name\s*=\s*"GpuUnlockCertCleanup"'
    $createdCleanupDir = $false
    $wroteCfg2 = $false
    try {
        if (-not (Test-Path -LiteralPath $cleanupDir)) {
            New-Item -ItemType Directory -Path $cleanupDir | Out-Null
            $createdCleanupDir = $true
        }
        $cleanupNvi = Join-Path $cleanupDir "GpuUnlockCertCleanup.nvi"
        Copy-Item -LiteralPath $cleanupTemplate -Destination $cleanupNvi -Force
        Add-NviPhaseLines -NviPath $cleanupNvi -PhaseLines @(Get-NviCertRemovalPhases -Thumbprint @($embeddedThumbprint) -PhasePrefix 'RemoveGpuUnlockCertAfterInstall')
        if ($Unchecked) {
            $cnState = Get-InfTextFile -Path $cleanupNvi
            Write-InfText -Path $cleanupNvi -State $cnState -Text ([regex]::Replace($cnState.Text, '(<nvi\b[^>]*?)disposition="default"', '$1disposition="optional"', 1))
        }

        if (-not $cleanupDeclared) {
            $installRx2 = [regex]'(<install\s*>)(\s*)'
            $m2 = $installRx2.Match($cfg2)
            if (-not $m2.Success) { throw "Could not find an <install> element in setup.cfg for the cleanup component." }
            $cleanupXml = '<sub-package disposition="' + $disposition + '" hidden="false" name="GpuUnlockCertCleanup"><properties/><options/><constraints/>' +
                          '<dependencies><package package="Display.Driver" type="after"/></dependencies></sub-package>'
            $cfg2 = $installRx2.Replace($cfg2, ('$1' + $m2.Groups[2].Value + $cleanupXml + '$2'), 1)
            Write-InfText -Path $setupCfgPath -Text $cfg2 -State $cfgState2
            $wroteCfg2 = $true
        }

        try { $xml2 = [xml]((Get-InfTextFile -Path $setupCfgPath).Text) }
        catch { throw "setup.cfg is no longer valid XML after adding the cleanup component. Error: $_" }
        $dep2 = $xml2.SelectSingleNode("//sub-package[@name='GpuUnlockCertCleanup']/dependencies/package[@package='Display.Driver']")
        if (-not $dep2 -or $dep2.type -ne 'after') {
            throw "setup.cfg declares no GpuUnlockCertCleanup sub-package that runs after Display.Driver - the certificate could be removed before the driver is installed."
        }
        if (-not $xml2.SelectSingleNode("//sub-package[@name='Display.Driver']/dependencies/package[@package='GpuUnlockCert']")) {
            throw "Adding the cleanup component damaged the GpuUnlockCert dependency of Display.Driver."
        }
        $cleanupAdded = $true
    }
    catch {
        Write-Warning "Adding the cleanup component failed - undoing that part."
        if ($wroteCfg2) {
            try { [System.IO.File]::WriteAllBytes($setupCfgPath, $cfg2Bytes) } catch { Write-Warning "  COULD NOT restore setup.cfg - re-copy it from the source package." }
        }
        if ($createdCleanupDir) {
            try { Remove-Item -LiteralPath $cleanupDir -Recurse -Force -ErrorAction Stop } catch { Write-Warning "  COULD NOT remove $cleanupDir - delete it by hand before retrying." }
        }
        throw
    }
}

$state = if ($Unchecked) { "UNCHECKED (opt-in)" } else { "CHECKED (the user can still untick it)" }
Write-Host "Done. setup.cfg now offers 'Chameleon GPU cert.' under Custom Installation" -ForegroundColor Green
Write-Host "Options, defaulting to $state." -ForegroundColor Green
if (-not $Unchecked) {
    Write-Host "Leaving it ticked adds a self-signed certificate to the machine-wide Root and TrustedPublisher stores," -ForegroundColor Yellow
    Write-Host "which affects what all software on the box accepts, not just this driver." -ForegroundColor Yellow
}
if ($removeThumbprints.Count) {
    Write-Host "Left ticked, the row also REMOVES these older project certificates from Root and TrustedPublisher:" -ForegroundColor Yellow
    foreach ($tp in $removeThumbprints) { Write-Host "  $tp" -ForegroundColor Yellow }
    Write-Host "(trusted on this PC now, or the certificate of an earlier package in the Certificates folder; a package signed with one of them can then no longer be installed. -KeepOlderTrustedCerts turns this off.)" -ForegroundColor DarkGray
}
elseif (-not $KeepOlderTrustedCerts) {
    Write-Host "No older project certificate is trusted on this PC or recorded in the Certificates folder, so the row removes none." -ForegroundColor DarkGray
}
if ($cleanupAdded) {
    Write-Host "Added a second row, 'Chameleon cert. cleanup': after the driver is installed it removes" -ForegroundColor Yellow
    Write-Host "certificate $embeddedThumbprint from Root and TrustedPublisher again." -ForegroundColor Yellow
    Write-Host "(installing this package again then needs the certificate row again; not verified across a Windows feature update)" -ForegroundColor DarkGray
}
Write-Host "Verified structurally: the sub-package is declared and Display.Driver depends on it." -ForegroundColor DarkGray

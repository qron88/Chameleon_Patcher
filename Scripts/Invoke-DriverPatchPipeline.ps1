<#
.SYNOPSIS
  All-in-one: unpack -> patch device/subsystem whitelist -> generate/reuse signing cert ->
  rebuild and sign the catalog -> add an opt-in cert-trust option to the installer, for a
  downloaded NVIDIA driver installer .exe (or an already-unpacked package folder).

.DESCRIPTION
  Point this at either a downloaded driver .exe (-SourceExePath) or an already-unpacked package
  folder (-SourcePackagePath) and it runs the whole pipeline:

    1. Unpacks the .exe (Unpack-DriverExe.ps1) or copies the folder - never touches the source.
    1a. With -PruneForeignOemInfs, drops the OEM display INFs that cannot match this machine
        first, so every later step has far less to do. Optional and off by default, because the
        result is no longer portable to other vendors' laptops.
    2. Runs Add-ExtraGpuSupport.ps1 against the copy's Display.Driver folder.
    3. Runs Add-RmCapabilityOverride.ps1, which adds the RM1457588 registry override needed for
       whitelisted GPUs to report correct VRAM size and have working compute (CUDA/NVENC/OptiX) -
       the INF whitelist alone only gets the driver to install, not to fully work. See that
       script's own header comment for the full root-cause writeup.
    4. Runs Enable-OptionalComponents.ps1, so PhysX and the NVIDIA App are offered for the
       unlocked GPUs too. Both are gated on per-device INF feature flags that NVIDIA sets
       unevenly, and because the gating constraints are level="silent" a missing flag makes the
       component disappear from the installer without a word. Also makes the NVIDIA App a row the
       user can untick rather than a locked one. Skip with -SkipOptionalComponents.
    5. Verifies the patches ACTUALLY APPLIED (Test-DriverPatch.ps1) and refuses to go any
       further if they didn't. Inf2Cat will happily build a catalog out of unpatched INFs and
       signtool will happily sign it, so without this a package whose patch step silently found
       nothing to do comes out looking finished and simply has no unlock. Skip with
       -SkipPatchVerification.
    6. Rebuilds nv_disp.cat (Sign-DriverPackage.ps1 -CatalogOnly). This is the long step and it
       needs no key, so it runs before any certificate exists.
    7. Mints the certificate (New-DriverSigningCert.ps1) and signs the catalog with it
       (Sign-DriverPackage.ps1 -SignOnly). By default it is a ONE-TIME certificate: made for this
       run, its public .cer written to the "Certificates" folder next to "Scripts", and its
       private key deleted as soon as signtool has finished - the key exists for seconds. No
       password is involved. With -KeepSigningKey (or a key named by -CertThumbprint / -PfxPath)
       the run instead reuses a key that stays in Cert:\CurrentUser\My, as every version up to
       1.2.1 did. Timestamping is best-effort: if the timestamp server is unreachable the catalog
       is still signed, with a warning, instead of failing the run.
    8. Runs Add-SetupCertOption.ps1, which adds a "Chameleon GPU cert." component
       to the Custom Installation Options screen - defaults to CHECKED, and only trusts the
       certificate (via certutil, wired to run before Display.Driver) if the person running the
       installer leaves it checked. Skip with -SkipSetupCertOption if you'd rather keep using
       Approve-DriverPatchCert.ps1 standalone instead.

  The result is always a plain folder (install via pnputil or by running its setup.exe) - this
  does not repack into a single .exe.

  What this still does NOT do: touch any Windows trust store directly. That only happens if the
  person running setup.exe opts in on the installer checkbox from step 8, or via
  Approve-DriverPatchCert.ps1 run separately. Test Signing mode is not needed and is never
  changed: the driver binaries keep NVIDIA's own signatures, only the catalog is re-signed.

.PARAMETER KeepSigningKey
  Keep one signing key in Cert:\CurrentUser\My and reuse it on every run, instead of minting a
  one-time certificate and deleting its key after signing. That is how every version up to 1.2.1
  worked: trust is granted once and later driver releases install without a new trust step. The
  price is a key that stays usable by anything running as this user for as long as its
  certificate sits in LocalMachine\Root. Naming a key with -CertThumbprint or -PfxPath implies
  this switch.

.PARAMETER PruneForeignOemInfs
  Delete the OEM display INFs that cannot match this machine before doing anything else. A stock
  package ships 43; only the generic desktop INF and whatever matches your actual GPU can ever
  apply. Inf2Cat's cost is superlinear in INF count, so this is the only thing that meaningfully
  shortens a run: measured on 616.86, the catalog rebuild went from about 3000 s to 385 s.

  The resulting package is specific to the hardware in this machine and is NOT portable to other
  vendors' laptops, which is why it is opt-in. See Remove-ForeignOemInfs.ps1.

  Because the result is specific to THIS machine, this switch also requires that one of this
  machine's GPUs is a GPU whitelist.json unlocks. If none is, the run stops in preflight before
  anything is unpacked - see -AllowUnsupportedGpu. A universal build has no such requirement.

.PARAMETER AllowUnsupportedGpu
  Go ahead with -PruneForeignOemInfs even though no GPU in this machine is one whitelist.json
  unlocks. Only meaningful together with -PruneForeignOemInfs, and only worth passing if you know
  what you are getting: a package cut down to this machine, carrying whitelist entries this
  machine cannot match, re-signed with a certificate Windows does not trust yet. For a package
  aimed at a DIFFERENT machine's locked GPU, build universal (drop -PruneForeignOemInfs) instead.

.PARAMETER CheckLocalGpuSupport
  Print whether this machine's GPU is one whitelist.json unlocks and stop, without touching
  anything. First line is SUPPORTED, UNSUPPORTED or UNKNOWN (nothing detectable to judge),
  followed by human-readable detail. Used by the GUI so the rule lives in exactly one place.

.PARAMETER CheckPatchTools
  Print which external tools this machine can resolve and stop, without touching anything.
  Reports Inf2Cat, signtool and a 7z-compatible CLI, and answers TOOLS_MISSING when any of them is
  absent: unpacking a driver .exe needs a 7z-compatible CLI now, so a machine without one cannot run
  this toolkit at all. The report carries the install command for whatever is missing. Used by the
  GUI so the tool rules live in exactly one place.

.PARAMETER Json
  Only with -ShowOutputPath, -CheckLocalGpuSupport, -CheckPatchTools, -CheckSource or
  -CheckNvAppStaged: print the answer as a single line of JSON (always with a "query" and, where
  there is one, a "verdict" property) instead of the text report. The GUI uses this form.

.PARAMETER KeepInf
  Extra INFs to protect from -PruneForeignOemInfs, by filename or bare stem.

.PARAMETER SkipOptionalComponents
  Don't touch the PhysX / NVIDIA App feature flags, and leave setup.cfg's NvApp row locked. The
  installer then offers those components only where NVIDIA's own per-GPU flags allow it.

.PARAMETER SourceExePath
  Path to a downloaded NVIDIA driver installer .exe (a self-extracting 7z archive). Mutually
  exclusive with -SourcePackagePath. Unpacking it needs a 7z-compatible CLI - 7-Zip, NanaZip or any
  7z on PATH - and the run stops and says how to install one when none is present. See
  Unpack-DriverExe.ps1.

.PARAMETER SourcePackagePath
  Root of an ALREADY-UNPACKED stock NVIDIA driver package (must contain setup.exe, setup.cfg,
  and a Display.Driver subfolder). Mutually exclusive with -SourceExePath.

.PARAMETER OutputPath
  Where to place the patched+signed copy/extraction. Defaults to "<source>_Patched" next to the
  source. Must not already exist (re-run against a fresh path rather than overwriting a prior
  attempt).

.PARAMETER KeepOlderTrustedCerts
  The installer's certificate row normally also removes the older project certificates that are
  trusted on this PC when the package is built, so each install replaces the previous
  certificate instead of adding one more root. This switch leaves them in place.

.PARAMETER RemoveCertAfterInstall
  Add a second installer row, "Chameleon cert. cleanup", that runs after the graphics driver and
  removes this run's certificate from Root and TrustedPublisher again, so the machine is left
  with no project root at all. Off by default: a staged package was measured to keep working
  without its certificate through a device reinstall and a reboot, but not across a Windows
  feature update, and installing the package again needs the certificate row again. Ignored
  with -SkipSetupCertOption.

.PARAMETER CertThumbprint
  Sign with this certificate from Cert:\CurrentUser\My. Passwordless, and the way to reuse an
  already-trusted certificate across driver releases. The key is kept (see -KeepSigningKey).
  With -KeepSigningKey alone the pipeline finds the key in the store on its own.

.PARAMETER PfxPath
  Fallback for a machine that has the .pfx but not its key in the certificate store. Reuse an
  existing signing certificate instead of generating a new one - e.g. one you already trusted on
  this machine, so this run's signature validates without repeating the trust step. With
  -KeepSigningKey and no key in the store, "..\Certificates\DriverPatchSigning.pfx" (relative to
  this script) is reused if present. Importing the .pfx into Cert:\CurrentUser\My once removes
  the password from all future runs. The imported key is kept (see -KeepSigningKey).

.PARAMETER SkipPatchVerification
  Skip the pre-signing check that the patches actually applied. Only do this if you know why you
  need to - it exists to stop a silently-unpatched package from being signed and shipped as
  finished. Test-DriverPatch.ps1 -ReportOnly inspects without failing if you just want a look.

.PARAMETER SkipTimestamp
  Don't contact the timestamp server at all. Makes signing fully offline-capable.

.PARAMETER NonInteractive
  Never prompt. If a password would be needed and none was supplied, fail with a clear message
  instead of blocking on Read-Host, which cannot be answered when there is no attached console.
  The GUI wrapper passes this.

.PARAMETER WhitelistPath
  Defaults to whitelist.json next to this script.

.PARAMETER SkipSetupCertOption
  Skip the installer-checkbox step. The signed package still works via pnputil /
  Approve-DriverPatchCert.ps1 as before.

.EXAMPLE
  .\Invoke-DriverPatchPipeline.ps1 -SourceExePath "D:\Downloads\610.88-desktop-win10-win11-64bit-international-dch-whql.exe"

.EXAMPLE
  .\Invoke-DriverPatchPipeline.ps1 -SourcePackagePath "D:\NVIDIA\610.xx-desktop-win10-win11-64bit-international-dch-whql"
#>
[CmdletBinding()]
param(
    [string]$SourceExePath,
    [string]$SourcePackagePath,

    [string]$OutputPath,

    [string]$WhitelistPath,

    [string]$CertThumbprint,

    [string]$PfxPath,
    [securestring]$PfxPassword,

    [switch]$SkipSetupCertOption,

    [switch]$PruneForeignOemInfs,

    [switch]$AllowUnsupportedGpu,

    # Print the output path this run would use and stop, without touching anything. Used by the
    # GUI so the folder-naming rule lives in exactly one place.
    [switch]$ShowOutputPath,

    # Print this machine's whitelist-coverage verdict and stop. Same reasoning as
    # -ShowOutputPath: the GUI asks rather than reimplementing the rule in C#.
    [switch]$CheckLocalGpuSupport,

    # Print this machine's tool-availability report and stop. Same reasoning again - the GUI asks,
    # so the SDK/7-Zip rules are not duplicated in C# where they can drift from the pipeline.
    [switch]$CheckPatchTools,

    # Print whether the source is genuinely NVIDIA's (SOURCE_OK / SOURCE_UNTRUSTED + detail) and
    # stop. The GUI asks this so it can offer to continue with an unverified source.
    [switch]$CheckSource,

    # Print whether NVIDIA App has already downloaded and staged a driver package on this machine
    # (NVAPP_STAGED / NVAPP_NONE + path/version) and stop. The GUI asks at startup so it can offer
    # that package as the run's source before the user goes to download one. The staging rules
    # live in Find-NvAppStagedPackage (PatchToolDiscovery.ps1), not in the GUI, for the usual
    # reason: the GUI asks rather than keeping a second copy of a pipeline rule.
    [switch]$CheckNvAppStaged,

    # With one of the ask-and-stop switches above (-ShowOutputPath, -CheckLocalGpuSupport,
    # -CheckPatchTools, -CheckSource, -CheckNvAppStaged): answer with ONE line of JSON on stdout
    # instead of the human-readable report. This is what the GUI passes. The text form stays the
    # default because a person at a console reads it; a program should not have to recognise
    # indentation and verdict words in it.
    [switch]$Json,

    # Patch a source that is not verifiably NVIDIA's: an .exe without a valid NVIDIA signature, or a
    # folder whose files NVIDIA's signed catalog does not cover (e.g. one already patched). The
    # output is re-signed with a certificate your machine trusts, so only pass this for a source
    # you trust for some other reason.
    [switch]$SkipSourceVerification,

    [string[]]$KeepInf = @(),

    [switch]$SkipOptionalComponents,

    [switch]$SkipPatchVerification,

    [switch]$SkipTimestamp,

    [switch]$NonInteractive,

    # Keep one signing key in Cert:\CurrentUser\My across runs (the behaviour up to 1.2.1) instead
    # of minting a one-time certificate whose key is deleted after signing. Implied by
    # -CertThumbprint and -PfxPath. The rule lives in Get-SigningKeyMode.
    [switch]$KeepSigningKey,

    # Passed on to Add-SetupCertOption.ps1: the installer's certificate row then only adds this
    # run's certificate and does not remove the older project certificates trusted on this PC.
    [switch]$KeepOlderTrustedCerts,

    # Passed on to Add-SetupCertOption.ps1 as -RemoveAfterInstall: the installer gets a second
    # row that removes this run's certificate from Root and TrustedPublisher again once the driver
    # is installed. Off by default - see that script for what was and was not measured.
    [switch]$RemoveCertAfterInstall,

    # Only with a kept key (-KeepSigningKey, -CertThumbprint, -PfxPath): don't remove old driver-patch signing certificates from Cert:\CurrentUser\My at the end
    # of the run. By default the pipeline prunes the pile of self-signed signing keys left by
    # repeated runs, keeping only the certificate this run signed with.
    [switch]$KeepAllOldCerts,

    [string]$SignToolPath,
    [string]$Inf2CatPath,

    # Use this 7z-compatible CLI instead of looking for one. It is a hard request in both places it
    # matters: the preflight names that file, and the unpack step is handed the same one, so a
    # machine with more than one 7z install cannot report one and then extract with another.
    [string]$SevenZipPath
)

$ErrorActionPreference = 'Stop'

# UTF-8 on stdout. A redirected, windowless powershell.exe otherwise writes in the console's OEM
# codepage (852 on a Polish system) while the GUI reads UTF-8: a path with a non-ASCII character
# came back from -ShowOutputPath with U+FFFD in it, and that mangled path became -OutputPath.
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

. (Join-Path $PSScriptRoot "PatchToolDiscovery.ps1")

# $PSScriptRoot is unreliable inside a param() default value under Windows PowerShell when the
# script is launched as a fresh process (powershell.exe -File ..., e.g. from the GUI wrapper) -
# confirmed: it's empty there even though it's already reliably set by this point in the script
# body. Resolving the default here instead is the standard workaround.
if (-not $WhitelistPath) {
    $WhitelistPath = Join-Path $PSScriptRoot "whitelist.json"
}

# Non-interactive callers (e.g. the GUI wrapper) can supply the password via this environment
# variable instead of the Read-Host prompt below - Read-Host doesn't reliably read from a
# redirected stdin pipe when there's no real attached console, so an env var is what a calling
# process actually uses. Interactive use (running this script directly) is unaffected: the
# prompt below only fires when this isn't set.
#
# This is only consulted on the .pfx path. When the signing key is in Cert:\CurrentUser\My (the
# normal case) no password is involved at any point, and the GUI does not set this variable at all.
# It is read and removed from this process's environment before anything else runs.
if (-not $PfxPassword -and $env:DRIVER_PATCH_PFX_PASSWORD) {
    $PfxPassword = ConvertTo-SecureString $env:DRIVER_PATCH_PFX_PASSWORD -AsPlainText -Force
    # Gone again the moment it has become a SecureString. A process's environment block is readable
    # by anything else running as this user, and a run that takes half an hour of catalog building
    # would otherwise hold a plaintext password in it that nothing downstream ever reads again -
    # downstream gets $PfxPassword. Clearing here is safe for the same reason: this is the child
    # process the GUI started with the variable set, not the GUI itself.
    Remove-Item Env:DRIVER_PATCH_PFX_PASSWORD -ErrorAction SilentlyContinue
}

# --- Is this machine's GPU one this toolkit unlocks? -------------------------------------------
# Only a PRUNED build depends on the answer, because only a pruned build is cut down to the INFs
# that can match this machine. On a machine whose GPU the stock driver already supports there is
# then nothing left for the unlock to unlock, and the run produces a re-signed copy of a driver
# that worked to begin with. A universal build is unaffected: it keeps everything, every whitelist
# entry lands in it, and building it on a machine with a fully supported GPU is the normal way to
# make a package for someone else's locked one.
function Get-LocalGpuSupportReport {
    param([string]$Path)
    $report = Test-WhitelistCoversLocalGpu -WhitelistPath $Path
    $lines = New-Object System.Collections.Generic.List[string]
    if (-not $report.Detected) {
        $lines.Add("No NVIDIA display GPU could be read from this machine, so there is nothing to check against.")
    }
    foreach ($c in $report.Covered)   { $lines.Add("  $($c.Gpu.Label) - unlocked by whitelist.json entry $($c.Entry)") }
    foreach ($u in $report.Uncovered) { $lines.Add("  $($u.Label) - not in whitelist.json") }
    return [PSCustomObject]@{
        Verdict = $(if (-not $report.Detected) { 'UNKNOWN' } elseif ($report.AnyCovered) { 'SUPPORTED' } else { 'UNSUPPORTED' })
        Detail  = $lines
        Report  = $report
    }
}

# One line of JSON for a query answer. -Compress keeps it on a single line, which is the whole
# framing: the GUI takes the last stdout line that starts with "{". Arrays are passed as arrays in
# the hashtable (never piped), so a one-element list stays a list.
function Write-QueryJson {
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Answer)
    Write-Output (ConvertTo-Json -InputObject $Answer -Compress -Depth 4)
}

if ($CheckLocalGpuSupport) {
    $support = Get-LocalGpuSupportReport -Path $WhitelistPath
    if ($Json) {
        Write-QueryJson ([ordered]@{ query = 'localGpuSupport'; verdict = $support.Verdict; detail = @($support.Detail) })
        return
    }
    Write-Output $support.Verdict
    foreach ($l in $support.Detail) { Write-Output $l }
    return
}

if ($CheckPatchTools) {
    # The same discovery the preflight uses, so the GUI's answer and the run's behaviour cannot
    # drift apart. All three are hard requirements now, each for its own reason: Inf2Cat is the only
    # tool that can rebuild nv_disp.cat after the INFs are edited, signtool is the only thing that
    # can sign what it rebuilds, and a 7z-compatible CLI is the only thing that unpacks the download
    # this toolkit starts from. Each one that is missing gets its install command printed below.
    # The 7z CLI is only needed to unpack an .exe: when the query names an already-unpacked folder
    # (-SourcePackagePath, as the GUI passes it) the real run never calls it, so it is reported as
    # NOT NEEDED instead of refusing a run that would have worked.
    $inf2cat  = $null; $signtool = $null; $seven = $null
    $needSeven = -not $SourcePackagePath
    $missingHard = @()
    try { $inf2cat  = Find-WdkTool -ExeName 'Inf2Cat.exe' }  catch { $missingHard += 'Inf2Cat.exe' }
    try { $signtool = Find-WdkTool -ExeName 'signtool.exe' } catch { $missingHard += 'signtool.exe' }
    if ($needSeven) {
        try { $seven = Find-SevenZip } catch { $seven = $null; $missingHard += '7z' }
    }

    if ($Json) {
        $help = @()
        foreach ($m in $missingHard) { $help += @(Get-MissingToolHelp -ToolNames @($m)) }
        Write-QueryJson ([ordered]@{
            query          = 'patchTools'
            verdict        = $(if ($missingHard.Count -gt 0) { 'TOOLS_MISSING' } else { 'TOOLS_OK' })
            inf2cat        = [string]$inf2cat
            signtool       = [string]$signtool
            sevenZip       = [string]$seven
            sevenZipNeeded = [bool]$needSeven
            missing        = @($missingHard)
            help           = @($help | ForEach-Object { [string]$_ })
        })
        return
    }
    if ($missingHard.Count -gt 0) { Write-Output 'TOOLS_MISSING' } else { Write-Output 'TOOLS_OK' }
    Write-Output ("  Inf2Cat:  " + $(if ($inf2cat) { $inf2cat } else { 'NOT FOUND' }))
    Write-Output ("  signtool: " + $(if ($signtool) { $signtool } else { 'NOT FOUND' }))
    Write-Output ("  7z:       " + $(if (-not $needSeven) { 'NOT NEEDED' } elseif ($seven) { $seven } else { 'NOT FOUND' }))
    foreach ($m in $missingHard) {
        foreach ($h in (Get-MissingToolHelp -ToolNames @($m))) { Write-Output $h }
    }
    return
}

if ($CheckNvAppStaged) {
    # Placement matters: this answers WITHOUT a source, like -CheckPatchTools above, and must
    # therefore return before the "pass exactly one of -SourceExePath/-SourcePackagePath" check.
    $pkg = Find-NvAppStagedPackage
    if ($Json) {
        if ($pkg) {
            Write-QueryJson ([ordered]@{ query = 'nvAppStaged'; verdict = 'NVAPP_STAGED'; path = $pkg.Path
                version = [string]$pkg.Version; staged = $pkg.Modified.ToString('yyyy-MM-dd HH:mm') })
        } else {
            Write-QueryJson ([ordered]@{ query = 'nvAppStaged'; verdict = 'NVAPP_NONE' })
        }
        return
    }
    if ($pkg) {
        Write-Output 'NVAPP_STAGED'
        Write-Output ("  Path: " + $pkg.Path)
        Write-Output ("  Version: " + $(if ($pkg.Version) { $pkg.Version } else { 'unknown' }))
        Write-Output ("  Staged: " + $pkg.Modified.ToString('yyyy-MM-dd HH:mm'))
    } else {
        Write-Output 'NVAPP_NONE'
    }
    return
}

function Get-SourceReport {
    if ($SourceExePath) { return (Test-DriverSource -ExePath $SourceExePath) }
    return (Test-DriverSource -PackagePath $SourcePackagePath)
}

if ([bool]$SourceExePath -eq [bool]$SourcePackagePath) {
    throw @"
Pass exactly one of -SourceExePath or -SourcePackagePath, not both/neither.

Examples:
  .\Invoke-DriverPatchPipeline.ps1 -SourceExePath "C:\Downloads\610.88-desktop-...-whql.exe"
  .\Invoke-DriverPatchPipeline.ps1 -SourcePackagePath "C:\NVIDIA\610.88-desktop-...-whql"
"@
}

# A universal build stays "<source>_Patched", exactly as before, which also keeps every folder
# made before pruning existed correctly labelled. A pruned build gets the GPU it was built for
# appended, because that package installs on nothing else and the folder name is the only thing
# telling two of them apart later.
$outputSuffix = "_Patched"
if ($PruneForeignOemInfs) { $outputSuffix = "_Patched_" + (Get-LocalGpuTag) }

$usingExe = [bool]$SourceExePath
if ($usingExe) {
    $SourceExePath = (Resolve-Path -LiteralPath $SourceExePath).Path
    if (-not $OutputPath) { $OutputPath = Get-DefaultOutputPath -SourcePath $SourceExePath -IsExe -Suffix $outputSuffix }
}
else {
    $SourcePackagePath = (Resolve-Path -LiteralPath $SourcePackagePath).Path
    if (-not (Test-DriverPackageRoot $SourcePackagePath)) {
        throw "`"$SourcePackagePath`" doesn't look like an unpacked driver package root (expected setup.exe, setup.cfg, and a Display.Driver folder)."
    }
    # Beside the source - except for a package NVIDIA App staged, whose folder belongs to NVIDIA
    # App: that one lands in the user's Downloads instead. The rule lives in Get-DefaultOutputPath.
    if (-not $OutputPath) { $OutputPath = Get-DefaultOutputPath -SourcePath $SourcePackagePath -Suffix $outputSuffix }
}

# The GUI needs the same answer before it starts, for its question about an output folder that
# already exists and to launch setup.exe afterwards. Rather than reimplementing the naming rule in
# C# and letting the two drift, it asks here and uses whatever comes back.
if ($ShowOutputPath) {
    if ($Json) { Write-QueryJson ([ordered]@{ query = 'outputPath'; outputPath = $OutputPath }) }
    else { Write-Output $OutputPath }
    return
}

if ($CheckSource) {
    $src = Get-SourceReport
    if ($Json) {
        Write-QueryJson ([ordered]@{ query = 'source'; verdict = $(if ($src.Ok) { 'SOURCE_OK' } else { 'SOURCE_UNTRUSTED' })
            problems = @($src.Problems); notes = @($src.Notes) })
        return
    }
    if ($src.Ok) { Write-Output 'SOURCE_OK' } else { Write-Output 'SOURCE_UNTRUSTED' }
    foreach ($p in $src.Problems) { Write-Output "  $p" }
    foreach ($n in $src.Notes) { Write-Output "  $n" }
    return
}

if (Test-Path -LiteralPath $OutputPath) {
    throw "Output path already exists: $OutputPath`nRemove it or pass a different -OutputPath - this script never overwrites a previous run."
}

# Everything below is built in "<output>.partial" and renamed to the real name as the very last
# step. Before this, a run that failed after the unpack - the verification gate, Inf2Cat, signtool -
# left its half-done work under the FINAL name: a "<source>_Patched" folder with setup.exe, patched
# INFs and NVIDIA's now-invalid catalog, indistinguishable from a finished package until someone
# tried to install it. Now the final name exists only for a package that passed every step. A
# rename within one folder is atomic, so there is no moment at which the final name is half-filled.
$workPath = $OutputPath.TrimEnd('\') + '.partial'

# --- Gate: a pruned build needs a GPU worth pruning for ----------------------------------------
# Deliberately placed before the tool/certificate preflight and therefore before the multi-GB
# unpack, and deliberately AFTER the -ShowOutputPath return so the GUI can still ask for the
# folder name on a machine that fails this.
#
# Only Detected-and-nothing-covered stops the run. UNKNOWN does not: if no GPU can be read there
# is nothing to judge, Remove-ForeignOemInfs.ps1 already backs off to keeping every whitelist INF
# in that case, and a detection quirk must not be what refuses a run.
if ($PruneForeignOemInfs) {
    $support = Get-LocalGpuSupportReport -Path $WhitelistPath
    $detail = ($support.Detail -join "`n")

    if ($support.Verdict -eq 'UNSUPPORTED' -and -not $AllowUnsupportedGpu) {
        throw @"
Nothing to unlock on this machine, and a for-this-PC-only build was requested.

$detail

"Build for this PC only" (-PruneForeignOemInfs) throws away every display INF that cannot match
this machine. None of the $($support.Report.EntryCount) whitelist entries can match it either, so what would come out is
NVIDIA's own driver for a GPU it already supports, re-signed with a certificate Windows does not
trust until you tick the installer's cert box or run Approve-DriverPatchCert.ps1. That is all
cost and no unlock, so the run stops here instead of spending an hour proving it.

What you probably want instead:
  - Untick "Build for this PC only" in the GUI, or drop -PruneForeignOemInfs on the command line.
    A universal build keeps all $($support.Report.EntryCount) whitelist entries and installs on the machine that has the
    locked GPU - building it here is the normal way to make a package for a different PC.
  - Pass -AllowUnsupportedGpu if you want the pruned build anyway and know why.
"@
    }

    if ($support.Verdict -eq 'UNSUPPORTED') {
        Write-Warning "No GPU in this machine is one whitelist.json unlocks - continuing only because -AllowUnsupportedGpu was passed. This package will unlock nothing here."
        Write-Host $detail -ForegroundColor DarkGray
    }
    elseif ($support.Verdict -eq 'UNKNOWN') {
        Write-Warning "Could not read any NVIDIA display GPU from this machine, so a pruned build cannot be checked against it. Continuing; Remove-ForeignOemInfs.ps1 keeps every whitelist INF when it has no hardware to go on."
    }
    else {
        Write-Host "Pruned build target:" -ForegroundColor DarkGray
        Write-Host $detail -ForegroundColor DarkGray
    }
    Write-Host ""
}

# --- Gate: is the source genuinely NVIDIA's? ---------------------------------------------------
# Everything this run produces is re-signed with a certificate the machine trusts as a root, so the
# input is checked before anything else is spent on it: an .exe by its own Authenticode signature
# (which covers the appended archive), a folder by NVIDIA's signed catalog.
if ($SkipSourceVerification) {
    Write-Warning "Source verification skipped (-SkipSourceVerification): this run will re-sign whatever the source contains."
}
else {
    Write-Host "Verifying the source is NVIDIA's..." -ForegroundColor DarkGray
    $src = Get-SourceReport
    foreach ($n in $src.Notes) { Write-Host "  $n" -ForegroundColor DarkGray }
    if (-not $src.Ok) {
        throw ("The source is not verifiably NVIDIA's, so it will not be patched and re-signed:`n  " + ($src.Problems -join "`n  ") +
               "`nUse the original download from nvidia.com. If you trust this source for another reason, re-run with -SkipSourceVerification.")
    }
}

# --- Preflight -------------------------------------------------------------------------------
# Resolve every external tool AND the signing identity before unpacking or copying anything.
# Both used to be discovered late, which meant a missing SDK or an unavailable signing key only
# surfaced after a multi-GB extraction/copy had already been paid for.
Write-Host "Preflight: checking tools and signing identity..." -ForegroundColor DarkGray

$tools = Assert-PatchTools -NeedSevenZip:$usingExe -SevenZipPath $SevenZipPath -Inf2CatPath $Inf2CatPath -SignToolPath $SignToolPath
# Assert-PatchTools already threw if no 7z-compatible CLI could be found and the source is a .exe,
# so by here the CLI is known and this line is only the machine telling you which one it picked.
if ($usingExe) {
    Write-Host "  7z:       $($tools.SevenZip)" -ForegroundColor DarkGray
}
Write-Host "  Inf2Cat:  $($tools.Inf2Cat)" -ForegroundColor DarkGray
Write-Host "  signtool: $($tools.SignTool)" -ForegroundColor DarkGray

$certificatesDir = Join-Path (Split-Path $PSScriptRoot -Parent) "Certificates"
$defaultPfx = Join-Path $certificatesDir "DriverPatchSigning.pfx"

# Prefer a private key that is already in Cert:\CurrentUser\My. Reading a public .cer needs no
# password at all, so when the key for that cert is in the store we can sign with
# `signtool /sha1` and never ask for anything - on this run or any future driver release.
# Get-SigningCerCandidates is the one candidate order every script shares: the .cer beside an
# explicit .pfx, then DriverPatchSigning_<thumbprint>.cer newest first, then the legacy name.
$cerCandidates = Get-SigningCerCandidates -CertificatesDir $certificatesDir -PfxPath $PfxPath

# One-time key (the default since 1.3.0) or a kept one. A one-time run looks for no existing key at
# all: it mints its own certificate at the signing step and deletes the key right after signing, so
# the certificate that gets trusted can never sign anything else. Up to 1.2.1 one key stayed in
# Cert:\CurrentUser\My for good, usable by anything running as this user for as long as its
# certificate sat in LocalMachine\Root.
$oneTimeKey = ((Get-SigningKeyMode -KeepSigningKey:$KeepSigningKey -CertThumbprint $CertThumbprint -PfxPath $PfxPath) -eq 'OneTime')
# Thumbprint of a one-time certificate whose key is still in the store. Set when it is minted,
# cleared when the key is deleted; the finally block at the end deletes it if the run dies between.
$oneTimeKeyPending = $null

# With a kept key: when no .cer leads to a key - most often because the Certificates folder was
# deleted or emptied - the store is searched by subject before anything new is minted. Without
# that, the run would mint a fresh certificate and the old-key cleanup would then delete the
# existing one, and its key is non-exportable, so it would be gone for good. An explicit -PfxPath
# turns the search off: the caller has said which certificate to use.
$signingCert = $null
if (-not $oneTimeKey) {
    $signingCert = Resolve-SigningCertificate -Thumbprint $CertThumbprint -CerPathCandidates $cerCandidates -SearchStore:(-not $PfxPath)
}
$generateNewCert = $false
$importedFromPfx = $false

if ($oneTimeKey) {
    $generateNewCert = $true
    Write-Host "  cert:     one-time - minted for this run, its private key is deleted right after signing" -ForegroundColor Green
    Write-Host "            (-KeepSigningKey reuses one key across runs instead)" -ForegroundColor DarkGray
}
elseif ($signingCert) {
    Write-Host "  cert:     $($signingCert.Thumbprint) (from certificate store - no password needed)" -ForegroundColor Green
}
else {
    if (-not $PfxPath -and (Test-Path -LiteralPath $defaultPfx)) { $PfxPath = $defaultPfx }

    if ($PfxPath) {
        if (-not (Test-Path -LiteralPath $PfxPath)) { throw "Pfx not found: $PfxPath" }
        Write-Host "  cert:     $PfxPath (private key not in this machine's store, so its password is required)" -ForegroundColor Yellow
        if (-not $PfxPassword) {
            if ($NonInteractive) {
                throw @"
The signing certificate's private key is not in Cert:\CurrentUser\My, so the .pfx password is
required - but none was supplied and prompting is disabled.

Fix it once and every future run becomes passwordless:
  Import-PfxCertificate -FilePath "$PfxPath" -CertStoreLocation Cert:\CurrentUser\My
"@
            }
            $PfxPassword = Read-Host -AsSecureString -Prompt "Password for $PfxPath"
        }
        # Import once, now: a wrong password fails before the copy, and signing then runs from the
        # store like every other run - signtool's /f /p form would put the password on its command
        # line for every process listing to read.
        $signingCert = Import-SigningPfx -PfxPath $PfxPath -Password $PfxPassword
        $importedFromPfx = $true
        $PfxPassword = $null
    }
    else {
        # Nothing to validate and nothing to ask for: the new certificate's key is created
        # non-exportable and stays in Cert:\CurrentUser\My, so there is no .pfx and therefore no
        # password involved even on a first-ever run.
        $generateNewCert = $true
        Write-Host "  cert:     none found - a new one will be generated in $certificatesDir (no password needed)" -ForegroundColor Yellow
    }
}
Write-Host ""

# Boot state, read from the registry (no elevation, no dependence on the display language). Up to
# 1.2.1 this warned that the result "cannot load" with Secure Boot on or Test Signing off. That was
# wrong - see Get-BootSigningAdvice - and the only thing left worth saying is that Test Signing,
# if it is on, is not needed for this package.
try {
    $bootAdvice = @(Get-BootSigningAdvice -State (Get-BootSigningState))
    if ($bootAdvice.Count) {
        foreach ($w in $bootAdvice) { Write-Warning $w }
        Write-Host ""
    }
} catch { }

$totalSteps = 5   # copy/unpack, whitelist, RM override, certificate, sign
if ($PruneForeignOemInfs)         { $totalSteps++ }
if (-not $SkipOptionalComponents) { $totalSteps++ }
if (-not $SkipPatchVerification)  { $totalSteps++ }
if (-not $SkipSetupCertOption)    { $totalSteps++ }
$stepNum = 0
function Step-Banner {
    param([string]$Text)
    $script:stepNum++
    Write-Host "`n=== ${script:stepNum}/${totalSteps}: $Text ===" -ForegroundColor Magenta
}

# A work folder left by an earlier failed run is, by its name, never a finished package: it is
# removed here rather than turned into a second "already exists" refusal.
if (Test-Path -LiteralPath $workPath) {
    Write-Host "Removing the unfinished work folder of an earlier run: $workPath" -ForegroundColor DarkGray
    Remove-Item -LiteralPath $workPath -Recurse -Force
}
$outputParent = Split-Path $OutputPath -Parent
if ($outputParent -and -not (Test-Path -LiteralPath $outputParent)) {
    New-Item -ItemType Directory -Path $outputParent -Force | Out-Null
}

try {
    if ($usingExe) {
        Step-Banner "Unpacking installer"
        & (Join-Path $PSScriptRoot "Unpack-DriverExe.ps1") -ExePath $SourceExePath -OutputPath $workPath -SevenZipPath $tools.SevenZip
    }
    else {
        Step-Banner "Copying package"
        Write-Host "  $SourcePackagePath"
        Write-Host "  -> $workPath"
        Copy-Item -LiteralPath $SourcePackagePath -Destination $workPath -Recurse
    }

    # Whitelist INFs the prune step removed on purpose. The later steps warn about a whitelist INF
    # they cannot find, because that normally means NVIDIA renamed or dropped it - but in a pruned
    # build an INF whose entries name no hardware in this PC is removed deliberately (e.g. nvami.inf,
    # all RTX A3000m, on an A2000m box). Passing the list along turns those into plain notes, so the
    # warning keeps its meaning for a real rename.
    $prunedWhitelistInfs = @()

    if ($PruneForeignOemInfs) {
        # Runs FIRST, before any patching, so every later step has fewer INFs to walk: the whitelist
        # patch, the RM override, the verification gate and above all the catalog rebuild. Measured on
        # 616.86, pruning 43 INFs down to 2 took the rebuild from ~3000 s to 385 s.
        $displayDriverDir = Join-Path $workPath "Display.Driver"
        $whitelistInfNames = @((Get-Content -LiteralPath $WhitelistPath -Raw | ConvertFrom-Json).PSObject.Properties.Name)
        $presentBeforePrune = @($whitelistInfNames | Where-Object {
            @(Resolve-WhitelistInf -DisplayDriverPath $displayDriverDir -InfName $_).Count -gt 0 })

        Step-Banner "Pruning OEM INFs that cannot match this machine"
        & (Join-Path $PSScriptRoot "Remove-ForeignOemInfs.ps1") `
            -PackageRoot $workPath `
            -WhitelistPath $WhitelistPath `
            -KeepInf $KeepInf

        $prunedWhitelistInfs = @($presentBeforePrune | Where-Object {
            @(Resolve-WhitelistInf -DisplayDriverPath $displayDriverDir -InfName $_).Count -eq 0 })
    }

    Step-Banner "Patching device/subsystem whitelist"
    & (Join-Path $PSScriptRoot "Add-ExtraGpuSupport.ps1") `
        -DisplayDriverPath (Join-Path $workPath "Display.Driver") `
        -WhitelistPath $WhitelistPath `
        -PrunedInf $prunedWhitelistInfs

    Step-Banner "Adding RM capability override (VRAM size / compute fix)"
    & (Join-Path $PSScriptRoot "Add-RmCapabilityOverride.ps1") `
        -DisplayDriverPath (Join-Path $workPath "Display.Driver")

    if (-not $SkipOptionalComponents) {
        # Make PhysX and the NVIDIA App behave for the unlocked GPUs the way they do for the ones
        # NVIDIA supports out of the box. Both are gated on per-device INF feature flags that NVIDIA
        # sets unevenly, and a missing flag makes the component vanish from the installer with no
        # message. Runs before the gate so the catalog is built from fully-final INFs.
        Step-Banner "Enabling PhysX / NVIDIA App for the unlocked GPUs"
        & (Join-Path $PSScriptRoot "Enable-OptionalComponents.ps1") `
            -PackageRoot $workPath `
            -WhitelistPath $WhitelistPath `
            -PrunedInf $prunedWhitelistInfs
    }

    if (-not $SkipPatchVerification) {
        # The gate. Signing is the point of no return for a mistake: Inf2Cat will build a catalog
        # from unpatched INFs and signtool will sign it, producing a package that looks finished and
        # has no working unlock. This re-reads the INFs and refuses to go on unless the patches are
        # actually there.
        Step-Banner "Verifying the patch actually applied"
        & (Join-Path $PSScriptRoot "Test-DriverPatch.ps1") `
            -DisplayDriverPath (Join-Path $workPath "Display.Driver") `
            -WhitelistPath $WhitelistPath `
            -PrunedInf $prunedWhitelistInfs
    }

    # The catalog is rebuilt BEFORE any certificate exists. Inf2Cat is the long part of a run -
    # minutes for a pruned build, about an hour for a universal one - and it needs no key. In the
    # first cut of 1.3.0 the one-time certificate was minted before it, so its key sat in
    # Cert:\CurrentUser\My, usable by anything running as this user, for that whole time. Now the
    # key exists only between the minting below and the end of signtool: seconds.
    Step-Banner "Rebuilding catalog"
    & (Join-Path $PSScriptRoot "Sign-DriverPackage.ps1") `
        -DisplayDriverPath (Join-Path $workPath "Display.Driver") `
        -Inf2CatPath $tools.Inf2Cat -SignToolPath $tools.SignTool -CatalogOnly

    Step-Banner "Signing certificate + signing catalog"
    if ($signingCert) {
        Write-Host "  Reusing the certificate already in this machine's store - no password needed."
        Write-Host "    Subject:    $($signingCert.Subject)"
        Write-Host "    Thumbprint: $($signingCert.Thumbprint)"
        Write-Host "    Expires:    $($signingCert.NotAfter)"
        if ($importedFromPfx) { Write-Host "  (imported from $PfxPath during preflight)" -ForegroundColor DarkGray }
        Write-Host "  (remove it from Cert:\CurrentUser\My, or pass -CertThumbprint, to use a different one)" -ForegroundColor DarkGray
        # Found through the store search rather than a .cer file: put its public half back on disk so
        # Approve-DriverPatchCert.ps1 and the next run find it the ordinary way.
        $restoredCer = Save-SigningCerIfMissing -Certificate $signingCert -CertificatesDir $certificatesDir
        if ($restoredCer) {
            Write-Host "  Its public .cer was missing from $certificatesDir - re-exported it to:" -ForegroundColor Yellow
            Write-Host "    $restoredCer" -ForegroundColor Yellow
        }
    }
    elseif ($generateNewCert) {
        if ($oneTimeKey) { Write-Host "  Minting a one-time certificate for this run (public .cer in $certificatesDir)" }
        else { Write-Host "  No certificate found - generating a new one in $certificatesDir" }
        if (-not (Test-Path -LiteralPath $certificatesDir)) {
            New-Item -ItemType Directory -Path $certificatesDir -Force | Out-Null
        }
        # No password either way: the key is created non-exportable in Cert:\CurrentUser\My and
        # signing reads it from there, so there is no .pfx to protect. A kept key stays for later
        # runs; a one-time key is deleted below, as soon as the catalog is signed. A one-time
        # certificate gets a time-stamped subject so the trust entries it leaves behind can be told
        # apart (Get-OneTimeSigningSubject).
        $newCertArgs = @{ OutputDir = $certificatesDir }
        if ($oneTimeKey) { $newCertArgs['Subject'] = Get-OneTimeSigningSubject }
        $newThumb = & (Join-Path $PSScriptRoot "New-DriverSigningCert.ps1") @newCertArgs
        $newThumb = ([string](@($newThumb) | Select-Object -Last 1)).Trim()
        if (-not $newThumb) { throw "New-DriverSigningCert.ps1 did not return a thumbprint - cannot continue." }
        if ($oneTimeKey) { $oneTimeKeyPending = $newThumb; $oneTimeKeyMintedAt = Get-Date }
        $signingCert = Resolve-SigningCertificate -Thumbprint $newThumb
        Write-Host ""
        Write-Host "  NOTE: this new certificate is not trusted yet. The package installs once the installer's" -ForegroundColor Yellow
        Write-Host "  'Chameleon GPU cert.' box is left ticked, or after Approve-DriverPatchCert.ps1 (elevated)." -ForegroundColor Yellow
    }

    # Always from the store: a .pfx was imported during preflight, so no password travels any further.
    # -SignOnly: the catalog was built above; nothing between the minting and this call takes time.
    $signArgs = @{
        DisplayDriverPath = (Join-Path $workPath "Display.Driver")
        Inf2CatPath       = $tools.Inf2Cat
        SignToolPath      = $tools.SignTool
        SkipTimestamp     = $SkipTimestamp
        NonInteractive    = $NonInteractive
        CertThumbprint    = $signingCert.Thumbprint
        SignOnly          = $true
    }
    & (Join-Path $PSScriptRoot "Sign-DriverPackage.ps1") @signArgs

    # One-time key: gone the moment the catalog is signed, before anything else can go wrong.
    # $signingCert stays usable below - exporting the public half needs no key.
    if ($oneTimeKeyPending) {
        if (Remove-SigningKey -Thumbprint $oneTimeKeyPending) {
            # Said with the number, so a log shows how long the key was usable.
            $keyLife = [int][Math]::Ceiling(((Get-Date) - $oneTimeKeyMintedAt).TotalSeconds)
            Write-Host "  One-time signing key deleted from Cert:\CurrentUser\My after $keyLife s - nothing else can be signed as $oneTimeKeyPending." -ForegroundColor Green
            $oneTimeKeyPending = $null
        }
        # Not deleted: left set, so the finally block tries once more and then says so.
    }

    # Prune the pile of old driver-patch signing certificates from Cert:\CurrentUser\My, so repeated
    # runs don't leave a growing stack of self-signed signing keys. The certificate this run signed
    # with is protected; everything else matching the patch subject patterns is removed. Per-user My
    # store only, no elevation, no trust withdrawal, so it cannot break an already-patched package.
    # Trust-store cleanup stays opt-in via Remove-DriverPatchCert.ps1. Skip with -KeepAllOldCerts.
    #
    # Two deliberate limits. It runs only AFTER signing succeeded, so a failed run never costs a key.
    # And it is skipped on a run that had to mint a new certificate: the store search above found no
    # usable one, and deleting keys in the same run that replaced them leaves no way back if that was
    # a mistake. The next run, signing with the new certificate, prunes as usual.
    if ($oneTimeKey) {
        # A one-time run has no key of its own to protect and deletes nobody else's: an older kept
        # key may be the one a still-installed package is trusted through, it is non-exportable,
        # and whether to give it up is not this run's decision. It is only pointed out.
        $keptKeys = @(Get-ChildItem Cert:\CurrentUser\My -ErrorAction SilentlyContinue |
            Where-Object { $_.HasPrivateKey -and (Test-DriverPatchSubject $_.Subject) })
        if ($keptKeys.Count) {
            Write-Host ("  Note: " + $keptKeys.Count + " project signing key(s) from earlier runs are still in Cert:\CurrentUser\My:") -ForegroundColor Yellow
            foreach ($k in $keptKeys) { Write-Host ("    " + $k.Thumbprint + "  expires " + $k.NotAfter) -ForegroundColor Yellow }
            Write-Host "  This run did not use or remove them. Remove-DriverPatchCert.ps1 inventories them." -ForegroundColor Yellow
        }
    }
    elseif ($signingCert -and -not $KeepAllOldCerts) {
        if ($generateNewCert) {
            Write-Host "  Old signing keys in Cert:\CurrentUser\My left in place on this run, because it minted a new certificate." -ForegroundColor DarkGray
        }
        elseif ($importedFromPfx) {
            # A key brought in from another PC's .pfx must never cost this PC its own non-exportable key.
            Write-Host "  Old signing keys in Cert:\CurrentUser\My left in place on this run, because it signed with an imported .pfx." -ForegroundColor DarkGray
        }
        else {
            Remove-OldDriverPatchCerts -KeepThumbprint $signingCert.Thumbprint
        }
    }

    if (-not $SkipSetupCertOption) {
        Step-Banner "Adding opt-in cert-trust option to installer"
        # Add-SetupCertOption.ps1 needs the public .cer - exported fresh from the certificate that
        # actually signed, rather than assuming a same-named .cer sits next to it. No password needed.
        $tempCerPath = Join-Path ([System.IO.Path]::GetTempPath()) "GpuUnlockCert_$([guid]::NewGuid()).cer"
        [System.IO.File]::WriteAllBytes($tempCerPath, $signingCert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
        try {
            & (Join-Path $PSScriptRoot "Add-SetupCertOption.ps1") -PackageRoot $workPath -CerPath $tempCerPath -CertificatesDir $certificatesDir -KeepOlderTrustedCerts:$KeepOlderTrustedCerts -RemoveAfterInstall:$RemoveCertAfterInstall
        }
        finally {
            Remove-Item -LiteralPath $tempCerPath -ErrorAction SilentlyContinue
        }
    }

    # The last step, and the only one that creates the final name.
    Move-Item -LiteralPath $workPath -Destination $OutputPath
}
catch {
    if (Test-Path -LiteralPath $workPath) {
        Write-Warning "The run did not finish. Its unfinished work is in $workPath - kept for inspection, NOT an installable package, and removed automatically by the next run. $OutputPath was not created."
    }
    throw
}
finally {
    # A one-time key must not outlive its run, whether the run signed or died after minting.
    if ($oneTimeKeyPending) {
        if (Remove-SigningKey -Thumbprint $oneTimeKeyPending) {
            Write-Host "  One-time signing key $oneTimeKeyPending deleted from Cert:\CurrentUser\My." -ForegroundColor DarkGray
        }
        else {
            Write-Warning "The one-time signing key $oneTimeKeyPending could NOT be deleted and is still in Cert:\CurrentUser\My. Delete it yourself: Remove-Item Cert:\CurrentUser\My\$oneTimeKeyPending -DeleteKey"
        }
        $oneTimeKeyPending = $null
    }
}

Write-Host "`n=== Done ===" -ForegroundColor Green
Write-Host "Patched, signed package ready at: $OutputPath"
Write-Host ""
if (-not $SkipSetupCertOption) {
    Write-Host "setup.exe's Custom Installation Options now includes a 'Chameleon GPU cert.'" -ForegroundColor Green
    Write-Host "box, ticked by default. Left ticked it trusts the cert before the driver installs;" -ForegroundColor Green
    Write-Host "untick it and the install makes no trust changes." -ForegroundColor Green
    Write-Host ""
    Write-Host "Still available if you'd rather not use the installer checkbox:" -ForegroundColor Yellow
    Write-Host "  .\Approve-DriverPatchCert.ps1"
}
else {
    Write-Host "Not done (deliberately - see README.md): trusting the certificate on this machine." -ForegroundColor Yellow
    Write-Host "That's a separate, explicit step:" -ForegroundColor Yellow
    Write-Host "  .\Approve-DriverPatchCert.ps1"
}
Write-Host "Then install via pnputil, or run $OutputPath\setup.exe."
if ($oneTimeKey) {
    Write-Host ""
    Write-Host "Signed with a one-time certificate ($($signingCert.Thumbprint)); its private key no longer exists." -ForegroundColor DarkGray
    Write-Host "Each one-time package brings its own certificate. Trusting it (installer box or" -ForegroundColor DarkGray
    Write-Host "Approve-DriverPatchCert.ps1) replaces the older project certificates on this PC." -ForegroundColor DarkGray
}

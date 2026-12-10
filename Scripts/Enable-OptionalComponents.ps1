<#
.SYNOPSIS
  Makes PhysX and the NVIDIA App offered-and-tickable for the GPUs this toolkit unlocks, instead
  of being silently dropped by the installer.

.DESCRIPTION
  Whether setup.exe offers "PhysX System Software" and the NVIDIA App is not a fixed property of
  the installer. Both are gated by constraints in setup.cfg that read per-device feature flags out
  of the driver INF:

    Display.PhysX  <property name="Display.Driver!Feature.Physx" level="silent" .../>
    Display.NvApp  a CheckIfInfSupported / CheckIfGPUIsSupported constraint set

  Those flags are the INF's own `NVSupportPhysx = 1` and `NVSupportGFExperienceUDA = 1` lines,
  written per device install section. NVIDIA varies them by GPU family - in stock 616.64's main
  INF only 55 of 105 install sections carry the PhysX flag and only 28 carry the App flag - which
  is exactly why the installer offers these components on some hardware and not others. Because
  the constraints are `level="silent"`, a GPU without the flag makes the component vanish with no
  message at all.

  This script makes the flags consistent for the devices in whitelist.json. It resolves each
  whitelisted device line to the install Section it points at, and ensures that Section carries
  both flags.

  SHARED SECTIONS ARE CLONED, NOT EDITED. Most whitelisted devices get a freshly spliced
  SectionExtraGPU* section, and the captured template already contains both flags. A few entries
  instead REUSE an existing stock section, because Add-ExtraGpuSupport.ps1 prefers a section already
  valid for that chip. When such a section is also used by device lines that are not whitelist
  entries, it is copied as <section>_ChameleonOpt (with its companions) and only the whitelisted
  lines are pointed at the copy, so the flags never reach hardware NVIDIA did not flag.

  It does NOT remove the setup.cfg constraints. Deleting those would force the components on for
  every GPU including ones NVIDIA flagged as unsupported, which is a much broader change than
  making the unlocked GPUs behave like first-class ones.

  The NVIDIA App gets two more fixes, because it is the one component that can leave a machine worse
  off: setup.exe removes the installed App before it decides whether the bundled copy is an upgrade,
  and a same-version copy is then skipped - the driver installs and the App is gone. The
  CheckIfNotAnUpgrade constraint in setup.cfg (level="skip") and in NvApp.nvi (level="error") is
  turned into level="warn", so the bundled App installs instead. See step 2 in the body for the
  measurement.

.PARAMETER PackageRoot
  Root of the patched package. Must contain setup.cfg and Display.Driver.

.PARAMETER WhitelistPath
  Defaults to whitelist.json next to this script.

.PARAMETER Flags
  The INF feature flags to ensure. Defaults to the PhysX and NVIDIA App ones.

.PARAMETER PrunedInf
  Whitelist INF names the prune step removed on purpose; their absence is a note, not a warning.

.PARAMETER SkipInstallerSelectable
  Leave setup.cfg and NvApp.nvi alone. The INF flags are still applied, but the NVIDIA App stays
  locked on rather than becoming a row the user can untick, and its upgrade check keeps skipping the
  bundled copy when the installed one is the same version.

.EXAMPLE
  .\Enable-OptionalComponents.ps1 -PackageRoot "610.88_Patched"
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$PackageRoot,

    [string]$WhitelistPath,

    [string[]]$Flags = @('NVSupportPhysx', 'NVSupportGFExperienceUDA'),

    [switch]$SkipInstallerSelectable,

    [string[]]$PrunedInf = @()
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot "PatchToolDiscovery.ps1")

if (-not $WhitelistPath) { $WhitelistPath = Join-Path $PSScriptRoot "whitelist.json" }
if (-not (Test-Path -LiteralPath $WhitelistPath)) { throw "whitelist.json not found: $WhitelistPath" }

$displayDriver = Join-Path $PackageRoot "Display.Driver"
$setupCfg      = Join-Path $PackageRoot "setup.cfg"
if (-not (Test-Path -LiteralPath $displayDriver)) { throw "Display.Driver not found under $PackageRoot" }

$whitelist = Get-Content -LiteralPath $WhitelistPath -Raw | ConvertFrom-Json

# --- 1. INF feature flags -----------------------------------------------------------------------
$totalAdded = 0
$sectionsTouched = 0
$infsSeen = 0

foreach ($key in $whitelist.PSObject.Properties.Name) {
    $entries = $whitelist.$key
    $resolved = @(Resolve-WhitelistInf -DisplayDriverPath $displayDriver -InfName $key)
    if ($resolved.Count -eq 0) {
        if ($PrunedInf -contains $key) {
            Write-Host "$key was pruned from this package - its $($entries.Count) entries do not apply." -ForegroundColor DarkGray
        }
        else {
            Write-Warning "Neither $key nor a same-stem variant is present - skipping its $($entries.Count) entries."
        }
        continue
    }

    foreach ($r in $resolved) {
        $infsSeen++
        # Read through the shared reader so the writer below can put the file back with the encoding
        # and line endings it already had: Get-Content -Encoding UTF8 turns a legacy-codepage INF into
        # replacement characters that then get written back as real bytes.
        $state = Get-InfTextFile -Path $r.Path
        $lines = [System.Collections.Generic.List[string]](@($state.Lines))

        # Which lines do the whitelisted devices own? Every line for the entry counts, not just the
        # first: each [NVIDIA_Devices...] block has its own line, and they may point at different
        # sections. Matching is the patcher's own rule (Mode Entry).
        $ownLines = New-Object 'System.Collections.Generic.HashSet[int]'
        foreach ($e in $entries) {
            $from = 0
            while ($true) {
                $hit = Find-InfDeviceLine -Lines $lines -Start $from -Dev $e.dev -Subsys $e.subsys -Mode Entry
                if (-not $hit) { break }
                [void]$ownLines.Add($hit.Index)
                $from = $hit.Index + 1
            }
        }

        # A stock section that the unlocked GPUs share with devices NVIDIA itself lists gets cloned
        # before it is flagged, and only the whitelisted lines are pointed at the clone. Editing it
        # in place switched PhysX / the NVIDIA App on for every GPU sharing it, which is the broad
        # change this script exists to avoid.
        $cloned = 0
        $bodies = Get-InfSectionBody -Lines $lines
        $sharedBy = @{}
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($ownLines.Contains($i)) { continue }
            $p = Get-InfDeviceLine -Line $lines[$i]
            if ($p) { $sharedBy[$p.Section] = 1 + [int]$sharedBy[$p.Section] }
        }
        $cloneOf = @{}
        foreach ($i in @($ownLines)) {
            $p = Get-InfDeviceLine -Line $lines[$i]
            $s = $p.Section
            if (-not $sharedBy.ContainsKey($s) -or -not $bodies.ContainsKey($s)) { continue }
            if (-not $cloneOf.ContainsKey($s)) {
                $clone = $s + '_ChameleonOpt'
                $n = 1
                while ($bodies.ContainsKey($clone)) { $n++; $clone = $s + '_ChameleonOpt' + $n }
                $cloneOf[$s] = $clone
                [void]$lines.Add('')
                foreach ($name in @($bodies.Keys | Where-Object { $_ -eq $s -or $_.StartsWith($s + '.', [StringComparison]::OrdinalIgnoreCase) })) {
                    $lines.Add('[' + $clone + $name.Substring($s.Length) + ']')
                    foreach ($l in $bodies[$name]) { $lines.Add($l) }
                    $lines.Add('')
                }
                Write-Host ("  [$s] is shared with $($sharedBy[$s]) other device line(s) - cloned as [$clone] for the whitelisted GPUs only")
                $cloned++
            }
            $lines[$i] = [regex]::Replace($lines[$i], '(=\s*)' + [regex]::Escape($s) + '(\s*,)', '${1}' + $cloneOf[$s] + '${2}', 1)
        }

        # Index section bounds (after any clone), through the toolkit's shared header pattern.
        $bounds = @{}
        $current = $null
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $h = $script:InfSectionHeaderRx.Match($lines[$i])
            if ($h.Success) {
                if ($current) { $bounds[$current].End = $i }
                $current = $h.Groups[1].Value.Trim()
                if (-not $bounds.ContainsKey($current)) { $bounds[$current] = [PSCustomObject]@{ Start = $i; End = $lines.Count } }
            }
        }
        if ($current) { $bounds[$current].End = $lines.Count }

        $targets = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($i in $ownLines) { [void]$targets.Add((Get-InfDeviceLine -Line $lines[$i]).Section) }

        if ($targets.Count -eq 0) {
            Write-Warning "$($r.Name): none of the whitelisted devices are present. Run Add-ExtraGpuSupport.ps1 first."
            continue
        }

        Write-Host "`n=== $($r.Name) ===" -ForegroundColor Cyan
        Write-Host ("  $($targets.Count) install section(s) referenced by whitelisted devices")

        # Insert bottom-up so earlier indices stay valid.
        $ordered = @($targets | Where-Object { $bounds.ContainsKey($_) } |
                     Sort-Object -Property @{Expression = { $bounds[$_].Start }} -Descending)
        foreach ($t in @($targets | Where-Object { -not $bounds.ContainsKey($_) })) {
            Write-Warning "$($r.Name): device line points at [$t] but no such section exists - skipping."
        }

        $addedHere = 0
        foreach ($t in $ordered) {
            $start = $bounds[$t].Start
            $end   = $bounds[$t].End

            $missing = @()
            foreach ($f in $Flags) {
                $have = $false
                for ($j = $start + 1; $j -lt $end; $j++) {
                    $body = ($lines[$j] -split ';', 2)[0]
                    if ($body -match ('^\s*' + [regex]::Escape($f) + '\s*=\s*(\S*)')) {
                        $have = $true
                        # Present but switched off (= 0) is the same as absent for the installer. Only 0
                        # counts as off: NVIDIA also writes other values (NVSupportGFExperienceUDA = 11 on
                        # 38 stock sections), which are its own per-GPU decision and are left exactly as
                        # shipped. The value is replaced in place so a trailing "; comment" survives.
                        if ($Matches[1] -eq '0') {
                            $lines[$j] = [regex]::Replace($lines[$j], '^(\s*' + [regex]::Escape($f) + '\s*=\s*)\S*', '${1}1')
                            $missing += "$f (was 0)"
                        }
                        break
                    }
                }
                if (-not $have) { $missing += $f }
            }
            if ($missing.Count -eq 0) { continue }

            # Inside the body, ahead of any trailing blank or comment lines - the shared rule.
            $insertAt = Get-InfSectionIndex -Lines $lines -HeaderIndex $start -EndIndex $end
            foreach ($f in @($missing | Where-Object { $_ -notmatch '\(was ' })) { $lines.Insert($insertAt, "$f = 1") }

            Write-Host ("  + [$t] gained " + ($missing -join ', '))
            $addedHere += $missing.Count
            $sectionsTouched++
        }

        if ($addedHere -gt 0 -or $cloned -gt 0) {
            if ($PSCmdlet.ShouldProcess($r.Path, "Write component feature flags")) {
                Write-InfLines -Path $r.Path -Lines $lines -State $state
            }
            $totalAdded += $addedHere
        }
        else {
            Write-Host "  all referenced sections already carry every flag - nothing to do" -ForegroundColor DarkGray
        }
    }
}

if ($infsSeen -eq 0) {
    throw "None of the whitelist's INFs (or same-stem variants) exist under `"$displayDriver`" - check the path, or run Add-ExtraGpuSupport.ps1 first."
}

Write-Host ""
Write-Host "Added $totalAdded flag line(s) across $sectionsTouched section(s)." -ForegroundColor Green

# --- 2. The NVIDIA App: a row the user can untick, and a copy that actually installs -------------
# Two separate failures live in this one sub-package.
#
# (a) Display.NvApp ships disposition="default" userSelectable="false": pre-ticked and locked. PhysX
#     is already disposition="default" with no userSelectable restriction, so it needs nothing here -
#     once its feature flag is set it appears pre-ticked and can be unticked like any other row.
#
# (b) Display.NvApp carries <custom name="CheckIfNotAnUpgrade" level="skip">, and NvApp.nvi carries the
#     same check with level="error". Measured on 2026-12-10, 621.51 patched with 1.3.0: at
#     13:37:32-13:37:36 - before setup.exe had staged its own installer package at 13:38:00 - the
#     overlay was stopped, the App's folders under Program Files, ProgramData and LocalAppData went
#     away, and no Display.NvApp entry ever reached Installer2. The bundled App is 11.0.9.585 and so
#     was the installed one, so the upgrade check that runs after the removal answers "a newer or a
#     same version is present" - and SKIPS the component. The driver installed, the NVIDIA App was
#     gone, and nothing said so, because this package is continueOnFailure="true". That is the
#     reported failure: installing the patched package removed the user's NVIDIA App.
#     Level "warn" installs the bundled copy in that case and only reports the version, which is what
#     a driver package has to do once the App it found has already been removed from the machine.
#     Cost, accepted: a machine whose App is NEWER than the version the package bundles ends up with
#     the bundled one instead of keeping it. The alternative measured here is no App at all.
if (-not $SkipInstallerSelectable) {
    if (-not (Test-Path -LiteralPath $setupCfg)) {
        Write-Warning "setup.cfg not found under $PackageRoot - skipping both NVIDIA App setup.cfg changes."
    }
    else {
        # Read through the shared reader, and keep the original bytes for the rollback below. setup.cfg
        # is written by NVIDIA's own tooling, and a writer that always drops the BOM or always emits
        # UTF-8 edits bytes no patch intended to touch - which is exactly what the catalog then hashes.
        $cfgState = Get-InfTextFile -Path $setupCfg
        $cfg = $cfgState.Text
        $cfgOriginalBytes = [System.IO.File]::ReadAllBytes($setupCfg)
        $rx = [regex]'(?<open><sub-package\b[^>]*?\bname\s*=\s*"Display\.NvApp"[^>]*?>)'
        $m = $rx.Match($cfg)
        if (-not $m.Success) {
            Write-Warning "Could not find the Display.NvApp sub-package in setup.cfg - leaving it alone. The INF flags above still apply."
        }
        else {
            # Both edits stay inside this one sub-package, so the block is cut out once and edited as
            # a string: the file is never re-serialised, and no other sub-package can be touched.
            $blockEnd = $cfg.IndexOf('</sub-package>', $m.Index)
            if ($blockEnd -lt 0) {
                Write-Warning "The Display.NvApp sub-package in setup.cfg has no closing tag - leaving it alone."
            }
            else {
                $block = $cfg.Substring($m.Index, $blockEnd - $m.Index)
                $newBlock = $block

                # (a) Let the user untick the NVIDIA App.
                $open = $m.Groups['open'].Value
                if ($open -match 'userSelectable\s*=\s*"true"') {
                    Write-Host "NVIDIA App is already user-selectable in setup.cfg." -ForegroundColor DarkGray
                }
                else {
                    if ($open -match 'userSelectable\s*=\s*"[^"]*"') {
                        $newOpen = [regex]::Replace($open, 'userSelectable\s*=\s*"[^"]*"', 'userSelectable="true"')
                    }
                    else {
                        # No such attribute: add it just before the closing bracket.
                        $newOpen = $open -replace '\s*>$', ' userSelectable="true">'
                    }
                    $newBlock = $newBlock.Remove(0, $open.Length).Insert(0, $newOpen)
                }

                # (b) Install the bundled copy instead of skipping it as "not an upgrade".
                $gateRx = [regex]'<custom\b[^>]*\bname\s*=\s*"CheckIfNotAnUpgrade"[^>]*>'
                $gate = $gateRx.Match($newBlock)
                if (-not $gate.Success) {
                    Write-Warning "Display.NvApp has no CheckIfNotAnUpgrade constraint - the App install gate is left as shipped."
                }
                elseif ($gate.Value -match 'level\s*=\s*"warn"') {
                    Write-Host "The NVIDIA App install gate already warns instead of skipping - nothing to do." -ForegroundColor DarkGray
                }
                else {
                    $newGate = [regex]::Replace($gate.Value, 'level\s*=\s*"[^"]*"', 'level="warn"')
                    if ($newGate -eq $gate.Value) {
                        Write-Warning "Display.NvApp's CheckIfNotAnUpgrade constraint has no level attribute - the App install gate is left as shipped."
                    }
                    else {
                        $newBlock = $newBlock.Remove($gate.Index, $gate.Length).Insert($gate.Index, $newGate)
                    }
                }

                if ($newBlock -eq $block) {
                    Write-Host "NVIDIA App setup.cfg changes already applied - nothing to do." -ForegroundColor DarkGray
                }
                elseif ($PSCmdlet.ShouldProcess($setupCfg, "Make Display.NvApp selectable and installable")) {
                    Write-InfText -Path $setupCfg -Text $cfg.Remove($m.Index, $block.Length).Insert($m.Index, $newBlock) -State $cfgState

                    # Verify structurally rather than trusting the replaces, and put the file back if
                    # the edit did not come out as intended - the rollback writes the bytes it read, so
                    # a file that was untouched by a successful patch is byte-for-byte what it was.
                    try {
                        try { $xml = [xml]((Get-InfTextFile -Path $setupCfg).Text) }
                        catch { throw "setup.cfg is no longer valid XML after the edit. $_" }
                        $node = @($xml.GetElementsByTagName('sub-package')) | Where-Object { $_.name -eq 'Display.NvApp' } | Select-Object -First 1
                        if (-not $node) { throw "setup.cfg parses but Display.NvApp is gone." }
                        if ($node.userSelectable -ne 'true') { throw "Display.NvApp userSelectable is '$($node.userSelectable)', expected 'true'." }
                        if ($gate.Success) {
                            $gateNode = @($node.ChildNodes) |
                                Where-Object { $_.Name -eq 'constraints' } |
                                ForEach-Object { @($_.ChildNodes) } |
                                Where-Object { $_.name -eq 'CheckIfNotAnUpgrade' } |
                                Select-Object -First 1
                            if (-not $gateNode) { throw "setup.cfg parses but Display.NvApp no longer has a CheckIfNotAnUpgrade constraint." }
                            if ($gateNode.level -ne 'warn') { throw "Display.NvApp CheckIfNotAnUpgrade level is '$($gateNode.level)', expected 'warn'." }
                        }
                    }
                    catch {
                        try {
                            [System.IO.File]::WriteAllBytes($setupCfg, $cfgOriginalBytes)
                            Write-Warning "setup.cfg restored to its previous contents."
                        }
                        catch { Write-Warning "COULD NOT restore setup.cfg - re-copy it from the source package." }
                        throw
                    }
                    Write-Host "NVIDIA App is now a row the user can untick (disposition stays 'default', so it starts ticked)," -ForegroundColor Green
                    Write-Host "and it installs over an equal or newer copy instead of being skipped after the old one is gone." -ForegroundColor Green
                }
            }
        }
    }

    # (b) continues into the component manifest. setup.cfg decides whether the sub-package is taken;
    # this constraint is re-checked while it installs, and level="error" there would abort the very
    # install (a) was just unblocked.
    $nvAppNvi = Join-Path (Join-Path $PackageRoot "NvApp") "NvApp.nvi"
    if (-not (Test-Path -LiteralPath $nvAppNvi)) {
        Write-Warning "NvApp.nvi not found under $PackageRoot - this package does not bundle the NVIDIA App; the App install gate is left as shipped."
    }
    else {
        $nviState = Get-InfTextFile -Path $nvAppNvi
        $nviText = $nviState.Text
        $nviOriginalBytes = [System.IO.File]::ReadAllBytes($nvAppNvi)
        $nviGateRx = [regex]'<custom\b[^>]*\bname\s*=\s*"CheckIfNotAnUpgrade"[^>]*>'
        $nviGate = $nviGateRx.Match($nviText)
        if (-not $nviGate.Success) {
            Write-Warning "NvApp.nvi has no CheckIfNotAnUpgrade constraint - the App install gate is left as shipped."
        }
        elseif ($nviGate.Value -match 'level\s*=\s*"warn"') {
            Write-Host "NvApp.nvi already warns instead of erroring on the same version - nothing to do." -ForegroundColor DarkGray
        }
        else {
            $newNviGate = [regex]::Replace($nviGate.Value, 'level\s*=\s*"[^"]*"', 'level="warn"')
            if ($newNviGate -eq $nviGate.Value) {
                Write-Warning "NvApp.nvi's CheckIfNotAnUpgrade constraint has no level attribute - the App install gate is left as shipped."
            }
            elseif ($PSCmdlet.ShouldProcess($nvAppNvi, "Make NvApp.nvi's upgrade check a warning")) {
                Write-InfText -Path $nvAppNvi -Text $nviText.Remove($nviGate.Index, $nviGate.Length).Insert($nviGate.Index, $newNviGate) -State $nviState
                try {
                    try { $nviXml = [xml]((Get-InfTextFile -Path $nvAppNvi).Text) }
                    catch { throw "NvApp.nvi is no longer valid XML after the edit. $_" }
                    $nviNode = @($nviXml.GetElementsByTagName('custom')) | Where-Object { $_.name -eq 'CheckIfNotAnUpgrade' } | Select-Object -First 1
                    if (-not $nviNode) { throw "NvApp.nvi parses but its CheckIfNotAnUpgrade constraint is gone." }
                    if ($nviNode.level -ne 'warn') { throw "NvApp.nvi CheckIfNotAnUpgrade level is '$($nviNode.level)', expected 'warn'." }
                }
                catch {
                    try {
                        [System.IO.File]::WriteAllBytes($nvAppNvi, $nviOriginalBytes)
                        Write-Warning "NvApp.nvi restored to its previous contents."
                    }
                    catch { Write-Warning "COULD NOT restore NvApp.nvi - re-copy it from the source package." }
                    throw
                }
                Write-Host "NvApp.nvi now warns instead of erroring when the installed App is the same version." -ForegroundColor Green
            }
        }
    }
}

Write-Host ""
Write-Host "PhysX and the NVIDIA App will now be offered for the whitelisted GPUs, both ticked by" -ForegroundColor Green
Write-Host "default and both possible to untick under Custom Installation Options. Installing the" -ForegroundColor Green
Write-Host "package puts the bundled NVIDIA App back instead of skipping it as 'not an upgrade'." -ForegroundColor Green
Write-Host "The App install itself is not verified through a real install - confirm on your own hardware." -ForegroundColor Yellow

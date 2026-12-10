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

  IT ALSO CLEARS THE OPPOSITE FLAGS. NVIDIA writes NoNVAPPSupportUDA and NoNVAPPSupportOEM into a
  section to say "the NVIDIA App is not for this GPU", and the sections this toolkit splices are
  built from a template captured off an OEM display section - OEM builds ship their own software
  centre, so the template carries both of them. An unlocked GPU therefore inherited "no App"
  from the template while also being given the "App supported" flag, and the negative one wins:
  measured on 2026-12-10, 621.51 patched by 1.3.1 listed driver, cert, PhysX and HD Audio and no
  App at all, on a SectionExtraGPU25B8_1 that read

      NoNVAPPSupportOEM = 1
      NoNVAPPSupportUDA = 1
      NVSupportGFExperienceUDA = 1
      NVSupportPhysx = 1

  while a stock section on which NVIDIA does offer the App (Section001 of the same INF) carries
  the two NVSupport lines and neither NoNVAPPSupport line. So the NoNVAPPSupport* family is
  removed from the sections the whitelisted devices use - and only from those, with the same
  clone-before-edit rule - because a GPU this toolkit exists to unlock has to be offered the App
  NVIDIA ships in the package. A line that is already 0 is left where it is.

  SHARED SECTIONS ARE CLONED, NOT EDITED. Most whitelisted devices get a freshly spliced
  SectionExtraGPU* section, and the captured template already contains both flags. A few entries
  instead REUSE an existing stock section, because Add-ExtraGpuSupport.ps1 prefers a section already
  valid for that chip. When such a section is also used by device lines that are not whitelist
  entries, it is copied as <section>_ChameleonOpt (with its companions) and only the whitelisted
  lines are pointed at the copy, so the flags never reach hardware NVIDIA did not flag.

  It does NOT remove the constraints that read those INF flags. Deleting those would force the
  components on for every GPU including ones NVIDIA flagged as unsupported, which is a much broader
  change than making the unlocked GPUs behave like first-class ones. The one constraint it does
  remove is the NVIDIA App's "is this an upgrade" check - see below.

  The NVIDIA App gets two more fixes, because it is the one component that can leave a machine worse
  off. Its setup.cfg sub-package is `userSelectable="false"` (pre-ticked and locked), and both
  setup.cfg and NvApp.nvi carry a CheckIfNotAnUpgrade constraint that hides the component whenever
  the machine is recorded as already having the same or a newer App - which it is, because setup.exe
  deleted the App's files first and the installer's own record (Installer2\Configs) was left behind.
  The row never appeared, the driver installed, and the App was gone with nothing said. Both
  constraints are therefore REMOVED, not downgraded: a driver package that deletes the App has to be
  able to put it back. See step 2 in the body for the measurement.

.PARAMETER PackageRoot
  Root of the patched package. Must contain setup.cfg and Display.Driver.

.PARAMETER WhitelistPath
  Defaults to whitelist.json next to this script.

.PARAMETER Flags
  The INF feature flags to ensure. Defaults to the PhysX and NVIDIA App ones.

.PARAMETER PrunedInf
  Whitelist INF names the prune step removed on purpose; their absence is a note, not a warning.

.PARAMETER SkipInstallerSelectable
  Leave setup.cfg and NvApp.nvi alone. The INF flags are still applied - including removing the
  NoNVAPPSupport* off-switches - but the NVIDIA App stays locked on rather than becoming a row the
  user can untick, and its upgrade check stays in place, so the row can still be hidden on a machine
  the installer records as already having the App.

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
$totalRemoved = 0
$sectionsTouched = 0
$infsSeen = 0

# The App's off-switches. Matched by prefix rather than by exact name: NVIDIA has shipped both
# NoNVAPPSupportUDA and NoNVAPPSupportOEM in the same section, and the point is the whole family.
# Source of the behaviour, not a guess: the 621.51 INF's own Section001 (a section NVIDIA offers
# the App on) has neither line, the OEM-derived template this toolkit splices from has both.
$appBlockPrefix = 'NoNVAPPSupport'

# A section line that switches the App off, or $null. "= 0" is not an off-switch and is left alone,
# same rule the feature flags use; a trailing "; comment" does not hide the flag.
function Get-AppBlockFlag {
    param([string]$Line)
    $code = ($Line -split ';', 2)[0]
    if ($code -match ('^\s*(' + $appBlockPrefix + '\w*)\s*=\s*(\S*)')) {
        if ($Matches[2] -ne '0') { return $Matches[1] }
    }
    return $null
}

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
        $removedHere = 0
        foreach ($t in $ordered) {
            $start = $bounds[$t].Start
            $end   = $bounds[$t].End
            $touched = $false

            # Clear the App's off-switches first, bottom-up so the indices below stay valid, and
            # shrink $end as lines go: the flag scan and the insertion point both work on the
            # section as it will be written, not as it was read.
            $blocked = New-Object System.Collections.Generic.List[string]
            for ($j = $end - 1; $j -gt $start; $j--) {
                $off = Get-AppBlockFlag -Line $lines[$j]
                if (-not $off) { continue }
                $blocked.Insert(0, $off)
                $lines.RemoveAt($j)
                $end--
            }
            if ($blocked.Count -gt 0) {
                Write-Host ("  - [$t] no longer tells the installer to withhold the NVIDIA App (" + ($blocked -join ', ') + ")")
                $removedHere += $blocked.Count
                $touched = $true
            }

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
            if ($missing.Count -eq 0) {
                if ($touched) { $sectionsTouched++ }
                continue
            }

            # Inside the body, ahead of any trailing blank or comment lines - the shared rule.
            $insertAt = Get-InfSectionIndex -Lines $lines -HeaderIndex $start -EndIndex $end
            foreach ($f in @($missing | Where-Object { $_ -notmatch '\(was ' })) { $lines.Insert($insertAt, "$f = 1") }

            Write-Host ("  + [$t] gained " + ($missing -join ', '))
            $addedHere += $missing.Count
            $sectionsTouched++
        }

        if ($addedHere -gt 0 -or $removedHere -gt 0 -or $cloned -gt 0) {
            if ($PSCmdlet.ShouldProcess($r.Path, "Write component feature flags")) {
                Write-InfLines -Path $r.Path -Lines $lines -State $state
            }
            $totalAdded += $addedHere
            $totalRemoved += $removedHere
        }
        else {
            Write-Host "  all referenced sections already carry every flag and none block the App - nothing to do" -ForegroundColor DarkGray
        }
    }
}

if ($infsSeen -eq 0) {
    throw "None of the whitelist's INFs (or same-stem variants) exist under `"$displayDriver`" - check the path, or run Add-ExtraGpuSupport.ps1 first."
}

Write-Host ""
Write-Host "Added $totalAdded flag line(s) and removed $totalRemoved App-blocking line(s) across $sectionsTouched section(s)." -ForegroundColor Green

# Takes one self-closing element (the Match must cover it whole) out of a text, together with the
# indentation in front of it and the line break behind it when the element sits on a line of its own.
# Everything else is left untouched on purpose: the point is that only NVIDIA's element disappears,
# not that the XML gets rewritten.
function Remove-ConstraintElement {
    param([string]$Text, [System.Text.RegularExpressions.Match]$Match)

    $start = $Match.Index
    $end = $Match.Index + $Match.Length

    # Walk back over the indentation on this line.
    $lineStart = $start
    while ($lineStart -gt 0 -and ($Text[$lineStart - 1] -eq ' ' -or $Text[$lineStart - 1] -eq "`t")) {
        $lineStart--
    }

    # Alone on its line? Then take the whole line, so no blank line is left behind.
    if (($lineStart -eq 0) -or ($Text[$lineStart - 1] -eq "`n")) {
        $cutEnd = $end
        while ($cutEnd -lt $Text.Length -and ($Text[$cutEnd] -eq ' ' -or $Text[$cutEnd] -eq "`t")) { $cutEnd++ }
        if ($cutEnd -lt $Text.Length -and $Text[$cutEnd] -eq "`r") { $cutEnd++ }
        if ($cutEnd -lt $Text.Length -and $Text[$cutEnd] -eq "`n") { $cutEnd++ }
        return $Text.Remove($lineStart, $cutEnd - $lineStart)
    }

    return $Text.Remove($start, $Match.Length)
}

# --- 2. The NVIDIA App: a row the user can untick, and a copy that actually installs -------------
# Two separate failures live in this one sub-package.
#
# Before either of them: step 1 has already cleared the NoNVAPPSupport* lines from the sections the
# whitelisted GPUs use. That was the primary reason the row never appeared - the spliced section
# literally said "no NVIDIA App here" while carrying the App-supported flag as well. Measured
# 2026-12-10 on the 16:26 run of 621.51 patched by 1.3.1: no App row, with
#   [SectionExtraGPU25B8_1] NoNVAPPSupportOEM = 1 / NoNVAPPSupportUDA = 1
# against
#   [Section001]            no NoNVAPPSupport line at all
# in the same INF, and the App neither offered nor installed afterwards.
#
# (a) Display.NvApp ships disposition="default" userSelectable="false": pre-ticked and locked. PhysX
#     is already disposition="default" with no userSelectable restriction, so it needs nothing here -
#     once its feature flag is set it appears pre-ticked and can be unticked like any other row.
#
# (b) Display.NvApp carries <custom name="CheckIfNotAnUpgrade" level="skip">, and NvApp.nvi carries the
#     same check with level="error". That check asks "is the App already on this machine at the same
#     or a newer version", and when the answer is yes the component is dropped before it ever reaches
#     the options page - it is not merely skipped at install time.
#     What was measured on 2026-12-10 with 621.51:
#       - 13:37:32-13:37:36, before setup.exe had staged its own installer package (13:38:00), the App's
#         folders under Program Files, ProgramData and LocalAppData were emptied, and no Display.NvApp
#         entry ever reached Installer2. The driver installed; the App stayed gone.
#       - 15:47, 621.51 patched by 1.3.1: the setup.cfg the installer actually used
#         (Installer2\installer.{2CC4CD35-...}\setup.cfg) already carried userSelectable="true" and
#         level="warn", and the options page still listed only driver, cert, PhysX and HD Audio. Nothing
#         that level could change was reached: the row was already gone. Installer2 staged only the
#         App's EULA and Privacy Policy files, never the component.
#       - The machine's installer record still said the App was installed
#         (HKLM\SOFTWARE\NVIDIA Corporation\Installer2\Configs\Display.NvApp/11.0.9.585) while its
#         files had been deleted, so "a newer or a same version is present" was true forever.
#       - 15:51, second run after installing the App by hand: the App was removed again at 15:52:05 and
#         nothing was put back.
#     So the check is REMOVED from both files, not downgraded. A driver package that deletes the App
#     before it consults that check has to be able to put the bundled copy back; "warn" cannot, because
#     a hidden row never installs. The other constraints (OS, GPU, INF support flag) stay untouched, so
#     the App is still not offered on hardware NVIDIA does not flag.
#     Cost, accepted: a machine whose App is NEWER than the version the package bundles ends up with the
#     bundled one instead of keeping it. The alternative measured here is no App at all.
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

                # (b) Drop the "is this an upgrade" check, so the row is always offered. Removing the
                #     element is the only thing that works: a failing check hides the row before the
                #     options page, so no level setting can make the component installable again.
                $gateRx = [regex]'<custom\b[^>]*\bname\s*=\s*"CheckIfNotAnUpgrade"[^>]*>'
                $gate = $gateRx.Match($newBlock)
                if ($gate.Success) {
                    $newBlock = Remove-ConstraintElement -Text $newBlock -Match $gate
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
                            if ($gateNode) { throw "setup.cfg parses but Display.NvApp still carries its CheckIfNotAnUpgrade constraint." }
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
                    Write-Host "and the 'already installed' check is gone, so the bundled copy is installed over it instead." -ForegroundColor Green
                }
            }
        }
    }

    # (b) continues into the component manifest. setup.cfg decides whether the sub-package is offered;
    # the same constraint lives in NvApp.nvi and is re-checked while the component installs, where
    # level="error" would abort the very install setup.cfg was just made to allow.
    $nvAppNvi = Join-Path (Join-Path $PackageRoot "NvApp") "NvApp.nvi"
    if (-not (Test-Path -LiteralPath $nvAppNvi)) {
        Write-Warning "NvApp.nvi not found under $PackageRoot - this package does not bundle the NVIDIA App; the App's install checks are left as shipped."
    }
    else {
        $nviState = Get-InfTextFile -Path $nvAppNvi
        $nviText = $nviState.Text
        $nviOriginalBytes = [System.IO.File]::ReadAllBytes($nvAppNvi)
        $nviGateRx = [regex]'<custom\b[^>]*\bname\s*=\s*"CheckIfNotAnUpgrade"[^>]*>'
        $nviGate = $nviGateRx.Match($nviText)
        if (-not $nviGate.Success) {
            Write-Host "NvApp.nvi has no CheckIfNotAnUpgrade constraint - nothing to do." -ForegroundColor DarkGray
        }
        elseif ($PSCmdlet.ShouldProcess($nvAppNvi, "Remove NvApp.nvi's upgrade check")) {
            $beforeXml = [xml]$nviText
            $beforeCount = 0
            foreach ($block in $beforeXml.GetElementsByTagName('constraints')) {
                $beforeCount += @($block.ChildNodes | Where-Object { $_.NodeType -eq 'Element' }).Count
            }
            Write-InfText -Path $nvAppNvi -Text (Remove-ConstraintElement -Text $nviText -Match $nviGate) -State $nviState
            try {
                try { $nviXml = [xml]((Get-InfTextFile -Path $nvAppNvi).Text) }
                catch { throw "NvApp.nvi is no longer valid XML after the edit. $_" }
                $nviNode = @($nviXml.GetElementsByTagName('custom')) | Where-Object { $_.name -eq 'CheckIfNotAnUpgrade' } | Select-Object -First 1
                if ($nviNode) { throw "NvApp.nvi parses but still carries its CheckIfNotAnUpgrade constraint." }
                $afterCount = 0
                foreach ($block in $nviXml.GetElementsByTagName('constraints')) {
                    $afterCount += @($block.ChildNodes | Where-Object { $_.NodeType -eq 'Element' }).Count
                }
                if ($afterCount -ne ($beforeCount - 1)) {
                    throw "NvApp.nvi has $afterCount constraints, expected $($beforeCount - 1) - the edit took more than the upgrade check."
                }
            }
            catch {
                try {
                    [System.IO.File]::WriteAllBytes($nvAppNvi, $nviOriginalBytes)
                    Write-Warning "NvApp.nvi restored to its previous contents."
                }
                catch { Write-Warning "COULD NOT restore NvApp.nvi - re-copy it from the source package." }
                throw
            }
            Write-Host "NvApp.nvi no longer refuses to install the bundled App over a same-version record." -ForegroundColor Green
        }
    }
}

Write-Host ""
Write-Host "PhysX and the NVIDIA App will now be offered for the whitelisted GPUs, both ticked by" -ForegroundColor Green
Write-Host "default and both possible to untick under Custom Installation Options. The INF sections these" -ForegroundColor Green
Write-Host "GPUs use no longer say the App is unsupported, so the package can install its bundled copy." -ForegroundColor Green
Write-Host "The App install itself is not verified through a real install - confirm on your own hardware." -ForegroundColor Yellow

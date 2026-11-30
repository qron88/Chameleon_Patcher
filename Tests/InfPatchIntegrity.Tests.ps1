# Integration tests for the patch pipeline, run against a synthetic Display.Driver package that is
# small but structurally faithful to a real one:
#   * two [NVIDIA_Devices...] blocks - the whitelist patcher has to write into EVERY one of them,
#   * two [nv_miscBase_addreg__NN] sections whose bodies end in a comment line and a blank line,
#   * [Strings] last, ending in blank lines.
# Those tails exist on purpose: every insertion in this pipeline goes through Get-InfSectionIndex,
# whose whole job is to land the new line with the section body rather than in the blank gap before
# the next header, so a fixture without tails would not test the thing that broke between releases.
#
# The gate runs before the patch (it must refuse) and after it (it must pass), which is what makes
# this end-to-end rather than four unit tests that individually miss the wiring between them.
#
# Pester 3.4.0 syntax (the version shipped with PowerShell 5.1, so the same file runs on 5.1 and 7).
#
# Run:  Invoke-Pester Tests\InfPatchIntegrity.Tests.ps1

$ErrorActionPreference = 'Stop'

$script:RepoRoot = Split-Path $PSScriptRoot -Parent
$script:ScriptsDir = Join-Path $RepoRoot 'Scripts'
. (Join-Path $script:ScriptsDir 'PatchToolDiscovery.ps1')

# The fixture is data, not a here-string, so its content is not subject to any quoting rules.
$script:FixtureInf = @(
'[Version]'
'Signature = "$WINDOWS NT$"'
'Class = Display'
'ClassGuid = {4d36e968-e325-11ce-bfc1-08002be10318}'
'Provider = %NVIDIA%'
'CatalogFile = nv_dispi.cat'
'DriverVer = 10/01/2026,617.42.0.0'
''
'[Manufacturer]'
'%NVIDIA% = NVIDIA, NTamd64.10'
''
'[NVIDIA_Devices.NTamd64.10]'
'%NVIDIA_DEV.2704% = Section001, PCI\VEN_10DE&DEV_2704'
'%NVIDIA_DEV.2705% = Section001, PCI\VEN_10DE&DEV_2705&SUBSYS_123410DE'
''
'[NVIDIA_Devices.NTamd64.10.NTamd64]'
'%NVIDIA_DEV.2704% = Section001, PCI\VEN_10DE&DEV_2704'
''
'[Section001]'
'CopyFiles = Section001.CopyFiles'
'AddReg = nv_miscBase_addreg__01'
''
'[Section001.CopyFiles]'
'nvlddmkm.sys'
''
'[nv_miscBase_addreg__01]'
'HKR,,TestValue,0x00010001,1'
'; keep this comment at the end of the section'
''
'[nv_miscBase_addreg__02]'
'HKR,,OtherValue,%REG_DWORD%,0'
''
'[Strings]'
'NVIDIA = "NVIDIA Corporation"'
'REG_DWORD = 0x00010001'
'NVIDIA_DEV.2704 = "NVIDIA Fixture GPU A"'
'NVIDIA_DEV.2705 = "NVIDIA Fixture GPU B"'
''
''
)

# The GPU this fixture unlocks appears nowhere in the fixture, so the patcher has to build the whole
# section family from the captured template instead of reusing a section it found in the file.
$script:FixtureWhitelist = @(
'{'
'  "nv_dispi.inf": ['
'    {'
'      "dev": "2E46",'
'      "subsys": "14581558",'
'      "key": "NVIDIA_DEV.2E46",'
'      "description": "NVIDIA GeForce RTX 4060 Laptop GPU",'
'      "template_section_family": {'
'        "_base": ['
'          "AddReg = nv_miscBase_addreg__01",'
'          "FeatureScore = CF"'
'        ]'
'      }'
'    }'
'  ]'
'}'
)

$script:MatchLine = '%NVIDIA_DEV.2E46% = SectionExtraGPU2E46_1, PCI\VEN_10DE&DEV_2E46&SUBSYS_14581558'
$script:StringsLine = 'NVIDIA_DEV.2E46 = "NVIDIA GeForce RTX 4060 Laptop GPU"'

. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Writes a stock-looking package, BOM-less UTF-8 like NVIDIA's own INFs, and returns its paths.
# -SplitDeviceLine reproduces an entry continued with a trailing backslash, which every per-line
# matcher in this toolkit reads as an unrelated fragment - see the last Describe.
function New-FixturePackage {
    param([switch]$SplitDeviceLine, [string]$Hint = 'integrity')
    $dir = New-ScratchDir -Hint $Hint
    $driver = Join-Path $dir 'Display.Driver'
    New-Item -ItemType Directory -Path $driver -Force | Out-Null
    $broken = New-Object System.Collections.Generic.List[string]
    foreach ($l in $script:FixtureInf) {
        if ($SplitDeviceLine -and $l -eq '%NVIDIA_DEV.2704% = Section001, PCI\VEN_10DE&DEV_2704') {
            $broken.Add('%NVIDIA_DEV.2704% = Section001, PCI\VEN_10DE&DEV_2704&SUBSYS_14581558, \')
            $broken.Add('    DEV_2704')
        }
        else { $broken.Add($l) }
    }
    $inf = Join-Path $driver 'nv_dispi.inf'
    [System.IO.File]::WriteAllLines($inf, [string[]]$broken.ToArray(), (New-Object System.Text.UTF8Encoding($false)))
    $wl = Join-Path $dir 'whitelist.json'
    [System.IO.File]::WriteAllLines($wl, [string[]]$script:FixtureWhitelist, (New-Object System.Text.UTF8Encoding($false)))
    return [PSCustomObject]@{ Root = $dir; Driver = $driver; Inf = $inf; Whitelist = $wl }
}

# Header-index ranges for the sections under test, using the toolkit's own header pattern so the
# test cannot disagree with the code about where a section ends. End is exclusive.
function Get-SectionRanges {
    param([string[]]$Lines, [string]$HeaderRegex)
    $headers = New-Object System.Collections.Generic.List[int]
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($script:InfSectionHeaderRx.IsMatch($Lines[$i])) { $headers.Add($i) }
    }
    $ranges = @()
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match $HeaderRegex) {
            $end = $Lines.Count
            foreach ($h in $headers) { if ($h -gt $i) { $end = $h; break } }
            $ranges += [PSCustomObject]@{ Start = $i; End = $end }
        }
    }
    return $ranges
}

function Invoke-Gate {
    # One verification-gate run, returning the exception message (or $null) plus the Write-Host
    # report text, which is where the findings are actually listed.
    param([string]$Driver, [string]$Whitelist, [switch]$ReportOnly)
    $collected = New-Object System.Collections.Generic.List[string]
    $threw = $null
    $scriptPath = Join-Path $script:ScriptsDir 'Test-DriverPatch.ps1'
    # Collected line by line rather than assigned from the whole pipeline: the gate throws at the end
    # of a failed run, and an assignment interrupted by that throw loses the findings the caller,
    # with -ReportOnly, still wants to read.
    try {
        if ($ReportOnly) {
            & $scriptPath -DisplayDriverPath $Driver -WhitelistPath $Whitelist -ReportOnly 6>&1 |
                ForEach-Object { $collected.Add([string]$_) }
        }
        else {
            & $scriptPath -DisplayDriverPath $Driver -WhitelistPath $Whitelist 6>&1 |
                ForEach-Object { $collected.Add([string]$_) }
        }
    }
    catch { $threw = $_.Exception.Message }
    $text = $collected -join [Environment]::NewLine
    return [PSCustomObject]@{ Threw = $threw; Text = $text }
}

Describe 'Verification gate against an unpatched package' {
    $fx = New-FixturePackage -Hint 'gate-before'
    try {
        It 'names both real problems: the missing entry and the missing RM override' {
            $run = Invoke-Gate -Driver $fx.Driver -Whitelist $fx.Whitelist -ReportOnly
            $run.Threw | Should BeNullOrEmpty
            $run.Text | Should Match 'verification FAILED'
            $run.Text | Should Match 'DEV_2E46&SUBSYS_14581558'
            $run.Text | Should Match 'missing RM1457588'
        }
        It 'throws rather than letting an unpatched package reach the signing step' {
            $run = Invoke-Gate -Driver $fx.Driver -Whitelist $fx.Whitelist
            $run.Threw | Should Not BeNullOrEmpty
            $run.Threw | Should Match 'NOT correctly patched'
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'Whitelist patcher on the fixture package' {
    $fx = New-FixturePackage -Hint 'whitelist'
    try {
        & (Join-Path $script:ScriptsDir 'Add-ExtraGpuSupport.ps1') -DisplayDriverPath $fx.Driver -WhitelistPath $fx.Whitelist | Out-Null

        It 'adds the entry to every [NVIDIA_Devices...] block, not just the first one' {
            $lines = [System.IO.File]::ReadAllLines($fx.Inf)
            $blocks = @(Get-SectionRanges -Lines $lines -HeaderRegex '^\[NVIDIA_Devices')
            $blocks.Count | Should Be 2
            foreach ($b in $blocks) {
                $hits = @($lines[($b.Start + 1)..($b.End - 1)] | Where-Object { $_ -eq $script:MatchLine })
                $hits.Count | Should Be 1
            }
        }

        It 'splices the template family with its body intact' {
            $lines = [System.IO.File]::ReadAllLines($fx.Inf)
            $new = @(Get-SectionRanges -Lines $lines -HeaderRegex '^\[SectionExtraGPU2E46_1\]$')
            $new.Count | Should Be 1
            $body = $lines[($new[0].Start + 1)..($new[0].End - 1)]
            (@($body | Where-Object { $_ -eq 'AddReg = nv_miscBase_addreg__01' }).Count) | Should Be 1
            (@($body | Where-Object { $_ -eq 'FeatureScore = CF' }).Count) | Should Be 1
        }

        It 'defines the %token% in [Strings] with the body, above the blank tail' {
            $lines = [System.IO.File]::ReadAllLines($fx.Inf)
            $strings = @(Get-SectionRanges -Lines $lines -HeaderRegex '^\[Strings\]$')
            $strings.Count | Should Be 1
            $added = [array]::IndexOf($lines, $script:StringsLine)
            $added | Should BeGreaterThan $strings[0].Start
            $added | Should BeLessThan $strings[0].End
            # An insert at the section EndIndex would leave the definition below the blank lines, and
            # the line above it would be blank instead of the last real definition.
            $lines[$added - 1] | Should Be 'NVIDIA_DEV.2705 = "NVIDIA Fixture GPU B"'
            $tail = @($lines[($added + 1)..($strings[0].End - 1)] | Where-Object { $_.Trim() -ne '' })
            $tail.Count | Should Be 0
        }

        It 'leaves the gate failing only on the RM override, which is not its job' {
            $run = Invoke-Gate -Driver $fx.Driver -Whitelist $fx.Whitelist -ReportOnly
            $run.Threw | Should BeNullOrEmpty
            $run.Text | Should Match 'missing RM1457588'
            $run.Text | Should Not Match 'not present: DEV_2E46'
            # Without -ReportOnly the same findings stop the pipeline dead: a whitelist splice with no
            # RM override is not a shippable package, and this is the assertion that says so.
            $strict = Invoke-Gate -Driver $fx.Driver -Whitelist $fx.Whitelist
            $strict.Threw | Should Not BeNullOrEmpty
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'RM override and the full pipeline on the fixture package' {
    $fx = New-FixturePackage -Hint 'full'
    try {
        & (Join-Path $script:ScriptsDir 'Add-ExtraGpuSupport.ps1') -DisplayDriverPath $fx.Driver -WhitelistPath $fx.Whitelist | Out-Null
        & (Join-Path $script:ScriptsDir 'Add-RmCapabilityOverride.ps1') -DisplayDriverPath $fx.Driver | Out-Null

        It 'adds the override to every nv_miscBase_addreg section exactly once' {
            $lines = [System.IO.File]::ReadAllLines($fx.Inf)
            $misc = @(Get-SectionRanges -Lines $lines -HeaderRegex '^\[nv_miscBase_addreg__\d+\]$')
            $misc.Count | Should Be 2
            foreach ($m in $misc) {
                $hits = @($lines[($m.Start + 1)..($m.End - 1)] | Where-Object { $_ -match 'RM1457588' })
                $hits.Count | Should Be 1
            }
        }

        It 'puts the override with the section body, before the trailing comment' {
            $lines = [System.IO.File]::ReadAllLines($fx.Inf)
            $misc = @(Get-SectionRanges -Lines $lines -HeaderRegex '^\[nv_miscBase_addreg__01\]$')
            $rm = [array]::IndexOf($lines, 'HKR,,RM1457588,%REG_DWORD%,1')
            $rm | Should BeGreaterThan $misc[0].Start
            $rm | Should BeLessThan $misc[0].End
            $lines[$rm - 1] | Should Be 'HKR,,TestValue,0x00010001,1'
            $lines[$rm + 1] | Should Be '; keep this comment at the end of the section'
        }

        It 'certifies the fully patched package' {
            $run = Invoke-Gate -Driver $fx.Driver -Whitelist $fx.Whitelist
            $run.Threw | Should BeNullOrEmpty
            $run.Text | Should Match 'PASSED'
            $run.Text | Should Not Match 'problem'
        }

        It 'is idempotent - a second pass changes nothing' {
            $before = [System.IO.File]::ReadAllText($fx.Inf)
            & (Join-Path $script:ScriptsDir 'Add-ExtraGpuSupport.ps1') -DisplayDriverPath $fx.Driver -WhitelistPath $fx.Whitelist | Out-Null
            & (Join-Path $script:ScriptsDir 'Add-RmCapabilityOverride.ps1') -DisplayDriverPath $fx.Driver | Out-Null
            $after = [System.IO.File]::ReadAllText($fx.Inf)
            $after | Should Be $before
        }

        It 'keeps the INF BOM-less UTF-8 with CRLF line endings' {
            $bytes = [System.IO.File]::ReadAllBytes($fx.Inf)
            ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should Be $false
            $text = [System.Text.Encoding]::UTF8.GetString($bytes)
            ($text -split "`r`n").Count | Should BeGreaterThan 1
            # A lone LF not preceded by CR would mean something rewrote the file with Unix endings.
            $lone = @([regex]::Matches($text, '(?<!\r)\n'))
            $lone.Count | Should Be 0
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'Package whose device entry is split across two physical lines' {
    $fx = New-FixturePackage -Hint 'continued' -SplitDeviceLine
    try {
        It 'warns that it could only read one physical line at a time' {
            $gateWarnings = @()
            & (Join-Path $script:ScriptsDir 'Test-DriverPatch.ps1') -DisplayDriverPath $fx.Driver -WhitelistPath $fx.Whitelist -ReportOnly -WarningVariable gateWarnings -WarningAction SilentlyContinue | Out-Null
            $joined = ($gateWarnings -join ' | ')
            $joined | Should Match 'continued line'
            $joined | Should Match 'nv_dispi.inf'
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

# --- 1.0.6: a fixture whose stock install section looks like a real one ---------------------------
# The first fixture's Section001 shares almost nothing with the captured template, so the donor merge
# never engages on it. This one is what a newer NVIDIA release looks like: the stock section does
# every job the template does, plus one the template was captured before (nv_new_copyfiles - on real
# 621.x packages that job is nv_ngx_builtins_copyfiles).
function New-DonorFixturePackage {
    param([string]$Hint = 'donor')
    $inf = @(
    '[Version]'
    'Signature = "$WINDOWS NT$"'
    'Class = Display'
    'Provider = %NVIDIA%'
    'CatalogFile = NV_DISP.CAT'
    ''
    '[NVIDIA_Devices.NTamd64.10]'
    '%NVIDIA_DEV.2704% = Section001, PCI\VEN_10DE&DEV_2704'
    ''
    '[Section001]'
    'AddReg = nv_miscBase_addreg__01'
    'CopyFiles = nv_sys_copyfiles'
    'DelReg = nv_dch_delreg'
    'CopyFiles = nv_new_copyfiles__01'
    'FeatureScore = CF'
    'NVSupportPhysx = 1'
    'NVSupportGFExperienceUDA = 1'
    ''
    '[nv_sys_copyfiles]'
    'nvlddmkm.sys'
    ''
    '[nv_new_copyfiles__01]'
    'nvngx_new.dll'
    ''
    '[nv_dch_delreg]'
    'HKR,,Old'
    ''
    '[nv_miscBase_addreg__01]'
    'HKR,,TestValue,0x00010001,1'
    ''
    '[Strings]'
    'NVIDIA = "NVIDIA Corporation"'
    'REG_DWORD = 0x00010001'
    'NVIDIA_DEV.2704 = "NVIDIA Fixture GPU A"'
    )
    $wl = @(
    '{ "nv_dispi.inf": [ {'
    '  "dev": "2E46", "subsys": "14581558", "key": "NVIDIA_DEV.2E46",'
    '  "description": "NVIDIA GeForce RTX 4060 Laptop GPU",'
    '  "template_section_family": { "_base": ['
    '    "AddReg = nv_miscBase_addreg__01", "CopyFiles = nv_sys_copyfiles", "DelReg = nv_dch_delreg",'
    '    "FeatureScore = CF", "NVSupportPhysx = 1", "NVSupportGFExperienceUDA = 1" ] } } ] }'
    )
    $dir = New-ScratchDir -Hint $Hint
    $driver = Join-Path $dir 'Display.Driver'
    New-Item -ItemType Directory -Path $driver -Force | Out-Null
    $infPath = Join-Path $driver 'nv_dispi.inf'
    [System.IO.File]::WriteAllLines($infPath, [string[]]$inf, (New-Object System.Text.UTF8Encoding($false)))
    $wlPath = Join-Path $dir 'whitelist.json'
    [System.IO.File]::WriteAllLines($wlPath, [string[]]$wl, (New-Object System.Text.UTF8Encoding($false)))
    return [PSCustomObject]@{ Root = $dir; Driver = $driver; Inf = $infPath; Whitelist = $wlPath }
}

Describe 'Captured template brought up to date with the release (1.0.6)' {
    $fx = New-DonorFixturePackage -Hint 'donor'
    try {
        & (Join-Path $script:ScriptsDir 'Add-ExtraGpuSupport.ps1') -DisplayDriverPath $fx.Driver -WhitelistPath $fx.Whitelist | Out-Null
        & (Join-Path $script:ScriptsDir 'Add-RmCapabilityOverride.ps1') -DisplayDriverPath $fx.Driver | Out-Null

        It 'gives the spliced section the job its closest stock section does and the template lacks' {
            $lines = [System.IO.File]::ReadAllLines($fx.Inf)
            $new = @(Get-SectionRanges -Lines $lines -HeaderRegex '^\[SectionExtraGPU2E46_1\]$')
            $new.Count | Should Be 1
            $body = $lines[($new[0].Start + 1)..($new[0].End - 1)]
            (@($body | Where-Object { $_ -eq 'CopyFiles = nv_new_copyfiles__01' }).Count) | Should Be 1
        }
        It 'certifies the package' {
            $run = Invoke-Gate -Driver $fx.Driver -Whitelist $fx.Whitelist
            $run.Threw | Should BeNullOrEmpty
            $run.Text | Should Match 'PASSED'
        }
        It 'fails the gate when a spliced section lacks that job - what the 1.0.5 patcher produced on 621.x' {
            $lines = @([System.IO.File]::ReadAllLines($fx.Inf) | Where-Object { $_ -ne 'CopyFiles = nv_new_copyfiles__01' -or $true })
            $new = @(Get-SectionRanges -Lines $lines -HeaderRegex '^\[SectionExtraGPU2E46_1\]$')[0]
            $kept = New-Object System.Collections.Generic.List[string]
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($i -gt $new.Start -and $i -lt $new.End -and $lines[$i] -eq 'CopyFiles = nv_new_copyfiles__01') { continue }
                $kept.Add($lines[$i])
            }
            [System.IO.File]::WriteAllLines($fx.Inf, [string[]]$kept.ToArray(), (New-Object System.Text.UTF8Encoding($false)))
            $run = Invoke-Gate -Driver $fx.Driver -Whitelist $fx.Whitelist -ReportOnly
            $run.Text | Should Match 'lacks what its closest stock section \[Section001\] carries'
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'PhysX / NVIDIA App flags on a stock section other GPUs share (1.0.6)' {
    # Entry 2704/14581558: the stock INF has a bare DEV_2704 line, so the patcher reuses Section001,
    # which NVIDIA's own 2704 and 2705 lines also use. Flagging Section001 in place would switch the
    # components on for those devices too.
    $fx = New-FixturePackage -Hint 'shared'
    try {
        $wl = (Get-Content -LiteralPath $fx.Whitelist -Raw).Replace('"2E46"', '"2704"').Replace('NVIDIA_DEV.2E46', 'NVIDIA_DEV.2704X')
        [System.IO.File]::WriteAllText($fx.Whitelist, $wl, (New-Object System.Text.UTF8Encoding($false)))
        & (Join-Path $script:ScriptsDir 'Add-ExtraGpuSupport.ps1') -DisplayDriverPath $fx.Driver -WhitelistPath $fx.Whitelist | Out-Null
        & (Join-Path $script:ScriptsDir 'Add-RmCapabilityOverride.ps1') -DisplayDriverPath $fx.Driver | Out-Null
        & (Join-Path $script:ScriptsDir 'Enable-OptionalComponents.ps1') -PackageRoot $fx.Root -WhitelistPath $fx.Whitelist -WarningAction SilentlyContinue | Out-Null
        $lines = [System.IO.File]::ReadAllLines($fx.Inf)

        It 'leaves the shared stock section without the flags' {
            $s = @(Get-SectionRanges -Lines $lines -HeaderRegex '^\[Section001\]$')[0]
            (@($lines[($s.Start + 1)..($s.End - 1)] | Where-Object { $_ -match '^NVSupport' })).Count | Should Be 0
        }
        It 'puts them on a clone that keeps the stock body' {
            $c = @(Get-SectionRanges -Lines $lines -HeaderRegex '^\[Section001_ChameleonOpt\]$')
            $c.Count | Should Be 1
            $body = $lines[($c[0].Start + 1)..($c[0].End - 1)]
            ($body -contains 'NVSupportPhysx = 1') | Should Be $true
            ($body -contains 'NVSupportGFExperienceUDA = 1') | Should Be $true
            ($body -contains 'AddReg = nv_miscBase_addreg__01') | Should Be $true
        }
        It 'points only the whitelisted lines at the clone' {
            (@($lines | Where-Object { $_ -match 'SUBSYS_14581558' -and $_ -match 'Section001_ChameleonOpt' })).Count | Should Be 2
            (@($lines | Where-Object { $_ -eq '%NVIDIA_DEV.2704% = Section001, PCI\VEN_10DE&DEV_2704' })).Count | Should Be 2
            (@($lines | Where-Object { $_ -eq '%NVIDIA_DEV.2705% = Section001, PCI\VEN_10DE&DEV_2705&SUBSYS_123410DE' })).Count | Should Be 1
        }
        It 'still certifies the package' {
            $run = Invoke-Gate -Driver $fx.Driver -Whitelist $fx.Whitelist -ReportOnly
            (($run.Text -split "`n") | Where-Object { $_ -match '^\s+- ' }) -join ' / ' | Should BeNullOrEmpty
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'RM override next to a comment that mentions it (1.0.6)' {
    $fx = New-FixturePackage -Hint 'rmcomment'
    try {
        $lines = [System.Collections.Generic.List[string]]([System.IO.File]::ReadAllLines($fx.Inf))
        $lines.Insert($lines.IndexOf('HKR,,OtherValue,%REG_DWORD%,0') + 1, '; RM1457588 is added by the patch toolkit')
        [System.IO.File]::WriteAllLines($fx.Inf, [string[]]$lines.ToArray(), (New-Object System.Text.UTF8Encoding($false)))
        & (Join-Path $script:ScriptsDir 'Add-RmCapabilityOverride.ps1') -DisplayDriverPath $fx.Driver | Out-Null

        It 'still writes the directive - a comment is not the override' {
            $after = [System.IO.File]::ReadAllLines($fx.Inf)
            $m = @(Get-SectionRanges -Lines $after -HeaderRegex '^\[nv_miscBase_addreg__02\]$')[0]
            (@($after[($m.Start + 1)..($m.End - 1)] | Where-Object { $_ -eq 'HKR,,RM1457588,%REG_DWORD%,1' })).Count | Should Be 1
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'Spliced section names never collide (1.0.6)' {
    $fx = New-FixturePackage -Hint 'names'
    try {
        # A section of that name already in the file - from an earlier run, or anywhere else.
        $lines = [System.Collections.Generic.List[string]]([System.IO.File]::ReadAllLines($fx.Inf))
        $at = $lines.IndexOf('[Strings]')
        foreach ($l in @('[SectionExtraGPU2E46_1]', 'AddReg = nv_miscBase_addreg__02', '')) { $lines.Insert($at, $l); $at++ }
        [System.IO.File]::WriteAllLines($fx.Inf, [string[]]$lines.ToArray(), (New-Object System.Text.UTF8Encoding($false)))
        & (Join-Path $script:ScriptsDir 'Add-ExtraGpuSupport.ps1') -DisplayDriverPath $fx.Driver -WhitelistPath $fx.Whitelist | Out-Null

        It 'picks the next free name instead of merging into the existing section' {
            $after = [System.IO.File]::ReadAllLines($fx.Inf)
            (@($after | Where-Object { $_ -eq '[SectionExtraGPU2E46_1]' })).Count | Should Be 1
            (@($after | Where-Object { $_ -eq '[SectionExtraGPU2E46_2]' })).Count | Should Be 1
            (@($after | Where-Object { $_ -match '^%NVIDIA_DEV\.2E46% = SectionExtraGPU2E46_2,' })).Count | Should Be 2
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}


Describe 'Package path containing wildcard characters (1.0.7)' {
    # "[1]" is what a browser appends to a duplicate download. Path parameters used to go through
    # Test-Path / Get-ChildItem / Resolve-Path without -LiteralPath, which read it as a character class.
    $fx = New-FixturePackage -Hint 'br[1]'
    try {
        It 'patches and certifies a package whose folder name has [ ] in it' {
            & (Join-Path $script:ScriptsDir 'Add-ExtraGpuSupport.ps1') -DisplayDriverPath $fx.Driver -WhitelistPath $fx.Whitelist | Out-Null
            & (Join-Path $script:ScriptsDir 'Add-RmCapabilityOverride.ps1') -DisplayDriverPath $fx.Driver | Out-Null
            & (Join-Path $script:ScriptsDir 'Enable-OptionalComponents.ps1') -PackageRoot $fx.Root -WhitelistPath $fx.Whitelist -WarningAction SilentlyContinue | Out-Null
            $run = Invoke-Gate -Driver $fx.Driver -Whitelist $fx.Whitelist
            $run.Threw | Should BeNullOrEmpty
            $run.Text | Should Match 'PASSED'
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'Feature flags NVIDIA already set on a shared section (1.0.7)' {
    # Only "= 0" is switched off. NVIDIA also ships other values (NVSupportGFExperienceUDA = 11 on 38
    # stock sections); those used to be flattened to "= 1" with their comment dropped.
    $fx = New-FixturePackage -Hint 'flags'
    try {
        $lines = [System.Collections.Generic.List[string]]([System.IO.File]::ReadAllLines($fx.Inf))
        $at = $lines.IndexOf('[Section001]') + 1
        $lines.Insert($at, 'NVSupportGFExperienceUDA = 11 ; nvidia decision')
        $lines.Insert($at, 'NVSupportPhysx = 0 ; was off')
        [System.IO.File]::WriteAllLines($fx.Inf, [string[]]$lines.ToArray(), (New-Object System.Text.UTF8Encoding($false)))
        $wl = (Get-Content -LiteralPath $fx.Whitelist -Raw).Replace('"2E46"', '"2704"').Replace('NVIDIA_DEV.2E46', 'NVIDIA_DEV.2704X')
        [System.IO.File]::WriteAllText($fx.Whitelist, $wl, (New-Object System.Text.UTF8Encoding($false)))
        & (Join-Path $script:ScriptsDir 'Add-ExtraGpuSupport.ps1') -DisplayDriverPath $fx.Driver -WhitelistPath $fx.Whitelist | Out-Null
        & (Join-Path $script:ScriptsDir 'Enable-OptionalComponents.ps1') -PackageRoot $fx.Root -WhitelistPath $fx.Whitelist -WarningAction SilentlyContinue | Out-Null
        $out = [System.IO.File]::ReadAllLines($fx.Inf)
        $c = @(Get-SectionRanges -Lines $out -HeaderRegex '^\[Section001_ChameleonOpt\]$')[0]
        $body = $out[($c.Start + 1)..($c.End - 1)]

        It 'switches a flag that is 0 to 1' {
            ($body -contains 'NVSupportPhysx = 1') | Should Be $true
        }
        It 'leaves a flag NVIDIA set to another value exactly as shipped' {
            ($body -contains 'NVSupportGFExperienceUDA = 11') | Should Be $true
            (@($body | Where-Object { $_ -match '^NVSupportGFExperienceUDA' })).Count | Should Be 1
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'Installer cert option when Display.Driver already has a <dependencies> block (1.0.7)' {
    $dir = New-ScratchDir -Hint 'setupcfg'
    try {
        New-Item -ItemType Directory -Path (Join-Path $dir 'Display.Driver') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $dir 'dummy.cer'), 'x')
        $cfg = @(
            '<?xml version="1.0" encoding="utf-8"?>'
            '<setup>'
            '	<install>'
            '		<sub-package name="Display.Driver" disposition="critical">'
            '			<properties>'
            '			</properties>'
            '			<dependencies>'
            '				<package package="Other" type="before"/>'
            '			</dependencies>'
            '		</sub-package>'
            '	</install>'
            '</setup>'
        ) -join "`r`n"
        [System.IO.File]::WriteAllText((Join-Path $dir 'setup.cfg'), $cfg, (New-Object System.Text.UTF8Encoding($false)))
        & (Join-Path $script:ScriptsDir 'Add-SetupCertOption.ps1') -PackageRoot $dir -CerPath (Join-Path $dir 'dummy.cer') -WarningAction SilentlyContinue | Out-Null
        $xml = New-Object System.Xml.XmlDocument
        $xml.Load((Join-Path $dir 'setup.cfg'))

        It 'adds the dependency to the existing block instead of a second one' {
            $dd = $xml.SelectSingleNode("//sub-package[@name='Display.Driver']")
            @($dd.SelectNodes('dependencies')).Count | Should Be 1
            @($dd.SelectNodes("dependencies/package[@package='GpuUnlockCert']")).Count | Should Be 1
            @($dd.SelectNodes("dependencies/package[@package='Other']")).Count | Should Be 1
        }
    }
    finally { Remove-ScratchDir -Path $dir }
}

Describe 'Installer cert option replaces older project certificates (1.3.0)' {
    # A real (in-memory) certificate as the .cer, so the script knows which certificate stays.
    function New-FixturePackage {
        $dir = New-ScratchDir -Hint 'certrow'
        New-Item -ItemType Directory -Path (Join-Path $dir 'Display.Driver') -Force | Out-Null
        $thumbprint = New-TestCerFile -Path (Join-Path $dir 'new.cer') -Subject 'CN=Chameleon Project - Fixture'
        $cfg = @(
            '<?xml version="1.0" encoding="utf-8"?>'
            '<setup>'
            '	<install>'
            '		<sub-package name="Display.Driver" disposition="critical">'
            '		</sub-package>'
            '	</install>'
            '</setup>'
        ) -join "`r`n"
        [System.IO.File]::WriteAllText((Join-Path $dir 'setup.cfg'), $cfg, (New-Object System.Text.UTF8Encoding($false)))
        return [PSCustomObject]@{ Dir = $dir; Thumbprint = $thumbprint }
    }
    function Get-NviPhases {
        param([string]$Dir)
        $nvi = New-Object System.Xml.XmlDocument
        $nvi.Load((Join-Path $Dir 'GpuUnlockCert\GpuUnlockCert.nvi'))
        return [PSCustomObject]@{ Doc = $nvi; Exes = @($nvi.SelectNodes('//phases/exe')) }
    }
    $oldA = '11' * 20
    $oldB = '22' * 20

    It 'adds certutil -delstore phases for the given thumbprints, after the -addstore phases' {
        $fx = New-FixturePackage
        try {
            & (Join-Path $script:ScriptsDir 'Add-SetupCertOption.ps1') -PackageRoot $fx.Dir -CerPath (Join-Path $fx.Dir 'new.cer') `
                -SupersededThumbprint @($oldA, $oldB, $fx.Thumbprint) -WarningAction SilentlyContinue | Out-Null
            $p = Get-NviPhases -Dir $fx.Dir
            $verbs = @($p.Exes | ForEach-Object { @($_.arg)[0].value })
            @($verbs | Where-Object { $_ -eq '-addstore' }).Count | Should Be 4
            @($verbs | Where-Object { $_ -eq '-delstore' }).Count | Should Be 8
            # Every removal comes after every addition: the new certificate is trusted first.
            ([array]::LastIndexOf($verbs, '-addstore') -lt [array]::IndexOf($verbs, '-delstore')) | Should Be $true
            $removed = @($p.Exes | Where-Object { @($_.arg)[0].value -eq '-delstore' } | ForEach-Object { @($_.arg)[2].value } | Sort-Object -Unique)
            ($removed -join ',') | Should Be ($oldA + ',' + $oldB)
            # The certificate being embedded is never on its own removal list, even if handed in.
            ($removed -contains $fx.Thumbprint) | Should Be $false
            $p.Doc.OuterXml | Should Match 'It also removes 2 older certificate'
        }
        finally { Remove-ScratchDir -Path $fx.Dir }
    }
    It 'adds no removal phase with -KeepOlderTrustedCerts, or when there is nothing to remove' {
        foreach ($extra in @(@{ KeepOlderTrustedCerts = $true; SupersededThumbprint = @($oldA) }, @{ SupersededThumbprint = @() })) {
            $fx = New-FixturePackage
            try {
                & (Join-Path $script:ScriptsDir 'Add-SetupCertOption.ps1') -PackageRoot $fx.Dir -CerPath (Join-Path $fx.Dir 'new.cer') @extra -WarningAction SilentlyContinue | Out-Null
                $p = Get-NviPhases -Dir $fx.Dir
                @($p.Exes | Where-Object { @($_.arg)[0].value -eq '-delstore' }).Count | Should Be 0
                @($p.Exes).Count | Should Be 4
                $p.Doc.OuterXml | Should Not Match 'It also removes'
            }
            finally { Remove-ScratchDir -Path $fx.Dir }
        }
    }
    It 'also removes the certificates of earlier packages found as .cer files in the Certificates folder' {
        # What makes a universal package clean up on ANOTHER PC: the build PC's trust stores say
        # nothing about that machine, but the Certificates folder holds the public certificate of
        # every package this patcher built before. Superset checks, because the default list also
        # includes whatever project certificates the machine running the tests happens to trust.
        function New-CerFile {
            param([string]$Dir, [string]$Subject, [string]$Name)
            return (New-TestCerFile -Path (Join-Path $Dir $Name) -Subject $Subject)
        }
        $fx = New-FixturePackage
        $certDir = New-ScratchDir -Hint 'certdir'
        try {
            # The package's own certificate has to be a project certificate with the EKU here, and
            # it sits in the folder too - exactly as after a real run.
            $newTp = New-CerFile -Dir $certDir -Subject 'CN=Chameleon Project - This package' -Name 'DriverPatchSigning_NEW.cer'
            $old1 = New-CerFile -Dir $certDir -Subject 'CN=Chameleon Project - Earlier package 1' -Name 'DriverPatchSigning_OLD1.cer'
            $old2 = New-CerFile -Dir $certDir -Subject 'CN=Chameleon Project - Earlier package 2' -Name 'DriverPatchSigning_OLD2.cer'
            $foreign = New-CerFile -Dir $certDir -Subject 'CN=Someone Else' -Name 'DriverPatchSigning_FOREIGN.cer'
            $ignored = New-CerFile -Dir $certDir -Subject 'CN=Chameleon Project - Not a signing export' -Name 'other.cer'
            [System.IO.File]::WriteAllText((Join-Path $certDir 'DriverPatchSigning_BROKEN.cer'), 'x')
            & (Join-Path $script:ScriptsDir 'Add-SetupCertOption.ps1') -PackageRoot $fx.Dir -CerPath (Join-Path $certDir 'DriverPatchSigning_NEW.cer') `
                -CertificatesDir $certDir -WarningAction SilentlyContinue | Out-Null
            $removed = @((Get-NviPhases -Dir $fx.Dir).Exes | Where-Object { @($_.arg)[0].value -eq '-delstore' } | ForEach-Object { @($_.arg)[2].value } | Sort-Object -Unique)
            ($removed -contains $old1) | Should Be $true
            ($removed -contains $old2) | Should Be $true
            ($removed -contains $newTp) | Should Be $false      # never the certificate being trusted
            ($removed -contains $foreign) | Should Be $false    # the identity check applies to files too
            ($removed -contains $ignored) | Should Be $false    # only DriverPatchSigning*.cer are read
        }
        finally { Remove-ScratchDir -Path $fx.Dir; Remove-ScratchDir -Path $certDir }
    }
    It 'adds no cleanup component unless asked' {
        $fx = New-FixturePackage
        try {
            & (Join-Path $script:ScriptsDir 'Add-SetupCertOption.ps1') -PackageRoot $fx.Dir -CerPath (Join-Path $fx.Dir 'new.cer') `
                -SupersededThumbprint @() -WarningAction SilentlyContinue | Out-Null
            (Test-Path -LiteralPath (Join-Path $fx.Dir 'GpuUnlockCertCleanup')) | Should Be $false
            [System.IO.File]::ReadAllText((Join-Path $fx.Dir 'setup.cfg')) | Should Not Match 'GpuUnlockCertCleanup'
        }
        finally { Remove-ScratchDir -Path $fx.Dir }
    }
    It 'with -RemoveAfterInstall adds a component that runs after Display.Driver and removes the embedded certificate' {
        $fx = New-FixturePackage
        try {
            & (Join-Path $script:ScriptsDir 'Add-SetupCertOption.ps1') -PackageRoot $fx.Dir -CerPath (Join-Path $fx.Dir 'new.cer') `
                -SupersededThumbprint @($oldA) -RemoveAfterInstall -WarningAction SilentlyContinue | Out-Null
            $cfg = New-Object System.Xml.XmlDocument
            $cfg.Load((Join-Path $fx.Dir 'setup.cfg'))
            # Order: the certificate row before the driver, the cleanup row after it.
            @($cfg.SelectNodes("//sub-package[@name='Display.Driver']/dependencies/package[@package='GpuUnlockCert'][@type='after']")).Count | Should Be 1
            @($cfg.SelectNodes("//sub-package[@name='GpuUnlockCertCleanup']/dependencies/package[@package='Display.Driver'][@type='after']")).Count | Should Be 1
            @($cfg.SelectNodes("//sub-package[@name='GpuUnlockCertCleanup']")).Count | Should Be 1
            $nvi = New-Object System.Xml.XmlDocument
            $nvi.Load((Join-Path $fx.Dir 'GpuUnlockCertCleanup\GpuUnlockCertCleanup.nvi'))
            $exes = @($nvi.SelectNodes('//phases/exe'))
            $exes.Count | Should Be 4
            @($exes | Where-Object { @($_.arg)[0].value -ne '-delstore' -or @($_.arg)[2].value -ne $fx.Thumbprint }).Count | Should Be 0
            (@($exes | ForEach-Object { @($_.arg)[1].value } | Sort-Object -Unique) -join ',') | Should Be 'Root,TrustedPublisher'
            # The first row is untouched by the second: it still adds the certificate and removes the old one.
            $p = Get-NviPhases -Dir $fx.Dir
            @($p.Exes | Where-Object { @($_.arg)[0].value -eq '-addstore' }).Count | Should Be 4
            @($p.Exes | Where-Object { @($_.arg)[0].value -eq '-delstore' -and @($_.arg)[2].value -eq $oldA }).Count | Should Be 4
            @($p.Exes | Where-Object { @($_.arg)[2].value -eq $fx.Thumbprint }).Count | Should Be 0
        }
        finally { Remove-ScratchDir -Path $fx.Dir }
    }
    It 'refuses -RemoveAfterInstall when the certificate to remove cannot be read, and leaves no cleanup folder' {
        $fx = New-FixturePackage
        try {
            [System.IO.File]::WriteAllText((Join-Path $fx.Dir 'bad.cer'), 'x')
            { & (Join-Path $script:ScriptsDir 'Add-SetupCertOption.ps1') -PackageRoot $fx.Dir -CerPath (Join-Path $fx.Dir 'bad.cer') -RemoveAfterInstall -WarningAction SilentlyContinue | Out-Null } | Should Throw
            (Test-Path -LiteralPath (Join-Path $fx.Dir 'GpuUnlockCertCleanup')) | Should Be $false
        }
        finally { Remove-ScratchDir -Path $fx.Dir }
    }
    It 'removes nothing when the embedded file is not a readable certificate' {
        $fx = New-FixturePackage
        try {
            [System.IO.File]::WriteAllText((Join-Path $fx.Dir 'bad.cer'), 'x')
            & (Join-Path $script:ScriptsDir 'Add-SetupCertOption.ps1') -PackageRoot $fx.Dir -CerPath (Join-Path $fx.Dir 'bad.cer') `
                -SupersededThumbprint @($oldA) -WarningAction SilentlyContinue | Out-Null
            @((Get-NviPhases -Dir $fx.Dir).Exes | Where-Object { @($_.arg)[0].value -eq '-delstore' }).Count | Should Be 0
        }
        finally { Remove-ScratchDir -Path $fx.Dir }
    }
}

Describe 'Tool report for an already-unpacked source (1.0.7)' {
    It 'does not ask for a 7z CLI when the source is a folder' {
        $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $report = & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:ScriptsDir 'Invoke-DriverPatchPipeline.ps1') -CheckPatchTools -SourcePackagePath 'C:\anything' 2>$null
        ($report -join "`n") | Should Match '(?m)^\s*7z:\s+NOT NEEDED\s*$'
        ($report -join "`n") | Should Not Match 'NOT FOUND\s*\r?\n\s*7z'
    }
}

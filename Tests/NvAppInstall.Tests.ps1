# Tests for the NVIDIA App half of Enable-OptionalComponents.ps1.
#
# Why this file exists: on 2026-12-10 a patched 621.51 package installed the driver and left the
# machine without NVIDIA App - twice. The measured sequence: setup.exe emptied the App's folders, the
# installer still recorded Display.NvApp/11.0.9.585 as installed (Installer2\Configs), and the
# CheckIfNotAnUpgrade constraint in the App's own sub-package then answered "a newer or a same version
# is present" and kept the component off the options page altogether. The row never appeared, so no
# level, no tick and no continueOnFailure could install it: the component was never selected.
#
# The script therefore REMOVES that constraint from Display.NvApp's block in setup.cfg and from
# NvApp\NvApp.nvi, and makes the row user-selectable. These tests pin that, and pin that nothing else
# in either file moves: both are NVIDIA's own files, and the catalog hashes what the pipeline writes.
#
# Pester 3.4.0 syntax (the version shipped with PowerShell 5.1, so the same file runs on 5.1 and 7).
#
# Run:  Invoke-Pester Tests\NvAppInstall.Tests.ps1

$ErrorActionPreference = 'Stop'

$script:RepoRoot = Split-Path $PSScriptRoot -Parent
$script:ScriptsDir = Join-Path $RepoRoot 'Scripts'

. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# A package just large enough for Enable-OptionalComponents.ps1: one whitelisted device line, the
# section it points at, a setup.cfg whose Display.NvApp row is locked and whose upgrade check skips,
# and the bundled component manifest with the same check as an error. A second device/section pair
# that no whitelist entry mentions is always written, so every test can assert the edits stop at the
# sections the whitelisted GPUs own. -AppBlockFlags puts the App's off-switches into the owned
# section, the way a spliced OEM template leaves them.
function New-NvAppFixture {
    param([string]$Hint = 'nvapp', [switch]$NoNvi, [switch]$UnclosedNvApp, [switch]$AppBlockFlags)
    $dir = New-ScratchDir -Hint $Hint

    $driver = Join-Path $dir 'Display.Driver'
    New-Item -ItemType Directory -Path $driver -Force | Out-Null
    $inf = @(
        '[Version]'
        'Signature = "$WINDOWS NT$"'
        'Class = Display'
        'ClassGuid = {4d36e968-e325-11ce-bfc1-08002be10318}'
        'Provider = %NVIDIA%'
        'CatalogFile = nv_dispi.cat'
        'DriverVer = 10/01/2026,621.51.0.0'
        ''
        '[Manufacturer]'
        '%NVIDIA% = NVIDIA, NTamd64.10'
        ''
        '[NVIDIA_Devices.NTamd64.10]'
        '%NVIDIA_DEV.2E46% = Section001, PCI\VEN_10DE&DEV_2E46&SUBSYS_14581558'
        '%NVIDIA_DEV.9999% = Section002, PCI\VEN_10DE&DEV_9999&SUBSYS_999910DE'
        ''
        '[Section001]'
        'CopyFiles = nv_sys_copyfiles'
    )
    if ($AppBlockFlags) {
        # The shape the toolkit's spliced sections actually had on 2026-12-10: support flags and the
        # App's off-switch side by side, plus a "= 0" line that is not an off-switch and a comment.
        $inf += @(
            'NoNVAPPSupport = 0 ; size of the App is not a reason here'
            'NoNVAPPSupportOEM = 1 ; OEM build ships its own software centre'
            'NoNVAPPSupportUDA = 1'
            'NVSupportPhysx = 1'
            'NVSupportGFExperienceUDA = 1'
        )
    }
    $inf += @(
        ''
        '[nv_sys_copyfiles]'
        'nvlddmkm.sys'
        ''
        '[Section002]'
        'CopyFiles = nv_sys_copyfiles'
        'NoNVAPPSupportUDA = 1'
        'NoNVAPPSupportOEM = 1'
        ''
        '[Strings]'
        'NVIDIA = "NVIDIA Corporation"'
        'NVIDIA_DEV.2E46 = "NVIDIA Fixture GPU"'
        'NVIDIA_DEV.9999 = "NVIDIA Other GPU"'
        ''
    )
    [System.IO.File]::WriteAllLines((Join-Path $driver 'nv_dispi.inf'), [string[]]$inf, (New-Object System.Text.UTF8Encoding($false)))

    $wl = @(
        '{'
        '  "nv_dispi.inf": ['
        '    {'
        '      "dev": "2E46",'
        '      "subsys": "14581558",'
        '      "key": "NVIDIA_DEV.2E46",'
        '      "description": "NVIDIA Fixture GPU"'
        '    }'
        '  ]'
        '}'
    )
    $wlPath = Join-Path $dir 'whitelist.json'
    [System.IO.File]::WriteAllLines($wlPath, [string[]]$wl, (New-Object System.Text.UTF8Encoding($false)))

    # Tabs, a second sub-package with the same constraint name, and an XML declaration: all three are
    # in NVIDIA's file and all three have to survive the edit untouched.
    $cfg = @(
        '<?xml version="1.0" encoding="utf-8"?>'
        '<package name="621.51">'
        "`t<install>"
        "`t`t<sub-package name=`"Display.Driver`" disposition=`"critical`">"
        "`t`t`t<constraints>"
        "`t`t`t`t<custom name=`"CheckIfNotAnUpgrade`" level=`"skip`" text=`"driver`"/>"
        "`t`t`t</constraints>"
        "`t`t</sub-package>"
    )
    if ($UnclosedNvApp) {
        $cfg += "`t`t<sub-package name=`"Display.NvApp`" disposition=`"default`" userSelectable=`"false`">"
    }
    else {
        $cfg += "`t`t<sub-package name=`"Display.NvApp`" disposition=`"default`" userSelectable=`"false`" title=`"`${{CapitalizedNvAppTitle}}`">"
        $cfg += "`t`t`t<constraints>"
        $cfg += "`t`t`t`t<os min=`"10.0`" name=`"OperatingSystemSupportCheck`" level=`"silent`" text=`"os`"/>"
        $cfg += "`t`t`t`t<custom name=`"CheckIfNotAnUpgrade`" level=`"skip`" text=`"`${{NotAnUpgradeMessage}}`"/>"
        $cfg += "`t`t`t</constraints>"
        $cfg += "`t`t</sub-package>"
    }
    $cfg += "`t</install>"
    $cfg += '</package>'
    $cfgPath = Join-Path $dir 'setup.cfg'
    [System.IO.File]::WriteAllLines($cfgPath, [string[]]$cfg, (New-Object System.Text.UTF8Encoding($false)))

    $nviPath = Join-Path (Join-Path $dir 'NvApp') 'NvApp.nvi'
    if (-not $NoNvi) {
        New-Item -ItemType Directory -Path (Split-Path $nviPath -Parent) -Force | Out-Null
        $nvi = @(
            '<?xml version="1.0" encoding="utf-8"?>'
            '<nvi name="Display.NvApp" title="${{title}}" version="11.0.9.585" disposition="default" continueOnFailure="true">'
            "`t<constraints>"
            "`t`t<custom name=`"CheckNotSafeMode`" tests=`"SAFEMODE`" level=`"silent`" text=`"safe mode`"/>"
            "`t`t<custom name=`"CheckIfNotAnUpgrade`" level=`"error`" text=`"`${{NotAnUpgradeMessage}}`"/>"
            "`t</constraints>"
            "`t<phases>"
            "`t`t<standard phase=`"deleteNvAppPackageDir`" when=`"install`">"
            "`t`t`t<deleteFile target=`"`${{InstallLocation}}\\*.*`"/>"
            "`t`t</standard>"
            "`t</phases>"
            '</nvi>'
        )
        [System.IO.File]::WriteAllLines($nviPath, [string[]]$nvi, (New-Object System.Text.UTF8Encoding($false)))
    }

    return [PSCustomObject]@{ Root = $dir; Driver = $driver; Whitelist = $wlPath; SetupCfg = $cfgPath; Nvi = $nviPath }
}

# The named constraint node inside one sub-package of setup.cfg, or $null.
function Get-NvAppGate {
    param([string]$SetupCfg, [string]$SubPackage = 'Display.NvApp')
    $xml = [xml][System.IO.File]::ReadAllText($SetupCfg)
    $node = @($xml.GetElementsByTagName('sub-package')) | Where-Object { $_.name -eq $SubPackage } | Select-Object -First 1
    if (-not $node) { return $null }
    return @($node.ChildNodes) |
        Where-Object { $_.Name -eq 'constraints' } |
        ForEach-Object { @($_.ChildNodes) } |
        Where-Object { $_.name -eq 'CheckIfNotAnUpgrade' } |
        Select-Object -First 1
}

function Get-Bytes {
    param([string]$Path)
    return ([System.IO.File]::ReadAllBytes($Path) -join ',')
}

function Invoke-OptionalComponents {
    param([string]$Root, [string]$Whitelist, [switch]$SkipInstallerSelectable)
    & (Join-Path $script:ScriptsDir 'Enable-OptionalComponents.ps1') -PackageRoot $Root -WhitelistPath $Whitelist -SkipInstallerSelectable:$SkipInstallerSelectable -WarningAction SilentlyContinue | Out-Null
}

Describe 'NVIDIA App: offered again, and installed over a same-version record (1.3.1)' {
    $fx = New-NvAppFixture -Hint 'nvapp-ok'
    try {
        $cfgBefore = [System.IO.File]::ReadAllText($fx.SetupCfg)
        $nviBefore = [System.IO.File]::ReadAllText($fx.Nvi)
        Invoke-OptionalComponents -Root $fx.Root -Whitelist $fx.Whitelist
        $cfgAfter = [System.IO.File]::ReadAllText($fx.SetupCfg)
        $nviAfter = [System.IO.File]::ReadAllText($fx.Nvi)

        It 'makes Display.NvApp a row the user can untick' {
            $xml = [xml]$cfgAfter
            $node = @($xml.GetElementsByTagName('sub-package')) | Where-Object { $_.name -eq 'Display.NvApp' } | Select-Object -First 1
            $node.userSelectable | Should Be 'true'
        }

        It 'removes the setup.cfg upgrade check, so the row is not hidden' {
            (Get-NvAppGate -SetupCfg $fx.SetupCfg) | Should BeNullOrEmpty
        }

        It 'leaves the constraints that read the INF flags alone' {
            $xml = [xml]$cfgAfter
            $node = @($xml.GetElementsByTagName('sub-package')) | Where-Object { $_.name -eq 'Display.NvApp' } | Select-Object -First 1
            $os = @($node.ChildNodes) | Where-Object { $_.Name -eq 'constraints' } | ForEach-Object { @($_.ChildNodes) } |
                Where-Object { $_.name -eq 'OperatingSystemSupportCheck' } | Select-Object -First 1
            $os.level | Should Be 'silent'
        }

        It 'leaves the same-named constraint of another sub-package exactly as shipped' {
            (Get-NvAppGate -SetupCfg $fx.SetupCfg -SubPackage 'Display.Driver').level | Should Be 'skip'
        }

        It 'removes exactly one CheckIfNotAnUpgrade element from setup.cfg' {
            $before = ([regex]::Matches($cfgBefore, 'CheckIfNotAnUpgrade')).Count
            $after = ([regex]::Matches($cfgAfter, 'CheckIfNotAnUpgrade')).Count
            $after | Should Be ($before - 1)
        }

        It 'changes nothing else in setup.cfg - the gate line goes, the attribute flips' {
            # The gate sits alone on its line: removing the element takes the whole line with it, so
            # no blank line is left where it used to be.
            $gateLine = "`t`t`t`t<custom name=`"CheckIfNotAnUpgrade`" level=`"skip`" text=`"`${{NotAnUpgradeMessage}}`"/>`r`n"
            $expected = $cfgBefore.Replace('userSelectable="false"', 'userSelectable="true"').Replace($gateLine, '')
            $cfgAfter | Should Be $expected
        }

        It 'removes the NvApp.nvi upgrade check and keeps its other constraints' {
            $xml = [xml]$nviAfter
            (@($xml.GetElementsByTagName('custom')) | Where-Object { $_.name -eq 'CheckIfNotAnUpgrade' }) | Should BeNullOrEmpty
            $safe = @($xml.GetElementsByTagName('custom')) | Where-Object { $_.name -eq 'CheckNotSafeMode' } | Select-Object -First 1
            $safe.level | Should Be 'silent'
        }

        It 'changes nothing else in NvApp.nvi' {
            $gateLine = "`t`t<custom name=`"CheckIfNotAnUpgrade`" level=`"error`" text=`"`${{NotAnUpgradeMessage}}`"/>`r`n"
            $nviAfter | Should Be $nviBefore.Replace($gateLine, '')
        }

        It 'is idempotent - a second run leaves both files byte for byte as they are' {
            $cfgBytes = Get-Bytes -Path $fx.SetupCfg
            $nviBytes = Get-Bytes -Path $fx.Nvi
            Invoke-OptionalComponents -Root $fx.Root -Whitelist $fx.Whitelist
            (Get-Bytes -Path $fx.SetupCfg) | Should Be $cfgBytes
            (Get-Bytes -Path $fx.Nvi) | Should Be $nviBytes
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'NVIDIA App: -SkipInstallerSelectable keeps the installer as shipped' {
    $fx = New-NvAppFixture -Hint 'nvapp-skip'
    try {
        $cfgBytes = Get-Bytes -Path $fx.SetupCfg
        $nviBytes = Get-Bytes -Path $fx.Nvi
        Invoke-OptionalComponents -Root $fx.Root -Whitelist $fx.Whitelist -SkipInstallerSelectable

        It 'does not touch setup.cfg' {
            (Get-Bytes -Path $fx.SetupCfg) | Should Be $cfgBytes
            (Get-NvAppGate -SetupCfg $fx.SetupCfg).level | Should Be 'skip'
        }

        It 'does not touch NvApp.nvi' {
            (Get-Bytes -Path $fx.Nvi) | Should Be $nviBytes
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'NVIDIA App: a package that does not bundle the App' {
    $fx = New-NvAppFixture -Hint 'nvapp-none' -NoNvi
    try {
        $run = $null
        try { Invoke-OptionalComponents -Root $fx.Root -Whitelist $fx.Whitelist } catch { $run = $_ }

        It 'still patches setup.cfg instead of failing the run' {
            $run | Should BeNullOrEmpty
            (Get-NvAppGate -SetupCfg $fx.SetupCfg) | Should BeNullOrEmpty
        }

        It 'does not create a manifest it was not given' {
            (Test-Path -LiteralPath $fx.Nvi) | Should Be $false
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

Describe 'NVIDIA App: setup.cfg it cannot edit is left byte for byte alone' {
    # A Display.NvApp sub-package with no closing tag: the block cannot be cut out, so the script must
    # say so and write nothing rather than half-editing a file NVIDIA's own tooling wrote.
    $fx = New-NvAppFixture -Hint 'nvapp-broken' -UnclosedNvApp
    try {
        $cfgBytes = Get-Bytes -Path $fx.SetupCfg
        Invoke-OptionalComponents -Root $fx.Root -Whitelist $fx.Whitelist

        It 'leaves setup.cfg untouched' {
            (Get-Bytes -Path $fx.SetupCfg) | Should Be $cfgBytes
        }

        It 'still fixes the component manifest' {
            $xml = [xml][System.IO.File]::ReadAllText($fx.Nvi)
            (@($xml.GetElementsByTagName('custom')) | Where-Object { $_.name -eq 'CheckIfNotAnUpgrade' }) | Should BeNullOrEmpty
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

# The row that never appeared even with a correct setup.cfg: the section the unlocked GPU uses said
# "no NVIDIA App" in the INF itself. Measured 2026-12-10, 621.51 patched by 1.3.1 - the options page
# listed driver, cert, PhysX and HD Audio, and [SectionExtraGPU25B8_1] read NoNVAPPSupportOEM = 1
# and NoNVAPPSupportUDA = 1 next to NVSupportGFExperienceUDA = 1, while a stock section on which
# NVIDIA does offer the App (Section001) carries no NoNVAPPSupport line at all.
Describe 'NVIDIA App: the INF section no longer withholds it (1.3.1)' {
    $fx = New-NvAppFixture -Hint 'nvapp-block' -AppBlockFlags
    try {
        $infPath = Join-Path (Join-Path $fx.Root 'Display.Driver') 'nv_dispi.inf'
        $before = [System.IO.File]::ReadAllText($infPath)
        Invoke-OptionalComponents -Root $fx.Root -Whitelist $fx.Whitelist
        $after = [System.IO.File]::ReadAllText($infPath)

        $lines = @([System.IO.File]::ReadAllLines($infPath))
        $start = [Array]::IndexOf($lines, '[Section001]')
        $end = [Array]::IndexOf($lines, '[nv_sys_copyfiles]')
        $owned = @($lines[($start + 1)..($end - 1)])
        $otherStart = [Array]::IndexOf($lines, '[Section002]')
        $otherEnd = [Array]::IndexOf($lines, '[Strings]')
        $foreign = @($lines[($otherStart + 1)..($otherEnd - 1)])

        It 'removes both off-switches from the section the unlocked GPU uses' {
            ($owned -match '^NoNVAPPSupportUDA\s*=') | Should BeNullOrEmpty
            ($owned -match '^NoNVAPPSupportOEM\s*=') | Should BeNullOrEmpty
        }

        It 'leaves an "= 0" line in place - it is not an off-switch' {
            ($owned -contains 'NoNVAPPSupport = 0 ; size of the App is not a reason here') | Should Be $true
        }

        It 'keeps the support flags it needs, exactly once each' {
            (@($owned | Where-Object { $_ -match '^NVSupportPhysx\s*=\s*1$' })).Count | Should Be 1
            (@($owned | Where-Object { $_ -match '^NVSupportGFExperienceUDA\s*=\s*1$' })).Count | Should Be 1
        }

        It 'leaves a section no whitelisted device uses exactly as shipped' {
            ($foreign -contains 'NoNVAPPSupportUDA = 1') | Should Be $true
            ($foreign -contains 'NoNVAPPSupportOEM = 1') | Should Be $true
        }

        It 'changes nothing else in the INF' {
            # Only two whole lines go; the header, the device lines and every other line stay.
            # (String.Replace with a count is .NET Core only, so the one-of-two removal is by index.)
            $first = $before.IndexOf("NoNVAPPSupportUDA = 1`r`n")
            $expected = $before.Remove($first, "NoNVAPPSupportUDA = 1`r`n".Length)
            $expected = $expected.Replace("NoNVAPPSupportOEM = 1 ; OEM build ships its own software centre`r`n", '')
            $after | Should Be $expected
        }

        It 'is idempotent - a second run leaves the INF byte for byte as it is' {
            $bytes = (Get-Bytes -Path $infPath)
            Invoke-OptionalComponents -Root $fx.Root -Whitelist $fx.Whitelist
            (Get-Bytes -Path $infPath) | Should Be $bytes
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

# Tests for the NVIDIA App half of Enable-OptionalComponents.ps1.
#
# Why this file exists: on 2026-12-10 a patched 621.51 package installed the driver and left the
# machine without NVIDIA App. setup.exe removed the installed App before it evaluated the bundled
# copy, and the same version (11.0.9.585) then failed the "is this an upgrade" check - which is a
# "skip" in setup.cfg and an "error" in NvApp.nvi - so nothing was put back and the package's
# continueOnFailure="true" kept quiet about it. The script now turns both levels into "warn", so the
# bundled App installs over an equal copy. These tests pin that, and pin the byte-faithfulness of the
# edit: setup.cfg and the .nvi manifest are NVIDIA's own files, only two attribute values may change.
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
# and the bundled component manifest with the same check as an error.
function New-NvAppFixture {
    param([string]$Hint = 'nvapp', [switch]$NoNvi, [switch]$UnclosedNvApp)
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
        ''
        '[Section001]'
        'CopyFiles = nv_sys_copyfiles'
        ''
        '[nv_sys_copyfiles]'
        'nvlddmkm.sys'
        ''
        '[Strings]'
        'NVIDIA = "NVIDIA Corporation"'
        'NVIDIA_DEV.2E46 = "NVIDIA Fixture GPU"'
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
            "`t`t`t<deleteFile target=`"`${{InstallLocation}}\*.*`"/>"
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

Describe 'NVIDIA App: offered, and installed over an equal copy (1.3.1)' {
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

        It 'turns the setup.cfg upgrade check into a warning, so the bundled App installs' {
            (Get-NvAppGate -SetupCfg $fx.SetupCfg).level | Should Be 'warn'
        }

        It 'turns the NvApp.nvi upgrade check into a warning as well' {
            $xml = [xml]$nviAfter
            $node = @($xml.GetElementsByTagName('custom')) | Where-Object { $_.name -eq 'CheckIfNotAnUpgrade' } | Select-Object -First 1
            $node.level | Should Be 'warn'
        }

        It 'leaves the same-named constraint of another sub-package exactly as shipped' {
            (Get-NvAppGate -SetupCfg $fx.SetupCfg -SubPackage 'Display.Driver').level | Should Be 'skip'
        }

        It 'changes only the two attribute values in setup.cfg - no re-serialisation' {
            $expected = $cfgBefore.Replace('userSelectable="false"', 'userSelectable="true"')
            $expected = $expected.Replace('<custom name="CheckIfNotAnUpgrade" level="skip" text="${{NotAnUpgradeMessage}}"/>',
                                          '<custom name="CheckIfNotAnUpgrade" level="warn" text="${{NotAnUpgradeMessage}}"/>')
            $cfgAfter | Should Be $expected
        }

        It 'changes only the one attribute value in NvApp.nvi' {
            $expected = $nviBefore.Replace('<custom name="CheckIfNotAnUpgrade" level="error" text="${{NotAnUpgradeMessage}}"/>',
                                           '<custom name="CheckIfNotAnUpgrade" level="warn" text="${{NotAnUpgradeMessage}}"/>')
            $nviAfter | Should Be $expected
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
            (Get-NvAppGate -SetupCfg $fx.SetupCfg).level | Should Be 'warn'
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
            $node = @($xml.GetElementsByTagName('custom')) | Where-Object { $_.name -eq 'CheckIfNotAnUpgrade' } | Select-Object -First 1
            $node.level | Should Be 'warn'
        }
    }
    finally { Remove-ScratchDir -Path $fx.Root }
}

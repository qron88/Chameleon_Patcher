# Tests for the GUI option contract in Source\*.cs: the order and default tick states of the three
# option checkboxes, and the always-ask behaviour for an existing output folder.
#
# The GUI has no runtime tests (an open item in AGENTS.md), so these are source-contract tests: they
# read the C# sources and pin what the rest of the suite cannot see - that the window shows the three
# options in this order with these defaults, that the delete-output checkbox is gone everywhere, and
# that an existing output folder gets one Yes/No question instead of a checkbox gate. Compilation of
# the same sources is covered by Build.Tests.ps1, which builds the real standalone exe with csc.
#
# Pester 3.4.0 syntax (the version shipped with PowerShell 5.1): "Should Be", not "Should -Be".
#
# Run:  .\Tests\Run.ps1   (from the repository root)

$ErrorActionPreference = 'Stop'

$script:RepoRoot = Split-Path $PSScriptRoot -Parent
$script:SourceDir = Join-Path $RepoRoot 'Source'

function Read-GuiSource {
    param([string]$Name)
    $path = Join-Path $script:SourceDir $Name
    if (-not (Test-Path -LiteralPath $path)) { throw "Missing GUI source: $path" }
    return [System.IO.File]::ReadAllText($path)
}

# One checkbox's initializer block: from its creation line up to the next named control, so
# "Checked = true" can be looked for inside the box it belongs to rather than anywhere in the file.
function Get-CheckBoxBlock {
    param([string]$Source, [string]$FieldName, [string]$NextField)
    $start = $Source.IndexOf($FieldName + ' = new CheckBox')
    if ($start -lt 0) { return $null }
    $end = $Source.IndexOf($NextField, $start + 1)
    if ($end -lt 0) { $end = $Source.Length }
    return $Source.Substring($start, $end - $start)
}

$script:Ui  = Read-GuiSource 'MainForm.Ui.cs'
$script:Run = Read-GuiSource 'MainForm.Run.cs'
$script:Log = Read-GuiSource 'MainForm.Log.cs'

Describe 'GUI option order and defaults' {
    It 'creates the three options in window order: prune first, installer row second, .pfx last' {
        $order = @('chkPruneInfs = new CheckBox', 'chkAddInstallerOption = new CheckBox', 'chkUsePfx = new CheckBox') |
            ForEach-Object { $script:Ui.IndexOf($_) }
        ($order -notcontains -1) | Should Be $true
        ($order[0] -lt $order[1]) | Should Be $true
        ($order[1] -lt $order[2]) | Should Be $true
    }

    It 'lists them in that order in Controls.AddRange, between the driver group and the button' {
        $blocks = [regex]::Matches($script:Ui, 'Controls\.AddRange\(new Control\[\]\s*\{([^}]*)\}', 'Singleline')
        $main = @($blocks | Where-Object { $_.Groups[1].Value -match 'chkPruneInfs' })
        $main.Count | Should Be 1
        $names = $main[0].Groups[1].Value -split ',' | ForEach-Object { $_.Trim() }
        ($names -join ',') | Should Be 'grpDriver,chkPruneInfs,chkAddInstallerOption,chkUsePfx,grpCert,btnStart,progressBar,lblStep,btnToggleDetails,btnOpenLog,detailsPanel,lblStatus'
    }

    It 'ticks "Build for this PC only" by default' {
        $block = Get-CheckBoxBlock $script:Ui 'chkPruneInfs' 'chkAddInstallerOption'
        ($null -ne $block) | Should Be $true
        ($block -match 'Checked\s*=\s*true') | Should Be $true
    }

    It 'ticks the installer certificate-trust row by default' {
        $block = Get-CheckBoxBlock $script:Ui 'chkAddInstallerOption' 'chkUsePfx'
        ($null -ne $block) | Should Be $true
        ($block -match 'Checked\s*=\s*true') | Should Be $true
    }

    It 'leaves the .pfx box unticked by default' {
        $block = Get-CheckBoxBlock $script:Ui 'chkUsePfx' 'grpCert'
        ($null -ne $block) | Should Be $true
        ($block -match 'Checked\s*=\s*true') | Should Be $false
    }

    It 'labels the options exactly as the window shows them' {
        # The labels are checked inside the Text = "..." string literals, not against the whole
        # file: a comment may still name the old wording (MainForm.Ui.cs explains what was cut).
        $labels = @([regex]::Matches($script:Ui, 'Text = "([^"]*)"') | ForEach-Object { $_.Groups[1].Value })
        ($labels -contains 'Build for this PC only - much faster, but not portable to other machines') | Should Be $true
        ($labels -contains 'Add a certificate-trust checkbox to the installer') | Should Be $true
        ($labels -contains 'Sign with an existing certificate from a .pfx file') | Should Be $true
        @($labels | Where-Object { $_ -like '*ticked by default (recommended)*' }).Count | Should Be 0
    }

    It 'lays the rows out from the first option, not from the .pfx box' {
        ($script:Ui -match 'int y = chkPruneInfs\.Bottom;') | Should Be $true
    }
}

Describe 'Existing output folder: always one question' {
    It 'has no delete-output checkbox left anywhere in the GUI source' {
        $hits = @(Get-ChildItem -LiteralPath $script:SourceDir -Filter *.cs |
            Where-Object { [System.IO.File]::ReadAllText($_.FullName) -like '*chkOverwrite*' })
        $hits.Count | Should Be 0
    }

    It 'asks Yes/No when the output folder exists, and deletes only on Yes' {
        ($script:Run -match 'MessageBoxButtons\.YesNo') | Should Be $true
        ($script:Run -match 'Directory\.Delete\(outputPath, true\)') | Should Be $true
        ($script:Run -match 'if \(confirm != DialogResult\.Yes\) return;') | Should Be $true
    }

    It 'still guards the delete with IsPlausibleOutputFolder' {
        ($script:Run -match 'IsPlausibleOutputFolder\(outputPath, driverPath\)') | Should Be $true
    }

    It 'no longer writes an overwrite line into the log header' {
        ($script:Log -like '*overwrite*') | Should Be $false
        ($script:Log -match 'prune OEM INFs') | Should Be $true
    }
}
<#
.SYNOPSIS
  The shared helper library of the patch toolkit: one entry point that loads Scripts\Lib\*.ps1.

.DESCRIPTION
  Dot-source this from any script in this folder:

      . (Join-Path $PSScriptRoot "PatchToolDiscovery.ps1")

  The functions live in Scripts\Lib\, one file per subject, and each file's header and each
  function's own comment say what it is for - there is deliberately no second list of them here
  to keep in step:

    Tools.ps1         finding 7z / Inf2Cat / signtool, running native tools, System32 tool paths
    Package.ps1       what a driver package is, NVIDIA App's staged package, the default output
                      folder, this boot's Test Signing / Secure Boot state
    Inf.ps1           reading and writing INFs byte-faithfully, sections, device lines, templates
    Hardware.ps1      this machine's NVIDIA GPUs, whitelist entries, whitelist INF name lookup
    Certificates.ps1  the signing certificate: one-time keys, resolving and importing a kept key,
                      the project identity check, superseded trust entries
    Source.ps1        is the input NVIDIA's: catalog membership and source verification

  This file only loads them, in a fixed, explicit order - not by wildcard, so a stray .ps1 dropped
  into Lib\ is never executed.

  Tool resolution is memoized for the lifetime of the dot-sourcing script and re-validated with
  Test-Path on each hit, so an SDK that is updated or removed mid-run cannot leave a stale path
  behind. Paths are deliberately NOT persisted between runs for that same reason.
#>

# $PSScriptRoot here is this file's own folder even when it is dot-sourced, so the parts are found
# wherever Scripts\ was unpacked. Dot-sourcing from a dot-sourced file adds no scope: every function
# and every $script: variable lands in the caller's script scope, exactly as when this was one file.
foreach ($part in @('Tools', 'Package', 'Inf', 'Hardware', 'Certificates', 'Source')) {
    . (Join-Path (Join-Path $PSScriptRoot 'Lib') ($part + '.ps1'))
}

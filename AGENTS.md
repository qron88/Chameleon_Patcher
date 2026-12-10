# Notes for agents reviewing or changing this repository

Read this before you report weaknesses or propose redesigns. Most mechanisms here look odd in
isolation and were made that way on purpose, usually after a real failure on a real driver
package. Reviews by language models have repeatedly flagged documented, deliberate trade-offs as
"critical" and proposed fixes that cannot work on Windows. This file says why each mechanism exists,
what a real defect in it would look like, and how to check a claim before making it.

## What the project is - and the threat model that follows from it

Chameleon Patcher edits the INFs of an NVIDIA driver package so that it installs on mobile GPU cores
mounted on desktop cards, then re-signs the catalog with a self-signed certificate minted on the
user's machine. It is used by the owner of the hardware, on their own machines.

Three facts are fixed by Windows, not by this code:

1. **An edited INF invalidates NVIDIA's catalog.** The package must be re-signed; nothing else makes
   Windows accept it.
2. **The re-signed catalog is accepted only if its certificate chains to `LocalMachine\Root`.**
   There is no "driver-only" trust store and `pnputil` does not establish trust. Adding the
   certificate to `Root` is therefore not a design flaw to be removed; it is the cost of the goal.
   What the code can do - and does - is keep that trust narrow, explicit and removable.
   **Test Signing is NOT required.** Up to 1.2.1 this file said it was. The patch edits INFs only;
   `nvlddmkm.sys` keeps NVIDIA's embedded signature, which is what the kernel checks at load. The
   self-signed catalog is checked by Plug and Play at install, where `Root` trust is enough.
   Measured 2026-11-30: Windows 11 26200, Secure Boot on, Test Signing off, HVCI running, patched
   621.40 installed and loaded on an RTX A2000m (changelog, 1.3.0). A source whose binaries were
   modified (`-SkipSourceVerification`) is outside that statement.
3. **The re-signed output is trusted by the machine.** That makes the INPUT the security boundary:
   whatever the pipeline is given, it blesses. Source verification exists for that reason.

So the real threats are: blessing something that is not NVIDIA's; trusting a certificate other than
the one that signed; leaking or multiplying trusted keys; and shipping a package that looks finished
but is not (no unlock, wrong files). Most mechanisms below serve one of these.

## How to check a claim before you make it

- `.\Tests\Run.ps1` - 174 Pester tests, ~25 s, Pester 3.4 (built into Windows PowerShell 5.1). They
  build tiny packages, certificates and catalogs in `%TEMP%`; nothing touches a store. CI
  (`.github\workflows\ci.yml`) runs the same script on every push and pull request. Run it with
  `powershell.exe -File .\Tests\Run.ps1`: from a PowerShell 7 host one test (`Get-SystemToolPath`
  "throws for a tool that is not in System32") fails for a host reason, not a code one.
- A real run: `.\Scripts\Invoke-DriverPatchPipeline.ps1 -SourceExePath Drivers\<x>.exe
  -PruneForeignOemInfs -NonInteractive` takes ~2.5 min on a machine with a whitelisted GPU (the
  universal build takes ~1 h). `Drivers\` is git-ignored and holds downloads; some are deliberately
  NOT NVIDIA-signed (`CN=FrankenDriver`) and must be refused.
- `CHANGELOG.md` -> "Reference notes" holds measurements and design notes; each release entry says
  what failed before the change. Quote it rather than guessing.
- Do not install drivers, change trust stores, toggle Test Signing or delete certificates while
  analysing. None of that is needed to verify a claim about this code.

## Mechanisms that look like weaknesses - and why they are not

### Certificate in `Root` and `TrustedPublisher`
Required for the re-signed catalog to be accepted at install (see above). `TrustedPublisher` only
suppresses the "install this device software?" prompt. Both are `LocalMachine` stores; the entries
seen under `CurrentUser\Root` are the merged view of the machine store, not a second copy.
Mitigations already in place: trust is never added by the
pipeline itself (only by `Approve-DriverPatchCert.ps1`, run elevated and confirmed, or by the opt-in
installer row); `Add-SetupCertOption.ps1` refuses a `.cer` that did not sign the package's catalog;
`Approve-DriverPatchCert.ps1` refuses anything that is not a self-signed, code-signing, non-CA
project certificate; minted certificates are non-exportable, carry
critical `BasicConstraints CA=false`, Code Signing EKU only, 3-year validity; no `CA` store entry is
ever written; `Remove-DriverPatchCert.ps1` inventories and withdraws trust.
**A real defect would be:** trust added without an explicit user action, a certificate trusted that
did not sign the package, a CA-capable certificate, or an entry in the `CA` store.
**Do not propose:** "use a driver-specific store", "inject trust via pnputil", "avoid Root".

### One-time signing key (default since 1.3.0)
A run mints its own certificate, signs the catalog and deletes the private key at once
(`Remove-SigningKey`, `Remove-Item -DeleteKey`), again in the pipeline's `finally` if the run dies
between minting and signing. The certificate is minted AFTER the catalog is rebuilt
(`Sign-DriverPackage.ps1 -CatalogOnly`, then mint, then `-SignOnly`): Inf2Cat takes minutes to an
hour and needs no key, so the key exists only for the seconds signtool runs, and the pipeline
logs that time. Moving the minting back in front of the rebuild is a defect, not a tidy-up. A certificate in `Root` whose key no longer exists vouches only for
what that run signed. Before, one non-exportable key stayed in `Cert:\CurrentUser\My` for as long
as its certificate was trusted, usable by anything running as the user. The cost is deliberate:
every package brings its own certificate and needs its own trust step (the installer row does it).
So that trust entries do not pile up, both places that ADD trust also remove the older project
certificates (see the next section); a one-time subject carries a time stamp
(`Get-OneTimeSigningSubject`) so the ones that remain can be told apart. `-KeepSigningKey`, `-CertThumbprint` and
`-PfxPath` select the kept-key behaviour (`Get-SigningKeyMode`); everything under "Passwords" and
the old-key cleanup applies to that mode only. A one-time run never deletes an older kept key.
**A real defect would be:** a one-time key surviving its run on any path, a one-time run deleting
a key it did not mint, or a named key (`-CertThumbprint`, `-PfxPath`) being deleted.
**Do not propose:** deleting the certificate from `Root` after install as a default - whether a
staged package is re-verified on a later reinstall or feature update has not been measured.

### Trusting a certificate replaces the older ones (1.3.0)
`Approve-DriverPatchCert.ps1` and the installer row remove the older project certificates from
`LocalMachine\Root` and `TrustedPublisher` after adding the new one, so a machine carries one
project root at a time. "Older project certificate" is `Select-SupersededPatchCertificate`: passes
`Test-ProjectSigningCertificate`, is not the one being trusted; with no readable thumbprint to keep,
nothing is selected. `Approve` lists them inside the same confirmation. The installer row cannot
evaluate a rule at install time without running a script from an unsigned manifest, so
`Add-SetupCertOption.ps1` resolves the list at BUILD time and
writes plain `certutil -delstore <store> <thumbprint>` phases after the `-addstore` ones
(`Get-NviCertRemovalPhases`); `certutil` answers 0 for an absent thumbprint, so a thumbprint that
is not on the installing PC fails nothing. The list has two sources: the build machine's trust
stores, and the `DriverPatchSigning*.cer` files in `Certificates\`
(`Get-PatchCertificatesFromFolder`) - the public certificate of every package this patcher built.
The second is what makes a universal package, installed on ANOTHER PC, remove its predecessors
there; the build machine's stores know nothing about that PC. Files go through the same identity
check as store entries, so a `.cer` dropped into the folder is not removed anywhere unless it is
a project certificate - and removing a project certificate is what the feature is for. `-KeepOlderTrustedCerts` turns it off in all three scripts.
Consequence, accepted: a package signed with a removed certificate (including an older one still
in the DriverStore, i.e. driver rollback) no longer validates until that certificate is trusted
again.
**A real defect would be:** removal before the new certificate is added, a certificate selected
by subject alone, the certificate being trusted appearing on its own removal list, or removal
without the user having ticked the row / confirmed the prompt.
**Do not propose:** a PowerShell phase in the `.nvi` to decide at install time - it depends on
the execution policy and adds a script nobody signed to an elevated installer.

### Removing the package's own certificate after install (opt-in, 1.3.0)
`-RemoveCertAfterInstall` (pipeline) / `-RemoveAfterInstall` (`Add-SetupCertOption.ps1`) adds a
second component, `GpuUnlockCertCleanup` ("Chameleon cert. cleanup"), declared in `setup.cfg` with
a dependency on `Display.Driver` of `type="after"` - the mirror image of the certificate row - whose
phases are `certutil -delstore` of the embedded certificate from both stores. The machine is then
left with no project root. Off by default and it must stay so: what is measured is one machine
where a staged package kept working through a device reinstall and a reboot without its
certificate; a feature update and a driver store re-import are not. `Approve-DriverPatchCert.ps1`
has no such switch because it does not install anything and so has no "after": the manual
equivalent is `Remove-DriverPatchCert.ps1 -Thumbprint <tp>` once the driver is in.
**A real defect would be:** the cleanup component declared without the `after` dependency on
`Display.Driver` (the certificate could go before the import), the component added without the
switch, or it removing any thumbprint other than the embedded certificate's.

### Passwords
Signing always runs `signtool /sha1 <thumbprint>` from `Cert:\CurrentUser\My`. A `.pfx` is imported
there once (`Import-SigningPfx`, key non-exportable), so no password ever reaches a command line.
The GUI passes a password only in the child's environment (`DRIVER_PATCH_PFX_PASSWORD`); the
pipeline reads and removes it before doing anything else. A run that used an imported `.pfx` skips
old-key cleanup so it cannot delete the machine's own key.
**Do not propose:** writing the password to a temp file for signtool (signtool cannot read one),
"one-time passwords" for a `.pfx`, or reintroducing `/f /p`.

### Certificate cleanup by subject pattern
Patterns (`*Chameleon*`, `*Driver Patch*`, `*FrankenDriver*`) find candidates; every automatic or
bulk action additionally requires `Test-ProjectSigningCertificate` (self-signed, Code Signing EKU,
not a CA). `-Thumbprint` bypasses the identity check on purpose: naming a thumbprint is the explicit
request. The pattern list must only ever GROW - removing a pattern makes older certificates
invisible to resolution and cleanup, leaving untracked trusted roots.

### Source verification and `-SkipSourceVerification`
An `.exe` must carry a valid NVIDIA signature (it covers the appended 7z archive). A folder must have
a WHQL/NVIDIA-signed catalog covering every INF and driver binary (wintrust membership, ~20 s for
2.7 GB), and every PE file outside `Display.Driver` (`setup.exe`, `NVI2`, the other components) must
carry its own valid NVIDIA/Microsoft signature - `Display.Driver` is what is re-signed, `setup.exe` is
what is run. `setup.cfg` and the `.nvi` manifests are signed by nobody and are in no catalog, so a
folder source cannot be verified completely; the report says so (`NOT verifiable`) rather than
implying otherwise. **A real defect would be:** claiming a folder is fully verified, or an
unsigned/foreign binary anywhere in a folder source passing. The override exists because the author
has hand-patched "Franken" packages; the GUI asks before using it. Microsoft signatures are accepted for catalogs (WHQL countersigns them) but never
for an `.exe` source.

### `RM1457588` in every `nv_miscBase_addreg__NN` section of every INF
Deliberate. NVIDIA ships the same value in its MSI OEM INF; the key is read by `nvlddmkm.sys`.
Without it a whitelisted GPU installs but misreports VRAM and has no compute. Applying it only to
sections reachable from whitelisted devices was judged more fragile across renumbering, and the key
has had no observed effect on hardware that passes the check anyway. Narrowing it is a valid future
change ONLY with an install test on hardware; it is listed as open in the changelog. The presence test
is a directive match (`Test-InfRmOverrideLine`), not a substring.

### INF rename lookup (exact, `<stem>*`, `<stem minus one>*`)
NVIDIA renames INFs per build with no stable rule (616.86 appends `g`, 616.92 replaces a letter with
`si`, 581.94 renames nothing). A literal lookup once produced a signed package with no unlock at all.
The tiers are a heuristic with hard edges: every substitution is reported, a widened match that hits
more than one file throws, a rename beyond the tiers throws, and the gate fails if any whitelist INF
is missing. A per-version table ("driver profiles") was considered and is not used: it fails silently
on the first release nobody has entered, which is exactly the failure the heuristic plus the gate
prevent. If NVIDIA ever renames beyond the tiers, the error says so and an alias is the fix.

### Captured section templates merged with a stock "donor"
`whitelist.json` holds install-section bodies captured from 595.79 (written out once per distinct
body; an entry sharing one names the `key` of the entry that carries it -
`Get-WhitelistTemplateFamily`). They name sections by NVIDIA's
numbering at capture time and only do the jobs that existed then (621.x added
`nv_ngx_builtins_copyfiles`). `Merge-InfTemplateWithDonor` picks the closest stock install section
of THIS INF (Jaccard >= 0.8) and adds every section-referencing directive it has for a job the
template lacks, keyed on directive + section family without `__NN`. Feature flags are never copied
(per-GPU decisions). The gate asks the same question in reverse and fails on a stale section.
**Do not propose** dropping the templates: some whitelisted chips have no stock line at all, so
there is nothing else to point them at.

### Shared stock sections are cloned, not edited
When a whitelisted device reuses a stock install section that other devices also use,
`Enable-OptionalComponents.ps1` clones it as `<section>_ChameleonOpt` and repoints only the
whitelisted lines. Editing in place switched PhysX/App on for unrelated GPUs (seen on 621.24:
`Section017`, `Section139`, `Section141`).

### The unlocked GPU's INF section is the App's off-switch
`Enable-OptionalComponents.ps1` splices the sections for unlocked GPUs from a template captured off an
**OEM** display section (`whitelist.json`'s `template_section_family`, e.g. `NVIDIA_DEV.2438.0000.10DE`
for the RTX A2000m). OEM builds ship their own software centre, so that template carries
`NoNVAPPSupportOEM = 1` and `NoNVAPPSupportUDA = 1` - NVIDIA's per-device "no NVIDIA App here". Setting
`NVSupportGFExperienceUDA = 1` next to them does nothing: the negative flag wins, the row never appears,
and the installer removes an App it finds. Measured 2026-12-10, 621.51 patched by 1.3.1, run at 16:26:
options page = driver, cert, PhysX, HD Audio; `[SectionExtraGPU25B8_1]` had both `NoNVAPPSupport*` lines,
while `[Section001]` (a stock section NVIDIA does offer the App on) has neither. The script therefore
removes the whole `NoNVAPPSupport*` family (prefix match, so `_UDA`/`_OEM`/whatever NVIDIA adds next) from
the sections whitelisted devices use, and only those - same clone-before-edit rule, so a stock section
shared with devices NVIDIA does not flag keeps them. `NoNVAPPSupport = 0` is not an off-switch and stays.
**A real defect would be:** removing the flags from a section no whitelisted device uses, dropping a
line that says `= 0`, or losing the support flags in the same edit - `Tests\NvAppInstall.Tests.ps1`
pins all three and asserts the diff is exactly the two removed lines.
**Do not propose** "just don't copy the flags in `Add-ExtraGpuSupport.ps1`" as the only fix: old packages
and whitelist entries that REUSE a stock section never go through that path, and the same OEM template
keeps getting recaptured. The removal belongs where the support flags are set.

### The NVIDIA App's upgrade check is removed, not downgraded
`Display.NvApp`'s `CheckIfNotAnUpgrade` constraint is `level="skip"` in `setup.cfg` and
`level="error"` in `NvApp\NvApp.nvi` as shipped; `Enable-OptionalComponents.ps1` removes the element
from both files. This is the *second* reason the row was missing, after the INF off-switch above, and it
was the only one 1.3.1 tried to fix. Downgrading it does **not** work, and that was measured: the check
runs while the installer decides *which components exist*, before the options page, so a failing check
drops the row instead of skipping an install action - no level is read at that point. setup.exe meanwhile
empties the App's folders (`Program Files`, `ProgramData`, `%LOCALAPPDATA%`) and leaves the installer's
own record behind (`Installer2\Configs\Display.NvApp/<version>`), so the check answers "a newer or a same
version is present" for a machine whose files are already gone.
Measured 2026-12-10, 621.51: the App's folders gone at 13:37:32-13:37:36, `setup.exe` staging itself
at 13:38:00, `Installer2` never getting a `Display.NvApp` entry (1.3.0, `skip`); then at 15:47 with
1.3.1 the `setup.cfg` the installer actually read already carried `userSelectable="true"` and
`level="warn"` and the options page still listed only driver, cert, PhysX and HD Audio.
**A real defect would be:** the row becoming unselectable, another sub-package's same-named constraint
being touched, the `if filter="!skipGPUCheck"` block or the OS check disappearing, or the edit landing
outside the `Display.NvApp` sub-package - `Tests\NvAppInstall.Tests.ps1` pins all of it, including a
constraint count before and after so the removal cannot take more than the one element.
**Do not propose:** putting the level back to `skip`/`warn` to "respect the user's newer App" - the copy
that check protects has already been deleted by the time it is read, and the level cannot resurrect a
row that never reached the page. A machine with a newer App than the package bundles ends up with the
bundled one; that is the accepted cost.

### The verification gate and its one-line limit
`Test-DriverPatch.ps1` runs before signing and fails on: a missing whitelist INF, a missing entry in
any `[NVIDIA_Devices*]` block, a dangling install section, an undefined `%token%`, unresolved
references in spliced sections and in stock sections whitelisted lines use, a stale spliced
section, a misc section without the RM directive. All matchers read one physical line at a time;
backslash continuations in the patched sections are REPORTED (with line numbers), not folded,
because folding would rewrite bytes of an already-patched package. No NVIDIA release so far splits
those lines. Folding belongs in a future single INF model, not in each matcher.

### Byte-faithful reading and writing
`Get-InfTextFile` / `Write-InfLines` preserve BOM, codepage (strict UTF-8, else ANSI) and newline
style; writes are atomic (temp + `File.Replace`). OEM INFs in the same folder can be ANSI, and every
byte ends up in a catalog hash; a "simpler" `Get-Content`/`Set-Content` round trip corrupted accents
and rewrote line endings in earlier versions. `setup.cfg` and the `.nvi` manifest are edited as text
with tolerant regexes and then verified as XML, with byte-exact rollback - re-serialising the XML
would rewrite NVIDIA's whole file.

### Catalogs paired by `CatalogFile=`
All display INFs declare `NV_DISP.CAT`; file names do not carry the pairing. Only declared
catalogs are signed; after signing, every INF must be a member of its declared catalog. Catalogs of
pruned OEM INFs stay on disk with NVIDIA's (now invalid) signature; nothing declares them.

### The GUI asks the pipeline instead of reimplementing rules
`-ShowOutputPath`, `-CheckLocalGpuSupport`, `-CheckPatchTools`, `-CheckSource`, `-CheckNvAppStaged`
keep each rule in one place. The GUI passes `-Json` and reads ONE line of JSON (the last stdout line
starting with `{`; `query`, `verdict` and the details as properties). Without `-Json` the same queries
print the text report a person reads; that form is not a protocol any more and may be reworded. Add a
property rather than renaming one - a standalone `.exe` in the field carries its own frozen scripts,
but an overlay build runs whatever `Scripts\` is beside it. One text contract is left, and it is in
the RUN's output, not in a query: the GUI recognises the `.pfx` failure by the phrase
`none was supplied and prompting is disabled`. Keep that phrase in `Invoke-DriverPatchPipeline.ps1`
and `Sign-DriverPackage.ps1`. The pipeline forces UTF-8 stdout because a windowless child otherwise
writes in the OEM codepage.

### The `.partial` work folder
The pipeline builds in `<output>.partial` and renames it to `<output>` as its last act; a stale
`.partial` is deleted at the start of the next run. That is what "a partial package must never be
mistaken for a finished one" means in practice: before 1.2.1 a run that failed at the gate or in
Inf2Cat left `<source>_Patched` itself behind. **A real defect would be:** any step writing to the
final name before the rename, or the rename happening before the last step. **Do not propose**
"resume from the partial folder": a half-patched INF set is not a state the patchers accept.

### Where the output goes for an NVIDIA App source
`Get-DefaultOutputPath`: beside the source, except for a package under NVIDIA App's staging folder,
whose output goes to the user's Downloads. That folder is another product's, it is scanned by
`Find-NvAppStagedPackage`, and ordinary users can write to it. The GUI's delete-before-overwrite
check (`IsPlausibleOutputFolder`) accepts an output outside the source's parent only when it also
looks like a driver package.

### Tool lookup order
Admin-installed 7-Zip/NanaZip under Program Files before the per-user WindowsApps alias and `PATH`
(`Get-SevenZipCandidatePaths`): 7z decides what lands in the package after the `.exe` signature was
checked. `certutil`/`bcdedit` come from System32 only. Test Signing and Secure Boot are read from the
registry (`Get-BootSigningState`), never parsed out of `bcdedit`'s localized text.

### Other deliberate choices
- Windows PowerShell 5.1 is the target; PowerShell 7 is not required. Scripts are ASCII-only (a
  BOM-less non-ASCII `.ps1` is parsed as ANSI by 5.1) and CRLF. Tests use Pester 3.4 syntax.
- `$PSScriptRoot` is resolved in the script body, not in `param()` defaults - it is empty there
  under `powershell -File`.
- The pipeline never overwrites an output folder and has no resume: a partial package must never be
  mistaken for a finished one.
- RFC 3161 timestamping over `http://` is normal (the response is signed); it is best-effort.
- The GUI is built from `Source\` with the Framework's `csc.exe` by `Source\Build.ps1`; file names
  carry the version. Default output is `Chameleon-Patcher-<version>.exe` (all of `Scripts\`
  embedded, unpacked to `%LOCALAPPDATA%\ChameleonPatcher` at start); `-Variant Overlay` builds
  `Chameleon-Patcher-Overlay-<version>.exe`, which runs the `Scripts\` beside it. After any change under
  `Scripts\`, rebuild the standalone - it holds a frozen copy. At start the standalone rewrites
  changed scripts atomically, deletes files under `Scripts\` it does not ship, and refuses to run
  anything if the unpack failed.
- The shared helpers are split by subject under `Scripts\Lib\`; `PatchToolDiscovery.ps1` is the one
  entry point and loads them by an explicit list. The GUI is one partial class over
  `Source\Chameleon-Patcher.cs` and `Source\MainForm.*.cs`.
- Long comments explain past failures. Do not strip them as noise; move history to the changelog
  if a comment no longer explains current code.

## Claims that were checked and are not defects

Raised by an external review of 1.0.6 and refuted by reading the code or measuring. (The real findings
of that review - `-LiteralPath`, 7z for a folder source, flag values other than 0/1, a `<dependencies>`
block that is not the first child - are fixed in 1.0.7; see the changelog.)

- **"A failed 7z extraction leaves a partial output folder that blocks the next run."**
  `Unpack-DriverExe.ps1` removes the partial folder in its `catch` and rethrows. Only the case where
  7z succeeds but the result is not an NVIDIA package (no `setup.exe` / `setup.cfg` / `Display.Driver`)
  leaves the folder behind, and then the "Output path already exists" guard is the intended stop.
- **"`DRIVER_PATCH_PFX_PASSWORD` survives in the environment of the child processes."** The pipeline
  reads it and removes it from its own environment immediately, before Inf2Cat, signtool or 7z start.
  The measurement behind the claim passed `-PfxPassword` as well, so the variable was never read and
  never removed - not the path the GUI uses.
- **"The Test Signing warning in `Approve-DriverPatchCert.ps1` is a false alarm because `bcdedit /enum
  '{current}'` fails."** It fails when the shell is not elevated (plain `bcdedit /enum` answers
  access denied). The script is meant to run elevated, so a non-elevated measurement proves nothing.
  What an elevated, non-English Windows prints for the value was not measured either way - and no
  longer matters: since 1.2.1 the state comes from the registry (`SystemStartOptions`), not bcdedit.
- **"The gate prints `PASSED - 0/0` and exits 0."** Only with a hand-supplied empty `-WhitelistPath`
  (`'{}'`). The shipped `whitelist.json` has 61 entries, and a whitelist INF that resolves to no file
  is an error, not a skipped entry. Nobody gets 0/0 without asking for it.
- **Findings that cite files or functions the repository does not have** (`Source\Helpers\*.ps1`,
  `Source\GUI\*.ps1`, `Import-EncodedFile`, `Set-InfProperty`, `Merge-InfSections`, ...). `Source\`
  holds `Build.ps1`, `Chameleon-Patcher.cs` and `MainForm.*.cs` only; the GUI is C#, the helpers are in
  `Scripts\Lib\*.ps1` (loaded through `Scripts\PatchToolDiscovery.ps1`). Open the cited line before believing a finding; a claim that names
  something missing from the tree is invented.

Smaller claims of the same review that were already answered: the continuation counter *is* reported
(`Test-InfLineContinuations`), the merge check in the gate is not a tautology (it asserts the merged
job reached the file), and the encoding layer does not lose a BOM (UTF-16LE+BOM, UTF-8+BOM and LF-only
files round-trip byte for byte).

## Known open items (real, documented, not yet done)

- Narrowing `RM1457588` to reachable sections - needs a hardware install test.
- The NVIDIA App fixes (the `NoNVAPPSupport*` removal and the `CheckIfNotAnUpgrade` removals) have not
  been through a real install. What is measured is the failure on 2026-12-10: the installed App's
  folders gone, no `Display.NvApp` entry in `Installer2`, and the row absent from the options page on
  every 621.51 run - with `NoNVAPPSupportUDA/OEM = 1` in the section the GPU uses (16:26, 1.3.1) and
  with `userSelectable="true"` plus `level="warn"` staged in the `setup.cfg` the installer read (15:47).
  That the row now appears and the bundled App copies itself back is the same trace read forwards, not
  an observation. Confirm on hardware before claiming it.
- The installer's certificate row has no uninstall phase; trust outlives the driver.
- One-physical-line matchers (see the gate) - waiting for a single shared INF model.
- The `.pfx` failure is still recognised by a phrase in the run's output (the queries are JSON).
- No tests for the GUI, or for the scripts that need a real certificate store or the WDK.
- The `TESTSIGNING` boot-option token was checked on a machine with Test Signing OFF only; the ON
  case rests on Windows' documented behaviour, not on a measurement here.
- "Loads without Test Signing" is measured on one machine and one release (621.40, Windows 11
  26200). Nothing in the pipeline checks that every kernel binary in a package carries its own
  valid signature; a package where one does not would need Test Signing and nothing says so.
- Whether a certificate can leave `Root` once the package is installed: measured once
  (2026-11-30, changelog 1.3.0) - the staged package kept working through a device reinstall from
  the driver store and a reboot after its catalog's certificate was removed. Not measured: a
  feature update, a driver store re-import, another Windows build. Removing the certificate after
  install is therefore opt-in only (`-RemoveCertAfterInstall`).
- The cleanup component (`GpuUnlockCertCleanup`) has not been observed through an install: that
  the installer honours its `after` dependency on `Display.Driver`, and renders the row, rests on
  the certificate row using the same mechanism the other way round.
- Installing a package whose INFs equal the staged ones imports nothing: the store keeps the old
  catalog, and the row removes the certificate that signed it while trusting one that signs
  nothing on the machine. Harmless as measured (same entry), but the trust stores then say
  something other than "the certificate of the installed package".
- The GUI has no control for `-KeepSigningKey` or `-KeepOlderTrustedCerts`; it always uses a
  one-time key unless a `.pfx` is ticked, and the row always replaces older certificates.
- The installer row's `-addstore` and `-delstore` phases were observed through one full install
  (621.40, 2026-11-30); `Approve-DriverPatchCert.ps1`'s removal was not run (it needs elevation
  and changes trust). On another PC the row removes only what the build side knew about: its own
  trust stores and its `Certificates\` folder. Certificates of packages built by a different copy
  of the patcher, or before that folder was emptied, stay; `-RemoveCertAfterInstall` avoids the
  question. The removal on a second PC has not been observed.
- `Remove-SigningKey` is tested against a real key by hand only (see changelog 1.3.0), not in
  `Tests\`, which touch no store.
- `release.yml` downloads the GitHub CLI archive without checking its hash, in a job that can
  write releases; pin a SHA256 for that download.
- The released `.exe` is not Authenticode-signed; the release carries a SHA256 instead.

## When you change something

1. `.\Tests\Run.ps1` must stay green; add a test for the behaviour you change.
2. Anything that touches INF logic: one pruned real run on a driver in `Drivers\` (and a universal
   run on a renamed release such as 616.92 if the rename or gate logic changed).
3. Keep scripts ASCII and CRLF; keep the GUI phrase contract; only add to subject patterns.
   Paths that arrive through a parameter go through `-LiteralPath` (`Test-Path`, `Get-ChildItem`,
   `Resolve-Path`, `Copy-Item`, `Get-Content`): a download renamed to `...[1].exe` is a wildcard
   otherwise.
4. Add a `CHANGELOG.md` entry that says what failed before and how the change was verified.

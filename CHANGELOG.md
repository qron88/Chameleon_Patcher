# Changelog

All notable changes to Project Chameleon are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The version is declared in the assembly attributes at the top of `Source\Chameleon-Patcher.cs`
and nowhere else; see [Version](docs/development.md#version). Design notes and measurements that used to
be in the README are under [Reference notes](#reference-notes) at the end of this file.

## [1.3.1] - 2026-12-10

### Fixed
- **The NVIDIA App row never appeared, and the driver install removed an App that was already
  installed.** Two separate causes; the first one alone was enough, and 1.3.1 fixed only the second.
  1. **The INF section said "no NVIDIA App for this GPU".** `Enable-OptionalComponents.ps1` builds the
     splices for unlocked GPUs from a template captured off an **OEM** display section, and OEM
     builds ship their own software centre - so the template carries `NoNVAPPSupportOEM = 1` and
     `NoNVAPPSupportUDA = 1`, NVIDIA's way of switching the App off for a device. The script set the
     positive flag next to them, but the negative one wins. Measured 2026-12-10 on the 16:26 run of
     621.51 patched by 1.3.1: the options page listed driver, cert, PhysX and HD Audio, and
     `[SectionExtraGPU25B8_1]` - the section this machine's RTX A2000m uses - read
     `NoNVAPPSupportOEM = 1`, `NoNVAPPSupportUDA = 1`, `NVSupportGFExperienceUDA = 1`,
     `NVSupportPhysx = 1`, while `[Section001]` of the same INF, a stock section NVIDIA does offer the
     App on, carries the two support lines and neither `NoNVAPPSupport` line. The script now removes
     the whole `NoNVAPPSupport*` family from the sections the whitelisted devices use - and only
     those, under the existing clone-before-edit rule, so a stock section shared with devices NVIDIA
     does not flag stays as shipped. `NoNVAPPSupport = 0` is not an off-switch and is left alone.
     Run on a copy of the INFs of that same 621.51 package: 24 lines removed (OEM and UDA in 12
     spliced or cloned sections, `SectionExtraGPU25B8_1` included), no other line changed, and a
     second run changed nothing. Confirmed through a real install on 2026-12-10 (RTX A2000m,
     DEV_25B8, Windows 11 26200): the package rebuilt with this fix listed the NVIDIA App row on the
     options page, and after the install `C:\Program Files\NVIDIA Corporation\NVIDIA App` existed
     again (16:52:34) with `NVIDIA App.exe` 11.0.9.585 running from 16:52:38.
  2. **`CheckIfNotAnUpgrade` hid the row even after that.** The App's sub-package carries
     `<custom name="CheckIfNotAnUpgrade" level="skip">` in `setup.cfg` and the same check as
     `level="error"` in `NvApp\NvApp.nvi`, and the check is evaluated while the installer decides
     **which components exist** - before the options page, not at install time. The machine's
     installer record still said the App was there
     (`HKLM\SOFTWARE\NVIDIA Corporation\Installer2\Configs\Display.NvApp/11.0.9.585`) while its files
     had been deleted, so the answer was "a newer or a same version is present" for a machine with no
     App. 1.3.1 tried `level="warn"`, which cannot help a row that is already gone: the `setup.cfg`
     the 15:47 run actually used (`Installer2\installer.{2CC4CD35-...}\setup.cfg`) carried
     `userSelectable="true"` and `level="warn"`, and the row was still absent. Both constraints are
     now **removed**, so a package that deletes the App can put its bundled copy back; the
     constraints that read the INF support flags stay. Cost, accepted and documented: a machine whose
     App is newer than the version the package bundles ends up with the bundled one.
  Measured sequence, all on 2026-12-10: 13:37:32-13:37:36 setup.exe emptied the App's folders before
  staging itself at 13:38:00 and `Installer2` never received a `Display.NvApp` entry; 15:47 and 15:51
  (1.3.1) showed no row and put nothing back after the App was installed by hand; 16:26 (1.3.1 GUI
  build) the same, with the `NoNVAPPSupport*` lines still in place. The package is
  `continueOnFailure="true"`, so the driver installed and nothing said the App was gone.

### Changed
- **The window opens with "Build for this PC only" ticked, and the options are reordered to match
  what a run usually is.** Before: the box was off by default and sat third in the window, so every
  run paid the universal catalog rebuild - about 57 minutes on 616.86, almost all of it in Inf2Cat -
  unless the user knew to tick it, even though the run this tool exists for is the one for THIS PC.
  The order is now: build for this PC only, the installer's certificate-trust row, .pfx signing.
  The pipeline's own default (`-PruneForeignOemInfs`) stays off - a console run may want the portable
  package; only the GUI chooses. On a machine this toolkit does not unlock the run still asks first
  and offers the portable build (`ConfirmPrunedBuildIsWorthItAsync`), unchanged.
- **"Delete the output folder first if it already exists" is gone.** Before: with the box off - its
  default - an existing output folder stopped the run with an OK dialog telling the user to tick the
  checkbox or delete the folder by hand; with the box on, the user still got a second Yes/No
  confirmation before the delete. The checkbox was a setting for a decision that belongs to the
  moment the folder is found. An existing output folder now always gets one question: yes deletes it
  and patches again, no stops the run with the folder untouched. The `IsPlausibleOutputFolder` guard
  still stands between the path a child process reported and the recursive delete, and the pipeline
  itself still refuses an existing output - its contract is unchanged.
- **The installer option's label lost ", ticked by default (recommended)".** It was the longest line
  in the window and repeated what the tick already says.

### Added
- `Tests\GuiOptions.Tests.ps1`: source-contract tests for the GUI - the option order, the default tick
  states, the exact labels, the one-question behaviour for an existing output folder, and that no
  `chkOverwrite` remains anywhere in `Source\`. The GUI has no runtime tests (an open item), so these
  pin the contract at the source level; `Build.Tests.ps1` compiles the same sources with csc, so a
  broken edit fails the suite twice over.
- `Tests\NvAppInstall.Tests.ps1`: the NVIDIA App fixes above, on a synthetic package - the row becomes
  selectable, both upgrade checks are removed, the section the unlocked GPU uses loses its
  `NoNVAPPSupport*` off-switches while an `= 0` line and a section no whitelisted device uses are left
  alone, the same-named constraint of another sub-package keeps its `skip`, `-SkipInstallerSelectable`
  leaves the installer files byte for byte alone, a second run is a no-op, a package without
  `NvApp.nvi` still gets the `setup.cfg` fix, and a `Display.NvApp` block with no closing tag is left
  exactly as it was. Three of them assert exactly what changed and nothing else - the two removed
  lines, the flipped attribute, and a node count on `NvApp.nvi` so the edit cannot take a second
  constraint with it - because these are NVIDIA's own files and the catalog hashes what the pipeline
  writes. Verified with `.\Tests\Run.ps1`: 174 passed, 0 failed.

## [1.3.0] - 2026-11-30

Two things the project believed about its own trust model turned out to be wrong or wider than
needed, both found by measuring the machine 1.2.1 was built and installed on.

This release was developed and tested under the label `1.2.2_beta`; builds, logs and packages
from that day carry that name. It is numbered 1.3.0 because it adds features and changes what a
run does by default (a one-time key, older certificates replaced), which is a minor bump under
this project's scheme, not a patch.

### Changed
- **The signing key is one-time by default.** Up to 1.2.1 one non-exportable key stayed in
  `Cert:\CurrentUser\My` and signed every release, so for as long as its certificate sat in
  `LocalMachine\Root` anything running as the user could ask that key to sign code the machine
  would accept. A run now mints its own certificate (`Get-OneTimeSigningSubject`: the project name
  plus the minting time, so the trust entries of different packages can be told apart), signs the
  catalog, and deletes certificate and key container at once (`Remove-SigningKey`,
  `Remove-Item -DeleteKey`) - and again in the pipeline's `finally` block, so a run that dies
  between minting and signing leaves no key either. The public `.cer` stays in `Certificates\` and
  in the package. The cost, accepted on purpose: every package needs its own trust step (the
  installer's certificate row does it) and trust entries accumulate until removed.
  `-KeepSigningKey` selects the previous behaviour; `-CertThumbprint` and `-PfxPath` imply it
  (`Get-SigningKeyMode`). A one-time run never uses or deletes an older kept key - it lists them.
  The GUI has no control for this: it uses a one-time key unless a `.pfx` is ticked.
- **The one-time key exists only while signtool runs.** The first cut of this release minted the
  certificate before `Sign-DriverPackage.ps1`, which runs `Inf2Cat` and then `signtool` - so the
  key sat in `Cert:\CurrentUser\My`, usable by anything running as the user, for the whole catalog
  rebuild: minutes for a pruned build, about an hour for a universal one. `Sign-DriverPackage.ps1`
  now has two halves, `-CatalogOnly` (Inf2Cat and the membership check, no certificate looked for)
  and `-SignOnly` (signtool and the checks, no Inf2Cat); without either it does both as before.
  The pipeline rebuilds the catalog, then mints, then signs, then deletes, and logs how long the
  key existed. The run's steps are now "Rebuilding catalog" and "Signing certificate + signing
  catalog"; the count is unchanged.
- **Trusting a certificate replaces the older project certificates.** One certificate per package
  would otherwise leave one more self-signed root behind on every install. After adding the new
  certificate, `Approve-DriverPatchCert.ps1` removes the older ones from `LocalMachine\Root` and
  `TrustedPublisher` (listed inside the same confirmation), and the installer's certificate row
  does the same through `certutil -delstore <store> <thumbprint>` phases appended after its
  `-addstore` phases. The selection is `Select-SupersededPatchCertificate`: the project identity
  check, minus the certificate being trusted, and nothing when that one is unreadable. The row's
  list is resolved when the package is built and written as plain
  thumbprints (`Get-NviCertRemovalPhases`) - a script deciding at install time would depend on the
  execution policy and put unsigned code into an elevated installer. It has two sources: the build
  PC's trust stores, and the `DriverPatchSigning*.cer` files in `Certificates\`
  (`Get-PatchCertificatesFromFolder`), the public certificate of every package the patcher built
  before. The folder is what lets a universal package installed on another PC remove its
  predecessors there; with the stores alone the row removed nothing on any machine but the one
  that built it. The row's description says how many certificates it removes. Opt out with
  `-KeepOlderTrustedCerts` (pipeline, `Add-SetupCertOption.ps1`, `Approve-DriverPatchCert.ps1`).
  Cost: a package signed with a removed certificate, including an older one kept in the driver
  store for rollback, no longer validates until its certificate is trusted again.

### Added
- **`-RemoveCertAfterInstall`: the installer can remove the package's certificate again.** Opt-in.
  `Add-SetupCertOption.ps1 -RemoveAfterInstall` adds a second component, `GpuUnlockCertCleanup`
  (row "Chameleon cert. cleanup", from `templates\GpuUnlockCertCleanup.nvi.template`), declared in
  `setup.cfg` with a `type="after"` dependency on `Display.Driver`; its phases are
  `certutil -delstore` of the embedded certificate from `Root` and `TrustedPublisher`. With both
  rows ticked an install adds the certificate, installs the driver and removes the certificate,
  leaving no project root. It follows from the measurement under Verification (a staged package
  kept working without its certificate) and is off by default because that measurement does not
  cover a Windows feature update. The step refuses the switch when the certificate to embed is
  unreadable, and undoes only its own part if it fails.

### Housekeeping (no change in what a run produces)
- **`whitelist.json` is a quarter of its size** (190,746 -> 50,804 bytes; it is also embedded in
  the `.exe`). 61 entries carried 12 distinct `template_section_family` bodies, each written out
  in full. An entry that shares an earlier entry's family now names that entry's `key` instead
  (a string where the object was); `Get-WhitelistTemplateFamily` resolves it, a reference that
  names no entry with a written-out family throws, references do not chain, and the written-out
  form still works everywhere. The file was rewritten by a script that then compared every
  entry's resolved family and other fields with the original: 61 checked, 49 replaced, 0
  differences.
- Removed `Find-SectionBounds` from `Add-ExtraGpuSupport.ps1` (no caller anywhere).
- `Add-SetupCertOption.ps1`: appending phases to an `.nvi` was written out twice (the certificate
  row and the cleanup row); it is one function, `Add-NviPhaseLines`.
- `Remove-DriverPatchCert.ps1` had its own copy of the subject patterns as the `-SubjectPattern`
  default; the default is now the library's list (`$script:DriverPatchSubjectPatterns`), the one
  the comments already said it "must match". The parameter still overrides it.
- `PatchToolDiscovery.ps1`: the 55-line index of library functions in its header, which had to be
  edited by hand with every function added, is a six-line list of the `Lib\` files.
- Tests: `New-ScratchDir` / `Remove-ScratchDir` were defined in each of the four suites and the
  in-memory certificate builder three times; they are in `Tests\TestHelpers.ps1`.
- Verified by building the same package before and after (pruned, 621.35 installer `.exe`): of
  1146 files, the 4 that differ are the ones that carry the run's certificate (`NV_DISP.CAT`,
  `GpuUnlockCert.cer`, the two `.nvi`); the patched INF and `setup.cfg` are byte-identical. The
  pruned build exercises the 58 `nv_dispi.inf` entries; the 3 `nvami.inf` entries are covered by
  the entry-by-entry comparison above, not by that run. `Tests\Run.ps1`: 142 passed, three of
  them new (the reference form, a broken reference, every shipped entry resolving).

### Fixed
- **The toolkit claimed Test Signing was required and that a patched driver "cannot load" with
  Secure Boot on.** README, `docs\signing-and-trust.md`, AGENTS.md, the pipeline's preflight and
  `Approve-DriverPatchCert.ps1` all said so. It is true of a driver whose binaries are self-signed
  and not of this toolkit's output: the patch edits INFs only, `nvlddmkm.sys` keeps NVIDIA's
  embedded signature (checked by the kernel at load), and the self-signed catalog is checked by
  Plug and Play at install, where a certificate in `LocalMachine\Root` is enough.
  `Get-BootSigningAdvice` no longer warns about Secure Boot on or Test Signing off; it says one
  thing, when Test Signing is ON: that it is not needed here. The documentation no longer tells
  anyone to turn Secure Boot off or run `bcdedit /set testsigning on`.
- **Documentation implied a second copy of the certificate in `CurrentUser\Root`.** There is none
  and never was: `certutil -addstore Root` writes the machine store, and the per-user view merges
  it in. Said explicitly now, because the entry shown there looks like a separate one.

### Verification
- The measurement behind the Test Signing fix, on the machine 1.2.1's package was installed on
  (Windows 11 Pro 26200, RTX A2000m `DEV_25B8`, driver 621.40): `Confirm-SecureBootUEFI` True;
  `bcdedit /enum {current}` elevated shows no `testsigning`, `nointegritychecks` or `loadoptions`;
  `SystemStartOptions` has no `TESTSIGNING`; `Win32_DeviceGuard.SecurityServicesRunning` includes
  2 (memory integrity). `Get-PnpDevice` reports the GPU `OK` / `CM_PROB_NONE`, service `nvlddmkm`
  Running, `nvidia-smi` lists the card. The loaded
  `DriverStore\...\nv_dispwi.inf_amd64_...\nvlddmkm.sys` has a valid embedded signature by
  `CN=NVIDIA Corporation`; `NV_DISP.CAT` in the same folder is signed by the project certificate;
  the INF carries the spliced `SectionExtraGPU25B8_1` lines. One machine, one release.
- `Remove-SigningKey` against a real throwaway certificate (non-exportable, `CurrentUser\My`): the
  key file under `%APPDATA%\Microsoft\Crypto` existed before the call and was gone after it, and
  the certificate was no longer listed.
- A real run with the new default: pruned build from the 621.40 package NVIDIA App staged, all 9
  steps in 136 s. The catalog is signed by
  `CN=Chameleon Project - Customised driver for Nvidia GPU (one-time key 20261130-134955)`; after
  the run that certificate is not in `Cert:\CurrentUser\My`, and the kept key from 1.2.1 that was
  there before is still there, untouched and reported. The package's `GpuUnlockCert.nvi` parses
  as XML and holds the 4 `-addstore` phases followed by 8 `-delstore` phases for the two project
  certificates trusted on that PC (`5A542FA0...` in `Root` and `TrustedPublisher`, and
  `2A4A4A0C...`, `CN=Local NVIDIA Driver Patch - Admin`, in `Root` only); the same two are what `Approve-DriverPatchCert.ps1`'s selection
  returns when asked read-only. No trust store was changed.
- The reordered signing, on a pruned build from the 621.35 installer `.exe` (the staged 621.40
  package was gone by then - the driver had been removed with DDU): 9 steps, 145 s, step 7
  "Rebuilding catalog" reported `1 catalog(s) rebuilt (not signed yet)`, step 8 minted, signed
  (timestamped) and logged `One-time signing key deleted ... after 1 s`. Catalog signer and the
  embedded `.cer` have the same thumbprint; no project certificate is left in
  `Cert:\CurrentUser\My`. That package also carries the cleanup row and a removal list of four
  earlier certificates, all from the `Certificates\` folder (none was trusted on the PC any more).
- `Tests\Run.ps1`: 139 passed (was 122; two cover the order - catalog, mint, sign, delete, with no
  Inf2Cat between minting and signing - and `Sign-DriverPackage.ps1` refusing both halves at once; three of the new ones cover the cleanup component: absent
  without the switch, ordered after `Display.Driver` and removing only the embedded certificate
  with it, refused for an unreadable `.cer`; one covers the `Certificates\` folder as a source:
  earlier project certificates listed, the package's own, a foreign one, a broken file and a
  `.cer` under another name not). The two boot-advice tests became three; four cover the
  key-mode rule, the one-time subject, `Remove-SigningKey` on a thumbprint that is in no store,
  and that the pipeline deletes the key on both paths (a text check - the real thing needs a store
  and the WDK); six cover the replacement: the selection rule on in-memory certificates, the
  generated phases, and `Add-SetupCertOption.ps1` writing them after the additions, never listing
  the embedded certificate, and writing none with `-KeepOlderTrustedCerts`, with an empty list or
  with an unreadable `.cer`.
- `Source\Build.ps1` built `Chameleon-Patcher-1.3.0.exe` (file version 1.3.0.0, product
  version `1.3.0`).
- An install of that package on the same PC (setup.exe, custom install, *Chameleon GPU cert.* left
  ticked, same driver version 621.40 already installed). The row's phases ran: afterwards
  `LocalMachine\Root` and `TrustedPublisher` hold the one-time certificate `E673EC1F...` and
  neither `5A542FA0...` nor `2A4A4A0C...`. This is the first time the row was observed through a
  full install, additions and removals both.
- **What that install also showed - a case the replacement did not foresee.** The new package's
  INFs are identical to the staged ones, so Windows kept the existing driver store package
  (`nv_dispwi.inf_amd64_a6f4b7a2c12bd307`, staged 2026-11-25) and imported nothing:
  `setupapi.dev.log` has a `Device Install` section at 13:58 that succeeded from that package and
  no import. Its `NV_DISP.CAT` is signed by `5A542FA0...`, the certificate the row had just
  removed, and now reports an untrusted root. The device stayed `OK`, and after a reboot
  (14:03) it is still `OK` / `CM_PROB_NONE`, `nvlddmkm` Running, `nvidia-smi` lists the card, no
  Code Integrity event names the driver; Secure Boot on, Test Signing off. So on this machine a
  staged package keeps working - through a device reinstall from the store and a reboot - after
  the certificate that signed its catalog has left `Root`. Nothing was changed in the code for
  this case; it is recorded under the open items in AGENTS.md.
- **A real import, from a clean driver store, of a universal package built on another PC.** The
  driver was removed with DDU (no `nv_disp*` package left, no `nvlddmkm` service, the GPU on the
  Microsoft basic adapter), the project certificates were removed from `Root` and
  `TrustedPublisher` by hand, and a universal 621.40 package (43 INFs, built by this release's GUI,
  then still labelled 1.2.2_beta and from before the signing was reordered, on a second machine, one-time certificate `352FAF39...`) was installed with the certificate row
  ticked. `setupapi.dev.log`, 16:21: `Setup Import Driver Package ... nv_dispi.inf`,
  `Driver package catalog is valid`, the WHQL check on the catalog fails with `0x800b0109`
  (untrusted root for that policy, as expected of a self-signed catalog), the next check reports
  `Success: File is signed in Authenticode(tm) catalog` and exits `0xe0000241` (Authenticode
  signature by a trusted publisher), `Signer Score = 0x0F000000 (Authenticode)`, signer name the
  one-time certificate; `Core Driver Package Import` and the device install both exit SUCCESS.
  Afterwards: `nv_dispi.inf_amd64_670d6063080aef42` in the driver store with `NV_DISP.CAT` Valid,
  the GPU `OK` / `CM_PROB_NONE`, `nvlddmkm` Running from that folder with NVIDIA's embedded
  signature, `nvidia-smi` listing the card; `Root` and `TrustedPublisher` hold `352FAF39...` and
  nothing else of the project; Secure Boot on, no `TESTSIGNING`. This is the import the earlier
  entries could not show (the store had kept the old package), and it confirms the Test Signing
  fix on the path that matters: staging a self-signed catalog needs the certificate in `Root`
  (and `TrustedPublisher` for no prompt), nothing more. The package's removal list named one
  certificate of the build PC that was not present here; `certutil -delstore` on it failed
  nothing. Removal across machines is therefore still unobserved. After a reboot (16:25) the
  state is the same: the GPU `OK`, `nvlddmkm` Running from the new package, the catalog Valid,
  memory integrity running, no Code Integrity event naming the driver, and `nvidia-smi` showing
  7 GB of the card's memory in use by a compute workload.
- **Not done:** `Approve-DriverPatchCert.ps1`'s removal was not run; `-KeepSigningKey`, `-CertThumbprint` and `-PfxPath` were not re-run end to
  end after the change; the GUI was built but not driven. Whether a certificate can be taken out
  of `Root` once its package is installed is not measured, so nothing does that.

## [1.2.1] - 2026-11-26

A review of 1.2.0 against the project's own threat model ("blessing something that is not
NVIDIA's", "a package that looks finished but is not"). Each entry says what was wrong before.

### Fixed
- **A failed run left its half-done work under the final output name.** The pipeline unpacked
  straight into `<source>_Patched` and nothing cleaned up when a later step failed, so a run stopped
  by the verification gate, `Inf2Cat` or `signtool` left a `<source>_Patched` folder holding
  `setup.exe`, patched INFs and NVIDIA's now-invalid catalog - the "partial package mistaken for a
  finished one" that AGENTS.md says must not happen. Every step now works in `<output>.partial`,
  which is renamed to `<output>` as the last act of a successful run. A failed run leaves the
  `.partial` folder (kept for inspection, announced in a warning) and the next run removes it.
- **Folder sources were only verified inside `Display.Driver`.** `Test-DriverSource` never looked at
  `setup.exe`, `NVI2` or the other components, while the GUI described the copy as "verified as
  NVIDIA's" and offered to launch its `setup.exe`. Since 1.2.0 made the folder NVIDIA App stages the
  offered default source - a folder ordinary users can write to (`BUILTIN\Users: Write` on the
  staging directory, read from its ACL) - that gap sat on the main path. Every PE file outside
  `Display.Driver` must now carry a valid NVIDIA/Microsoft signature. Measured on a staged 621.40
  package: 14 such files (13 NVIDIA, 1 Microsoft), all valid, about one second.
- **What a folder cannot prove is now said instead of implied.** `setup.cfg` and the `.nvi` manifests
  are signed by nobody and are in no catalog, yet they direct what `setup.exe` runs (the project's
  own `GpuUnlockCert.nvi` runs `certutil` that way). The source report carries a `NOT verifiable`
  note for them, the GUI text no longer says "verified as NVIDIA's", and the docs explain the limit.
- **The Test Signing warning depended on the display language.** `Approve-DriverPatchCert.ps1`
  matched `testsigning  Yes` in `bcdedit`'s output, which is localized and needs elevation. The state
  now comes from the registry (`SystemStartOptions` for Test Signing,
  `SecureBoot\State\UEFISecureBootEnabled` for Secure Boot) through `Get-BootSigningState`. Read on a
  pl-PL Windows 11 without elevation; the `TESTSIGNING` token itself was only observed absent (Test
  Signing is off on that machine), so the ON case rests on Windows' documented behaviour.
- **A build could run for an hour before anyone learned the result cannot load.** The pipeline's
  preflight now prints the same boot-state warnings (Secure Boot on, Test Signing off) before the
  unpack. A warning, not a stop: a package is often built on one machine for another.
- **Output for an NVIDIA App source landed in NVIDIA App's own folder.** The default was
  `<source>_Patched` beside the source, i.e. `...\ota-artifacts\grd\post-processing\<hash>_Patched`.
  For that source the default is now `Downloads\NVIDIA-<version>-<hash8>_Patched`
  (`Get-DefaultOutputPath`); every other source is unchanged. The GUI's delete-before-overwrite
  check accepts an output outside the source's parent only when it also looks like a driver package.
- **The 7z CLI was taken from a user-writable place first.** `Find-SevenZip` tried
  `%LOCALAPPDATA%\Microsoft\WindowsApps\7z.exe` before `Program Files`. 7z decides which bytes land
  in the package after the download's signature was checked, so admin-installed copies now come
  first (`Get-SevenZipCandidatePaths`); the alias and `PATH` remain as fallbacks.
- **Standalone script unpacking.** A failed unpack only showed a message and the GUI then ran
  whatever older scripts were in `%LOCALAPPDATA%\ChameleonPatcher\Scripts`; Start is now refused for
  that session. Scripts a newer build no longer ships were never removed; they are now. The write
  described as atomic was delete-then-move; it is `File.Replace` for an existing file.
- **The startup offer's text wrapped badly.** The message box broke the opening sentence two words
  before its end and cut the folder in the middle of `NVIDIA App`. Version and date now have a line
  each and the folder is broken only after a backslash; "as usual" is gone from the last line.

### Changed
- **The GUI reads JSON from the pipeline.** `-ShowOutputPath`, `-CheckLocalGpuSupport`,
  `-CheckPatchTools`, `-CheckSource` and `-CheckNvAppStaged` take `-Json` and answer with one line
  (`query`, `verdict`, details as properties). The GUI no longer recognises verdict words, line
  prefixes and four-space indentation; this closes the "GUI <-> pipeline text protocol" open item
  for the queries. Without `-Json` the text reports are unchanged. Still text: the `.pfx` failure
  phrase in the run's own output. `Build.ps1` references `System.Web.Extensions.dll`
  (`JavaScriptSerializer`, part of the .NET Framework).
- **`PatchToolDiscovery.ps1` is split by subject.** Its 1,800 lines moved, unchanged, to
  `Scripts\Lib\` (`Tools`, `Package`, `Inf`, `Hardware`, `Certificates`, `Source`).
  `PatchToolDiscovery.ps1` stays the one entry point and loads them by an explicit list, so every
  script and test dot-sources it exactly as before.
- **The GUI source is split too.** `MainForm` is one partial class over `Chameleon-Patcher.cs` and
  `MainForm.Ui.cs` / `.Dialogs.cs` / `.Pipeline.cs` / `.Log.cs` / `.Run.cs`; `Build.ps1` compiles
  every `.cs` in `Source\`. Methods were moved, not edited.
- **README rewritten around getting a driver installed.** It went from 1,072 lines to about 270:
  what the tool does, a numbered quick start, requirements, using the app, the command line,
  installing, and a per-generation summary of supported GPUs. It now shows two screenshots
  (`docs\images\main-window.png` and `nvapp-offer.png`, taken from the 1.2.1 overlay build) and
  points at Releases for the `.exe` instead of only "build it". The reference material moved - text
  unchanged except for links and the `.partial` wording - to `docs\supported-gpus.md`,
  `docs\gui.md`, `docs\pipeline.md`, `docs\signing-and-trust.md` and `docs\development.md`.

### Added
- **CI.** `.github\workflows\ci.yml` runs on every push and pull request (`windows-latest`, Windows
  PowerShell 5.1): ASCII check on every `.ps1`, `Tests\Run.ps1`, both builds, SHA256.
  `.github\workflows\release.yml` runs on a `v<version>` tag: it refuses a tag that does not match
  the source version, tests, builds the standalone `.exe` from the tagged commit and attaches it to
  the release with a `.sha256` file. `ci.yml` ran green on its third attempt: the first two
  failed in the ASCII check, because `Get-ChildItem -LiteralPath ... -Include *.ps1` does not filter
  and the check read the `.cs` sources and the images too; it now filters with `Where-Object`.
  The run on `main` after the merge then failed in one test that predates this release
  (`rejects a certificate issued by someone else`): the issued test certificate took its validity
  from a fresh `Get-Date`, and when a second ticked over after the issuer was made, its `notAfter`
  was one second later than the issuer's and `CertificateRequest.Create` refused it. The test now
  uses the issuer's own validity.
  `release.yml` published v1.2.1 on its fourth attempt (the tag was moved to each fix). What it
  needed that the first version did not have: the GitHub CLI installed in the job (taken from the
  `cli/cli` release as `gh_<version>_windows_amd64.zip`), extraction with `7z` into its own folder
  (`-oghcli` as one token, `-y` - the archive's root `LICENSE` collided with the repository's, and
  `System.IO.Compression.ZipFile` is not loaded in Windows PowerShell 5.1), and
  `$ErrorActionPreference = 'Continue'` around `gh release view`, whose "release not found" on
  stderr otherwise ends the step.
- `Tests\PipelineSafety.Tests.ps1`, 27 tests: 7z lookup order, the boot-state reader and its
  wording, `Get-DefaultOutputPath`, whole-package source verification (unsigned `setup.exe` and a
  planted `NVI2` DLL refused, a validly signed binary accepted, the manifest note), the `-Json`
  answers (including a path with `[1]` in it), the `.partial` behaviour on a run that fails before
  signing, and `Remove-ForeignOemInfs.ps1` - until now the one script that deletes files and had no
  test (prunes by hardware, keeps a foreign-SUBSYS match out, honours `-KeepInf` and `-WhatIf`,
  leaves companions and no staging folder, refuses to prune to zero INFs).

### Verified
- `Tests\Run.ps1`: 122 passed (95 before), about 20 s - the new suite starts the pipeline as a child
  process several times.
- Both variants build clean; the overlay build was started on a machine with a staged 621.40
  package and showed the startup offer, i.e. the `-CheckNvAppStaged -Json` round trip works in the
  GUI. The dialog text was checked from a screenshot.
- The `-Json` queries were run against the real staged package (`-ShowOutputPath` answered
  `Downloads\NVIDIA-621.40-8f0c84c5_Patched`).
- A real run, after the release: the standalone 1.2.1 GUI, pruned build, on the 621.40 package
  NVIDIA App staged (RTX A2000m, `DEV_25B8&SUBSYS_000010DE`). All 9 steps passed in 2 min 21 s: the
  source check reported 239 of 246 `Display.Driver` files in NVIDIA's catalog, the 14 installer
  binaries and the 5 unverifiable manifests; the preflight warned that Secure Boot is on and Test
  Signing off; the gate passed 58/58 on `nv_dispwi.inf` (this release's name for `nv_dispi.inf`);
  the work was done in `...\Downloads\NVIDIA-621.40-8f0c84c5_Patched_RTX-A2000m.partial` and the
  finished package is under the final name with no `.partial` left behind. On that run 36 of the
  58 entries logged "no stock install section ... is close enough to the captured template" (best
  match 0.71 against the 0.8 threshold) and were spliced as captured; the A2000m entry itself did
  get its donor line.
- **Not done:** installing that package (Secure Boot is on, on the machine it was built on); the
  GUI's other dialogs (missing tools, untrusted source, pruned build on an unsupported GPU) compile
  against the JSON fields but were not exercised by hand.

## [1.2.0] - 2026-11-25

### Added
- The GUI now offers the option to patch the driver that was downloaded directly via the NVIDIA App.
  NVIDIA App's update framework stages each downloaded driver as a fully unpacked package under
  `C:\ProgramData\NVIDIA Corporation\NVIDIA App\UpdateFramework\ota-artifacts\grd\post-processing\<hash>`
  - already a valid `-SourcePackagePath` source, so a user who let NVIDIA App download the driver
  used to have to find that hidden folder with the folder picker to skip the multi-GB download +
  unpack. On window open the GUI asks the pipeline (`-CheckNvAppStaged`, verdict words
  `NVAPP_STAGED` / `NVAPP_NONE`) and, if a package is staged, offers it by version and date;
  accepting fills the source box, declining leaves the window exactly as before. It is a prefill,
  not a run: the staged package is copied (never modified in place), verified as NVIDIA's and
  patched/re-signed by the unchanged flow on Start.
- `Find-NvAppStagedPackage` (in `PatchToolDiscovery.ps1`) + the `-CheckNvAppStaged` query in
  `Invoke-DriverPatchPipeline.ps1`. The staging rule lives with the other pipeline rules, so the
  GUI and a direct run cannot disagree about what counts as a package: it reuses
  `Test-DriverPackageRoot` and picks the newest candidate by `setup.exe` timestamp. `<hash>_Patched`
  folders from earlier runs sit beside the staged packages and pass `Test-DriverPackageRoot` too
  (their re-signed `setup.exe`/`setup.cfg`/`Display.Driver` are all present), so `*_Patched*` leaves
  are skipped - they would only earn the user a `SOURCE_UNTRUSTED` refusal.
- `Tests\PatchToolDiscovery.Tests.ps1`: 5 tests for `Find-NvAppStagedPackage` (missing root,
  non-package folders ignored, newest picked with version from `setup.cfg`, `*_Patched` skipped,
  missing version attribute still offered). `Tests\Run.ps1`: 95 passed. Verified read-only against
  a real staged 621.40 package: `-CheckNvAppStaged` named the right hash folder, version and date.
  The GUI prefill itself is untested (GUI code has no tests); the standalone exe rebuilt clean.

## [1.1.1] - 2026-11-20

Merge of the 1.1.0 standalone build with the useful parts of an independent implementation of the
same feature (`Chameleon_Patcher_Qwen`, 1.1.0q).

### Added
- `Tests\Build.Tests.ps1` (9 tests): output naming of both variants, version read from the
  assembly attributes, `-OutputPath` refused with `-Variant All`, every real `Scripts\` file embedded
  byte for byte, the overlay embedding nothing, refusal when `Scripts\` is missing. Compiles
  throwaway exes into `%TEMP%` with the real `csc.exe`.

### Changed
- The standalone exe now writes each extracted script atomically (temp file beside the target,
  then move), so a crash or full disk cannot leave a half-written script. Before, `File.WriteAllBytes`
  wrote in place; the next start repaired it, but only if it got that far. Extraction still compares
  bytes on every start and repairs modified files, under the named mutex.
- Version 1.1.1.

## [1.1.0] - 2026-11-20

Milestone: the toolkit can now be distributed as one file.

### Added
- `Build.ps1 -Variant Standalone|Overlay|All` (default Standalone; the overlay build is made only
  with `-Variant Overlay` or `All`). Standalone produces
  `Chameleon-Patcher-<version>.exe`: compiled with `/define:STANDALONE`, it embeds everything under
  `Scripts\` and unpacks it to `%LOCALAPPDATA%\ChameleonPatcher\Scripts` on every start (missing or
  modified files are rewritten byte for byte). Signing keys live in
  `%LOCALAPPDATA%\ChameleonPatcher\Certificates`, next to that `Scripts` folder, where the scripts
  already look relative to themselves. The overlay `Chameleon-Patcher.exe` behaves as before
  (`Scripts\` and `Certificates\` beside the exe). Verified: overlay has 0 embedded resources,
  standalone 15; extracted files hash-identical to the repo; both start; `-CheckPatchTools` runs
  from the extracted copy. `Tests\Run.ps1` not re-run (scripts unchanged).

### Changed
- Built executables carry the version in their file name (`Chameleon-Patcher-1.1.0.exe` for
  the standalone build, `Chameleon-Patcher-Overlay-1.1.0.exe` for the overlay), read by `Build.ps1` from
  `AssemblyInformationalVersion`, so file name, Win32 version resource and log header cannot drift.
  The committed unversioned `Chameleon-Patcher.exe` is no longer rebuilt by the script.

## [1.0.7] - 2026-11-14

### Fixed

- **A driver path containing `[` or `]` is no longer read as a wildcard.** Path parameters went through
  `Resolve-Path`, `Test-Path` and `Get-ChildItem` without `-LiteralPath`, so a download renamed by the
  browser to `...[1].exe` (or a package folder with such a name) resolved to nothing and the run died
  with `Cannot bind argument to parameter 'Path' because it is an empty string`. Every path coming from
  a parameter in `Scripts\*.ps1` now uses `-LiteralPath` (the `Cert:` provider calls are untouched).
  Checked: `Resolve-Path` on a `x[1]` folder returned nothing before and the folder itself with
  `-LiteralPath`; a new test patches and gates a package whose folder is called `br[1]-...`.
- **The GUI no longer demands 7-Zip for a source that is already an unpacked folder.**
  `-CheckPatchTools` treated a missing 7z CLI as fatal whatever the source, and the GUI refused to start;
  the run itself never calls 7z for `-SourcePackagePath`. The GUI now passes the folder to the query and
  the pipeline answers `7z:       NOT NEEDED`; an `.exe` source behaves as before. The exe was rebuilt.
- **NVIDIA's own feature-flag values are no longer overwritten.** `Enable-OptionalComponents.ps1` took
  anything but `1` for "switched off", so `NVSupportGFExperienceUDA = 11` (38 stock sections in 621.24)
  would have been rewritten to `= 1` on any such section a whitelisted GPU used, dropping its comment.
  Only `= 0` is switched on now, in place. No effect on any package built so far (those 38 sections were
  never reached); covered by a new test.
- **`Add-SetupCertOption.ps1` finds an existing `<dependencies>` block anywhere inside Display.Driver.**
  It recognised one only as the first child; a block further down got a second, sibling
  `<dependencies>` next to it. The real 621.24 `setup.cfg` has it first, so no built package was
  affected. Covered by a new test.

Not changed on purpose: `Unpack-DriverExe.ps1` already removes the partial folder when 7z fails (the
leftover case is only "7z succeeded but the result is not a driver package"), and the password
environment variable is already removed by the pipeline before anything else runs.

## [1.0.6] - 2026-11-13

### Security

- **The source has to be NVIDIA's.** Every run re-signs its input with a certificate the machine
  trusts as a root, so the input is now verified before anything is unpacked or copied
  (`Test-DriverSource` in `PatchToolDiscovery.ps1`). An `.exe` needs a valid Authenticode signature
  from NVIDIA (it covers the appended 7z archive). A folder needs every catalog its display INFs
  declare to carry a valid NVIDIA/WHQL signature, and every INF and driver binary to be a member of
  one - or, for an installer plugin outside the catalog, a valid NVIDIA/Microsoft signature of its
  own. Catalog membership is checked through wintrust (`CryptCATAdminCalcHashFromFileHandle2` +
  `CryptCATGetMemberInfo`), about 20 s for a 2.7 GB `Display.Driver`. Of the six packages in
  `Drivers\`, the two signed `CN=FrankenDriver` (528.24, 610.47) are refused; a folder with one
  hand-edited INF is refused. `-SkipSourceVerification` overrides it, `-CheckSource` answers
  `SOURCE_OK` / `SOURCE_UNTRUSTED` without running anything, and the GUI asks before overriding.
- **No password on any command line.** A `.pfx` is now imported into `Cert:\CurrentUser\My` once
  (key non-exportable, `Import-SigningPfx`) and signing always runs `signtool /sha1` from the store.
  The `signtool /f <pfx> /p <password>` route is gone. A run that signed with an imported `.pfx`
  skips the old-key cleanup, so a foreign key can never cost this PC its own non-exportable one.
- **Certificates are recognised by identity, not by a name substring.** `Test-ProjectSigningCertificate`
  requires self-signed, Code Signing EKU, not a CA, and a project subject. The automatic cleanup of
  `Cert:\CurrentUser\My`, `Remove-DriverPatchCert.ps1 -AllPatchCerts` and
  `Approve-DriverPatchCert.ps1` all use it, so a third-party certificate that merely contains
  "Chameleon" or "Driver Patch" is neither deleted nor trusted. `-Thumbprint` still removes anything
  named explicitly.
- **New certificates are explicitly not CAs.** `New-DriverSigningCert.ps1` adds a critical Basic
  Constraints `CA=false`, so a certificate sitting in `Root` cannot vouch for other certificates.
- **No bare tool names in privileged places.** The GUI starts `System32\WindowsPowerShell\v1.0\powershell.exe`
  by full path (with `UseShellExecute=false` a bare name is looked up in the application folder
  first); `certutil.exe` and `bcdedit.exe` are called by full System32 path (`Get-SystemToolPath`).
  The GUI's "open download page" button only opens `https://` addresses.
- `Approve-DriverPatchCert.ps1` warns when Test Signing is off on the current boot and prints the
  thumbprint next to a prompt to compare it with the signing run's.

### Fixed

- **Spliced install sections were missing what newer releases install.** The section bodies in
  `whitelist.json` were captured from 595.79; a stock 621.24 install section also carries
  `CopyFiles = nv_ngx_builtins_copyfiles__01`, so every device added from the template installed
  without those files. `Merge-InfTemplateWithDonor` now picks the closest stock install section of
  the INF being patched (Jaccard over its lines, >= 0.8) and appends every section-referencing
  directive it carries for a job the template does not do (keyed on the directive and the section
  family with its `__NN` number stripped), plus any companion section the template lacks. Feature
  flags are never copied. The gate asks the same question the other way round and fails on a spliced
  section that lacks such a job: on 621.24 the 1.0.5 patcher's output fails with 48 findings (47 in
  `nv_dispi.inf`, 1 in `nvami.inf`), 1.0.6's passes.
- **PhysX / NVIDIA App flags no longer spill onto other GPUs.** `Enable-OptionalComponents.ps1`
  edited a reused stock install section in place even when NVIDIA's own device lines also used it -
  on 621.24 that is `Section017` in `nv_dispi.inf` and `Section139` / `Section141` in `nvami.inf`.
  Such a section is now cloned as `<section>_ChameleonOpt` (with its companions) and only the
  whitelisted lines point at the clone. A flag present as `= 0` is switched to `1` instead of
  counting as present. Section headers go through the shared pattern and insertion through
  `Get-InfSectionIndex`.
- **The GUI read the pipeline's output in the wrong encoding.** A windowless redirected
  `powershell.exe` writes in the OEM codepage (852 on a Polish system) and the GUI decodes UTF-8, so a
  path with `Ł` came back from `-ShowOutputPath` with U+FFFD and became `-OutputPath`. The pipeline
  now sets `[Console]::OutputEncoding` to UTF-8; verified round-trip with a `Łodz_żtest` folder.
- **The last lines of a failed run could be missing from the log.** `Process.Exited` can fire before
  the asynchronous stdout/stderr readers drain; the handler now calls the parameterless
  `WaitForExit()` first, so the closing error message - and the phrase that reopens the `.pfx`
  fields - are always seen.
- **The GUI only deletes an output folder that looks like one.** Before `Directory.Delete` the path
  reported by the pipeline must sit beside the source and end in `_Patched` / contain `_Patched_`.
- **Catalogs are paired by `CatalogFile=`, not by file name**, and after signing every INF is
  checked to be a member of the catalog it declares (`Get-InfDeclaredCatalog`,
  `Get-CatalogNonMember`). A `.cat` no INF declares is reported and left unsigned.
- **The RM override is matched as a directive.** Patcher and gate both use `Test-InfRmOverrideLine`
  (`HKR,,RM1457588,` on the non-comment part of a line); a comment that mentions the value no longer
  satisfies either.
- **The gate also audits stock sections** that whitelisted device lines point at, not only the
  spliced `SectionExtraGPU*` families.
- **An ambiguous INF rename stops the run.** If the widened `<stem>*.inf` / `<stem minus one>*.inf`
  lookup matches more than one file, `Resolve-WhitelistInf` throws instead of patching all of them;
  `-KeepInf` keeps its "anything named like this" meaning through `-AllowMany`.
- Spliced section names are checked against every section already in the file, so a re-run or a
  later entry can no longer merge two install sections under one name.
- **Package files are written atomically** (`Write-TextFileAtomic`: temp file in the same folder,
  then `File.Replace`), so a killed run cannot leave a truncated INF.
- `Find-WdkTool` ignores ARM builds of `signtool.exe` / `Inf2Cat.exe`.
- The RM override's per-section "next header" lookup was a pipeline filter over every header -
  quadratic on 3,000-section OEM INFs; it is a single precomputed map now.
- The GUI's tool check allows 120 s (the SDK search alone could exceed the old 20 s bound, and a
  timed-out check was silently skipped).
- `[Strings]` descriptions with a `"` are escaped by doubling it.
- The gate printed a stray `0` (the unused return value of `Test-InfLineContinuations`).
- The README said the `.pfx` password variable stayed in the child's environment for the whole run;
  the pipeline has removed it before doing anything else since 1.0.5.

- **A driver download must be NVIDIA's own.** The signature check accepted Microsoft-signed files
  too (WHQL countersigns NVIDIA's catalogs), so any Microsoft-signed `.exe` - `cmd.exe`, say - passed
  as a driver source. `.exe` sources now require NVIDIA (`Test-NvidiaSignature -NvidiaOnly`); catalogs
  and installer plugins still accept either. Found while writing the tests below.

### Added

- **The Pester suites are back** (`Tests\`, deleted in `71ea1de`): 76 tests, ~5 s, Pester 3.4 as
  shipped with Windows PowerShell 5.1, run with `.\Tests\Run.ps1` (exit code = failures). The
  recovered `InfPatchIntegrity` suite passed unchanged; `PatchToolDiscovery` had stopped loading
  because it imported functions of the unpack route 1.0.5 removed - those four blocks are gone, and
  new ones cover the rename ambiguity, atomic and byte-faithful writes (BOM + LF, ANSI), the RM
  directive test, the template/donor merge, certificate identity (certificates built in memory, no
  store touched), catalog membership (`New-FileCatalog`), source verification and System32 paths.
  The integration suite gained a fixture shaped like a real release, so the donor merge, the
  stale-section gate, the shared-section clone, the RM-in-a-comment case and name collisions run
  end to end. Restoring them also caught a defect in the old fixture (a stock section referencing a
  missing `[Section001.CopyFiles]`), which the gate's new stock-section audit now reports.
- **`AGENTS.md`**: why each mechanism exists, for reviewers - human or model - before they propose
  removing one.

### Removed

- `signtool /f /p` signing, and the informational `signtool verify /pa` call.
- Deleting `.claude` folders from a copied package (a leftover of a development tool).

### Reviewed

- Security and correctness reviewed against the threat model in `AGENTS.md`. All 76 Pester tests pass.
  No mechanism flagged as a potential weakness is removable without breaking the design goal: the
  self-signed catalog must load under Test Signing with the certificate chained to `LocalMachine\Root`,
  source must be NVIDIA's, passwords never reach a command line, certificates are recognised by identity
  not by a name substring, and new certificates are explicitly not CAs.

### Verified

Every run below used the NVIDIA-signed `.exe`, passed the gate, signed `NV_DISP.CAT` and confirmed
every INF is a member of it:

| Release | Build | Entries | RM sections | Donor lines added | Shared sections cloned | Time |
|---|---|---|---|---|---|---|
| 616.92 Studio (`nv_dispsi.inf`, `nvamsi.inf`) | universal, 45 INFs | 61/61 | 1533/1533 in 43 INFs | 0 | 3 | ~55 min |
| 617.42 | pruned to 1 INF | 58/58 | 17/17 | 0 | 1 | ~2.5 min |
| 621.01 | pruned to 1 INF | 58/58 | 17/17 | 47 sections (`nv_ngx_builtins_copyfiles__01`) | 1 | ~2.5 min |
| 621.24 | pruned to 1 INF | 58/58 | 17/17 | 47 sections (`nv_ngx_builtins_copyfiles__01`) | 1 | 2.5 min |

`nv_ngx_builtins_copyfiles` first appears between 617.42 and 621.01, which is exactly the kind of
drift the captured templates could not follow.
- Not verified: an actual driver install on hardware. Nothing in this release changes what the
  patched driver does on a whitelisted GPU except the added `CopyFiles` lines, which match stock.

## [1.0.5] - 2026-10-23

### Added

- **The installer checkbox refuses the wrong certificate.** `Add-SetupCertOption.ps1` takes
  `-ExpectThumbprint`, defaulting to the certificate that actually signs the package's `.cat`
  files, and throws if the `.cer` it is about to bind differs. Left ticked, that checkbox trusts
  whatever it is handed into `Root` and `TrustedPublisher`, so a stale or hand-picked `.cer` used to
  buy machine-wide trust for a key with no connection to the package being installed.
- **Continued INF lines are reported rather than read past.** `Test-DriverPatch.ps1` warns with the
  count and line numbers when the sections this toolkit patches contain trailing-backslash
  continuations. Every matcher here reads one physical line at a time, so a device entry, a
  `[Strings]` definition or an `RM1457588` override split across two lines is invisible to the
  check that certifies it.
- **Shared primitives in `PatchToolDiscovery.ps1`.** `Get-InfSectionIndex` (where an inserted line
  lands inside a section), one `[section]` header pattern, `Test-InfLineContinuations`,
  `Get-InfDeviceLine` / `Test-InfDeviceIdMatch` extended to `[Strings]` and misc-section lookups,
  `Get-CerThumbprint -Path`, and `Get-DriverVersionTextFromPath` / `Get-PathVersionForSort`.
- **A reader and a writer that agree about the bytes of a package file.** `Get-InfTextFile` sniffs a
  file's BOM, decides UTF-8 or the machine's ANSI codepage by trial - strict UTF-8 first, with a
  warning naming the codepage it settled on - and records which line terminator the file uses and
  whether its last line is terminated at all. `Write-InfLines -State` and `Write-InfText -State`
  write it back with those same settings, and `Get-AnsiEncoding` is what the fallback reads its
  codepage from. Every step that rewrites a package file goes through them now - the whitelist
  patcher, the RM override, the optional-components step, the prune step, `Add-SetupCertOption.ps1`
  - and so do the verification gate's own two reads, so the gate certifies the bytes the patchers
  actually wrote instead of the bytes it assumed.
- **A device line whose name was never defined says so.** An INF with no `[Strings]` section still
  takes the device entry and still installs, but the `%token%` in its device name is never defined,
  so Device Manager shows the token itself. The patcher now warns once per INF instead of leaving
  that to be noticed in Device Manager.

### Changed

- The whitelist patcher, the RM override and the verification gate now share one section header
  pattern and one section-index walk instead of each carrying its own header regex, so they cannot
  disagree about where an inserted line goes or about where a section ends.
- **A device entry lands with the body it belongs to.** The whitelist patcher used a section's
  `EndIndex` as its insertion point, and `EndIndex` is an exclusive upper bound: the line went in
  after the block's blank tail, immediately before the next `[section]` header. That is still part
  of the section as far as the installer and `Inf2Cat` are concerned - no release breaks over it -
  but it is the line a person editing that INF reads as belonging to the section below, and a blank
  tail is precisely what every other writer here walks back over. Entries now go through
  `Get-InfSectionIndex`, the walk the RM override and the optional-components step already used, one
  insertion point per device block, applied last-block-first so the earlier indexes stay valid. The
  spliced `SectionExtraGPU*` family is captured while walking and appended after the entries,
  instead of being inserted into a buffer that the entry insertions are still shifting around.
- **A `whitelist.json` INF that resolves to nothing is an error, not a warning.** Its entries came
  out of the gate's `N/N` count while the run still reported `PASSED`, which is how a universal
  build that lost `nv_dispi.inf` to a rename nothing could resolve reached the signing step at
  `0/0`, with a stderr line as its only trace. A deliberate prune is unaffected: the pipeline
  records which whitelist INFs the prune step removed and passes them to every later step as
  `-PrunedInf`, and those stay the plain note they were. The README-drift entry under Fixed above
  records the warning as it then behaved; this is what replaced it.
- **Only the catalogs Inf2Cat actually rebuilt get signed.** `Sign-DriverPackage.ps1` compares the
  `.cat` files in the folder with what was there before the rebuild. What Inf2Cat wrote or rewrote
  is signed. A catalog whose INF is still in the folder is signed too, with a warning that Inf2Cat
  did not regenerate it and so did not confirm what it covers. A catalog with no INF of the same
  name left in the folder - what a pruned or reused package accumulates, because Inf2Cat writes
  catalogs and never deletes one - is named with its last write time and left unsigned: signing it
  would only dress the leftover up as current.
- **`New-DriverSigningCert.ps1` can no longer overwrite the certificate you trusted.** The `.cer`
  and the `.pfx` are both named after the certificate's thumbprint, and neither is rewritten if it
  already exists: the fixed name meant a second run re-pointed the public file away from the
  certificate you had actually trusted, and on the `.pfx` it replaced the private key behind every
  catalog already signed with the first one, silently. Minting a second valid certificate under a
  subject already in `Cert:\CurrentUser\My` also stops now, and says to sign with that one instead -
  two certificates with one subject are indistinguishable in every UI that shows them, and trusting
  one while signing with the other is a driver install Windows refuses for no visible reason.
  `-Force` overrides that. An expired namesake does not: minting the next certificate is the right
  answer when the old one aged out, so those are reported as clutter rather than treated as a
  conflict. The script warns when a `-Subject` matches none of the patterns the toolkit recognises a
  project certificate by, which is how a custom subject used to end up invisible to the next run and
  to the certificate cleanup alike. Legacy `DriverPatchSigning.cer` and `DriverPatchSigning.pfx`
  keep working as inputs; they are simply no longer written to.
- **The signing password no longer sits in the pipeline's own environment.** It was set as
  `$env:DRIVER_PATCH_PFX_PASSWORD` on the pipeline process to be inherited by the signing child,
  which means anything running as this user could read it for the whole run. It is now handed to the
  child through that child's environment block and removed from the pipeline's own, and the
  scripts downstream use the secure string they were passed.
- **The GUI pre-fills a `.pfx` name the toolkit actually writes.** Its fallback for a run that
  stopped because the key is not on this machine was the fixed `Certificates\DriverPatchSigning.pfx`
  - a name this toolkit stopped writing when the exports became thumbprint-named. It now takes the
  most recently written `DriverPatchSigning*.pfx` in that folder, which is the one that matches the
  certificate the failed run was looking for, and still finds a legacy fixed-name file when that is
  what is there.
- **`Find-SevenZip` looks for a NanaZip installed as an application too**, under `Program Files` and
  `Program Files (x86)`, not only the `7z.exe` alias the Store app registers in WindowsApps.
- **`-CheckPatchTools` and the GUI treat a 7z-compatible CLI as required.** A machine with no 7z
  CLI answers `TOOLS_MISSING`, the GUI stops the run before unpacking anything, and both print the
  guidance names the page that installs what is missing (`https://7-zip.org/` for 7-Zip, the Windows
  SDK download page for the two catalog tools) and keeps the `winget` line for whoever reads it in a
  terminal. The query does no recursive folder scanning any more, and the status line names the CLI a
  run will unpack with.
- **The refused-run dialog reads as a message now, and it can be copied out of.** The GUI composes
  its own text from the tool report instead of pasting the report in: what is missing is named in
  words ("a 7z-compatible CLI (7-Zip or NanaZip)"), the tools that *were* found are named without
  their 70-character paths - those paths are what used to wrap straight through the middle of a
  sentence - and the guidance is re-flowed into full-width paragraphs rather than copied one
  pipeline line at a time, which is what left it ragged and indented deeper with every line. Only a
  command or a download address keeps a line to itself, and a word longer than the width (a URL, a
  path) is never split. It is a window laid out like the MessageBox it replaced - error icon, the
  system message font, nothing in its title bar, buttons along the bottom right - with the message
  painted as plain labels (nothing selected, nothing to scroll, no line cut at the window edge) and
  one button more, which is something a MessageBox cannot have: it opens the download page of what is
  missing in the default browser - **Open the 7-Zip download page**, **Open the Windows SDK download
  page**, or **Open both download pages** when both are needed. Opening a page is your browser
  reaching the network, and it is a convenience, not a requirement - the patching itself still needs
  no network for this. The guidance was rewritten for that reader: it names the page to open, and the
  `winget` command stays in the console answer, where a terminal is already open.
- **Both SDK tools missing is described once.** Asking for `Inf2Cat.exe` and `signtool.exe` together
  used to print two blocks that each repeated the same download address and the same advice, which
  reads as two problems when there is one installer to fetch. One block now names the two SDK
  features that have to stay selected - which is the part a person actually gets wrong.

### Fixed

- **The shared section-index helper refused to run on a real INF.** It was declared with a
  `Mandatory [string[]]` parameter, and PowerShell will not bind an array whose elements include an
  empty string to one - and an INF body is full of blank lines (confirmed on PowerShell 5.1 and 7.6).
  All three writers would have thrown on the first blank line of any real package. The parameter is
  deliberately untyped now, and the patchers pass a `List[string]`.
- **A continued line was missed when the backslash was followed by spaces.** The continuation check
  tested whether the raw line ends with a backslash; INF tolerates spaces after it and `Get-Content
  ` keeps them, so the exact split the check exists to find went unreported. It now treats the
  backslash as the last non-blank character of the line.
- **The README drifted from the code it describes**, in a full read-through against the scripts
  rather than from a bug report. Six things, none of them a code fault but all of them able to send
  a reader or a bug report to the wrong place: the worked examples still showed `1.0.3` while the
  attributes and the committed binary say `1.0.4`; two step-number references were off by one each
  (the optional-components step is 5 of 9 in a default run, and the catalog rebuild is 7 of 9, not
  7 of 8); the pipeline's own comments on pruning quoted a 399 s catalog rebuild against the 385 s
  every measured table reports, so the comments were corrected to the measurement rather than the
  reverse; the verification gate was described as asserting that every `whitelist.json` INF is
  present, when a vanished INF is a warning that still lets the run pass at `0/0`; the 7z and SDK
  discovery lists omitted the `Program Files (x86)` roots both actually check; and the installer
  checkbox was called "opt-in" in one place and "ticked by default" in two others, which are not the
  same setting. The gate paragraph now states which checks are hard failures and which are warnings,
  and tells the reader to read the gate's `N/N` count rather than its colour.
- **The README overclaimed what its own version number identifies.** It said the number "cannot
  drift", but the number lives in the compiled GUI while everything it runs is read from `Scripts\`
  at start time, so a binary left in a tree whose scripts moved on stamps an older number over newer
  behaviour. The version section now says what a run is actually identified by - the version plus
  the revision of `Scripts\` beside the `.exe` - and the README says plainly that no end-to-end run
  is recorded against 1.0.4 or later, and that a run on real hardware is the only thing that closes
  that gap.
- **Two couplings that were nobody's to read about are now written down.** The GUI identifies a
  missing `.pfx` password by matching the literal phrase `none was supplied and prompting is
  disabled` in the child's output and only then offers the `Import-PfxCertificate` line that fixes it
  for good, so that phrase is an interface between `Chameleon-Patcher.cs` and the two scripts that
  raise it: reword it and the hint disappears while the run still fails for the same reason. And
  `Enable-OptionalComponents.ps1` only warns, then skips, when a whitelisted device line points at an
  install section that does not exist, where `Test-DriverPatch.ps1` treats the same condition as
  fatal - so the case still stops a run, just at the gate rather than at the step. Both are written
  up as they already behave; neither is a code change.
- **A package file that is not UTF-8 was rewritten as UTF-8.** Every writer here read an INF with
  `Get-Content` and wrote it back through a UTF-8 writer, so a BOM-less INF carrying a byte outside
  UTF-8 - a legacy codepage in a device description, and these INFs are old enough to carry one -
  came out different from what went in. On PowerShell 5.1 `Get-Content` decoded it in the ANSI
  codepage and the writer emitted UTF-8, doubling each such byte; on PowerShell 7 `Get-Content`
  decoded it as UTF-8 and the unreadable bytes arrived as U+FFFD, which the writer wrote out
  faithfully. Either way a signed package ended up containing text the stock package never had. The
  writers read through `Get-InfTextFile` now, which names the encoding it settled on and writes the
  file back in that encoding. This is verified against a synthetic file written in a legacy ANSI
  codepage, not against a real NVIDIA INF: no real package known to be non-UTF-8 has been available
  to test against.
- **Line endings were normalised on the way through a patch.** The shared writer joined every line
  with CRLF, so a package file whose lines end in LF alone came back with every one of its lines
  rewritten - a patch that was supposed to add two device lines produced a diff of the whole file,
  in a folder whose contents are about to be catalogued and signed. The reader records the
  terminator the file actually uses and the writer uses it, including whether the final line is
  terminated at all, so a file that went in LF-only comes out LF-only and a file with no final
  newline does not gain one. This is also how `package.nvi` and `setup.cfg` are read and written
  now, so editing a manifest no longer re-encodes the manifest.
- **A manifest rewritten by the prune step lost its BOM, and its rollback was not a rollback.**
  `Remove-ForeignOemInfs.ps1` read `package.nvi` as text, which drops the BOM it finds, and wrote it
  back as UTF-8 without one; the failure path then restored that text rather than the bytes it had
  found. A manifest that started with a BOM ended up without one on a successful run, and a run that
  failed verification put back a different file than it had changed. The manifest is read as text
  for the edit and rolled back from bytes now, so the undo restores the file instead of an
  approximation of it. `Enable-OptionalComponents.ps1`'s `setup.cfg` and `Add-SetupCertOption.ps1`'s
  manifest copy work the same way.
- **The prune step vouched for hardware the INF it kept cannot install.** Its safety net - the one
  that speaks up when an INF the toolkit patches is about to be pruned - compared device IDs only.
  A foreign-OEM INF whose device id matched this GPU but whose subsystem did not was reported as
  covered by `whitelist.json`, quoting an entry that does not describe this card, while the GPU
  actually present ended up with no INF that can match it. It answers for device *and* subsystem
  now, and names which of the two it found: an entry that covers this exact GPU but lives in no INF
  in this package is a note that the GPU will be supported once the package is patched, and an INF
  nothing in the whitelist covers is a warning naming the device and subsystem that are really
  there.
- **The files a pruned INF leaves behind are reported.** A pruned INF's catalog and filter files
  share its stem, and they stay in the folder with their manifest entries: nothing here can
  establish whether an INF that was kept references them, so deleting them is not something this
  toolkit can verify - but leaving them silently was equally unreported. The step now says plainly
  which companions were left, file and manifest entry both, and warns when the manifest names a
  companion that is not on disk.

### Removed

- **The alternative unpack route is gone, and with it everything that drove it.** Twelve helper
  functions in `PatchToolDiscovery.ps1` and `Unpack-DriverExe.ps1`, the `-SetupExePath` parameter of
  `Unpack-DriverExe.ps1`, the extra scan roots and the poll that counted files and bytes written
  while a package expanded into a folder the toolkit did not choose, the unreadable-root check, the
  version guard against a cached expansion, are all removed. A
  driver download is unpacked by a 7z-compatible CLI or not at all, and a missing CLI fails the
  preflight naming what has to be installed and where to get it. The names
  that were deleted are readable in the history of those two files.
- **The driver-version path helpers.** `Get-DriverVersionTextFromPath`, `Get-PathVersionForSort`
  and `Get-NormalizedDriverVersion` read a driver version out of a path, or compared two version
  texts as versions. Nothing in this toolkit reads a driver version out of a path any more, so no
  script here needed them, and a helper nothing calls is how a toolkit accumulates code nobody is
  willing to delete.

## [1.0.4] - 2026-10-12

### Added

- **`-CheckPatchTools` on the pipeline** prints `TOOLS_OK` / `TOOLS_MISSING` with each resolved
  tool path and the install command for anything missing, touching nothing on disk. The GUI asks
  this before starting a run, so the SDK/7-Zip rules live in the pipeline and are not duplicated
  in C# where they could drift.
- **The GUI refuses to start a run it cannot finish, and says what to install.** A missing
  `Inf2Cat` or `signtool` - the two dependencies with no substitute - now stops before anything
  is unpacked, with a dialog naming each tool and carrying its install command, and stating that
  nothing was changed. Previously that only surfaced in the log, after the run had begun, and the
  catalog rebuild is the step that takes tens of minutes.
- **`Get-MissingToolHelp`** turns a missing tool into install guidance inside the message that
  refuses the run, replacing a "not found under Windows Kits" with what to do about it. The SDK
  guidance names the two features that matter — **Windows Driver Kit** for `Inf2Cat.exe` and
  **Windows SDK Signing Tools** for `signtool.exe` — and links Microsoft's SDK download page;
  those feature names were read out of a real SDK install, not guessed. 7-Zip keeps a `winget`
  command.
- **Global crash handlers in the GUI.** `AppDomain.UnhandledException` and
  `Application.ThreadException` are hooked. An exception escaping an `async void` handler
  (`BtnStart_Click` is one) used to be rethrown on the Windows message loop and take the app down
  as a raw Win32 crash - no message, and the run's log ending mid-patch with no recorded reason.
  A crash now writes a `[crash]` line into the run log when one is open and shows one readable
  dialog. The log is this tool's primary diagnostic artifact, so a crash that leaves it silent was
  the worst available failure mode.
- **A documented release-verification record.** The README states, for each driver release the
  toolkit has been run against end to end, the toolkit version, the build type, the verification
  gate's own verdict and the outcome. It states what "verified" covers (pipeline completed, gate
  passed, catalog signed) and what it does not (installed and driven on real hardware), and says
  plainly that Blackwell is out of scope.

### Changed

- **The README no longer claims "on any driver version".** The patching is *built* for any
  release - no hardcoded section numbers, stem-based INF filename resolution - which is not the
  same as being verified on one, and the old wording let the two read as a single claim. The
  intro, the file table and the usage section now point at the verified-release matrix, and the
  usage section names `Patch verification PASSED - N/N whitelist entries in place` as the line to
  check on an unlisted release. That is the failure NVIDIA's INF renames used to produce: a
  package that unpacks, patches, signs and installs cleanly with no unlock in it at all.
- **The dependency list is now the minimum install, not a survey.** One section separates what
  Windows 11 already ships (PowerShell 5.1, .NET Framework 4.x, `certutil`, the PKI module,
  `Get-CimInstance`) from the one thing you install: the **Windows SDK**. The old text said
  "Windows SDK/WDK", which reads as a heavier install than is needed - a full Windows Driver Kit
  is not required. `Inf2Cat.exe` ships in the SDK's Windows Driver Kit feature and `signtool.exe`
  in Desktop Core Tools. 7-Zip moved from a requirement to an optional speed option.
- **PowerShell 7 is documented as a deliberate non-dependency.** The scripts use no PS 7-only
  syntax, PS 7 is an optional install rather than part of Windows, and the goal is the lowest bar
  for the end user, so requiring it would add an install for no benefit. `Invoke-NativeTool`
  already works around a PS 5.1 quirk (redirecting a native command's stderr under
  `$ErrorActionPreference = 'Stop'` wraps each line in a `NativeCommandError` and aborts the
  script even when the exe returned 0), and that workaround stays.

### Fixed

- **A missing SDK was reported one tool at a time, and only from the pipeline.**
  `Assert-PatchTools` resolved `Inf2Cat` and `signtool` through direct calls, so the first missing
  tool threw and the second was never reported - a machine with no SDK got one message, installed
  half of what it needed, and hit the next one later. Both are now resolved independently and
  reported together.
- **A 7z path passed explicitly could be silently replaced.** With `-SevenZipPath` naming a CLI
  that does not exist, the lookup would have quietly carried on with something else. Naming a CLI is
  a hard request: it now fails loudly with the path it could not find.

## [1.0.3] - 2026-10-07

### Fixed

- **A run could permanently destroy the signing key it should have reused.** The pipeline found
  its certificate only through the `.cer` files in `Certificates\`. With that folder deleted or
  emptied, it concluded there was no certificate, minted a new one, and the old-key cleanup then
  deleted the existing certificate from `Cert:\CurrentUser\My`. That key is non-exportable, so it
  was gone for good, while its trust entry stayed behind in `LocalMachine\Root`. When no `.cer`
  leads to a key, the store is now searched by subject (a valid code-signing certificate with a
  private key, preferring one already trusted in `Root`, then the latest expiry), and the
  missing `.cer` is re-exported. An explicit `-PfxPath` turns the search off.
- **Old signing keys were pruned before signing, and on runs that had just minted a
  replacement.** The cleanup now runs only after the catalog is signed, so a failed run never
  costs a key, and it is skipped on a run that minted a new certificate.
- **Closing the GUI mid-run did not stop the run.** The window said closing would abort the
  patch, but the hidden `powershell.exe` and the 7z / Inf2Cat / signtool processes it started
  kept running with nothing to report to. Closing now stops the whole process tree
  (`taskkill /T`), logs that it did, and ignores late output from the dying child. The 20 s
  pre-run queries also stop their full process tree when they time out.
- **A path ending in a backslash broke the GUI's command line.** A drive root such as `D:\` was
  quoted as `"D:\"`, which the Windows command-line rules read as an escaped quote, merging every
  following argument into one. Arguments are now quoted by those rules (trailing backslashes
  doubled), and a typed folder path loses a trailing separator.
- **`Sign-DriverPackage.ps1` run on its own could not find a certificate minted by 1.0.2.** Its
  default looked only for the legacy `DriverPatchSigning.cer`. It now uses the same candidate
  order and store search as the pipeline.
- **`Approve-DriverPatchCert.ps1` could trust a different certificate from the one the pipeline
  signs with.** It preferred the legacy `DriverPatchSigning.cer` over the thumbprint-named
  files, the opposite of the pipeline. It now uses the shared candidate order and picks the
  certificate whose key is on the machine; on a machine without the key, the first existing
  candidate.
- **The patcher, the prune step, the optional-components step and the verification gate each
  matched INF device lines by their own rule.** A stock line such as `...&SUBSYS_X&REV_A1`
  counted as the whitelist entry for the patcher, which then skipped it, but not for the gate,
  which then failed the run with a misleading "not correctly patched". A line with `&CC_...`
  counted for the patcher but not for pruning, so the INF serving the GPU through such a line
  could be pruned. All four now use one parser and one matching rule (`Get-InfDeviceLine` /
  `Test-InfDeviceIdMatch` in `PatchToolDiscovery.ps1`), which also ignores trailing `;`
  comments.
- **An entry present in only one `[NVIDIA_Devices...]` block was treated as present
  everywhere.** Each block serves a different OS target. The patcher now adds the line to every
  block that lacks it, reusing the section the other block uses, and the gate checks every block.
- **The installer checkbox trusted the certificate in `Root` only.** `Approve-DriverPatchCert.ps1`
  adds `Root` and `TrustedPublisher`; the checkbox now does the same, so installing through
  `setup.exe` does not stop at a "Would you like to install this device software?" prompt.
- **A failed prune could not be undone.** `Remove-ForeignOemInfs.ps1` deleted INFs before
  verifying the result, so a failure partway left them gone. They are now moved to a staging
  folder and deleted only after verification passes; a failure moves them back and restores the
  manifest. `Enable-OptionalComponents.ps1` likewise restores `setup.cfg` if its edit does not
  verify.
- **A pruned build warned about whitelist INFs it had just pruned on purpose.** On a machine
  carrying one mobile part, `-PruneForeignOemInfs` removes `nvami.inf` because its three entries all
  name a different mobile part,
  and then the whitelist step, the optional-components step and the verification gate each
  warned that the INF was missing and that "NVIDIA may have renamed or dropped" it. Three
  warnings on every pruned run teach you to ignore the one that matters. The pipeline now records
  which whitelist INFs the prune step removed and passes them on (`-PrunedInf`); those are
  reported as a note, while a whitelist INF missing for any other reason still warns. If every
  whitelist INF was pruned, the whitelist step now says there is nothing to unlock on this PC
  instead of suggesting the INFs were renamed.
- **The GUI's "Select .exe..." button had its top edge clipped.** The hint label above it had no
  explicit height, so it took the 23 px default, overlapped the top 2 px of the button and, being
  in front of it, hid that strip including the hover highlight. The label now has a fixed height,
  and the "Or select an unpacked folder..." button below no longer overlaps the bottom edge either.

### Changed

- **The GUI's signing-certificate fields are hidden unless asked for.** The normal case never
  needs them: the key is found in the certificate store, and a PC without one gets a new
  certificate, both without a password. The `.pfx` path and password now appear only after
  ticking "Sign with an existing certificate from a .pfx file", with one line each saying what
  the ticked and unticked states do; while it is unticked the fields are ignored, and unticking
  clears the password. Starting with the box ticked but the `.pfx` file or its password missing
  stops before the run and offers to fill them in or untick the box. When a run fails because a `.pfx`
  password is needed, the GUI opens the fields, pre-fills the project's default `.pfx` if there
  is one, and says what to enter. The window now lays itself out from the controls actually
  shown, so it shrinks and grows with the `.pfx` fields and the log panel.
- **The GUI no longer freezes while it checks the GPU and output folder before a run.** Both
  queries now run off the UI thread, with the inputs locked until the run starts or is
  abandoned.
- Documentation brought in line with the code: `Add-SetupCertOption.ps1`'s header described the
  checkbox as unticked by default, and several examples still named the legacy `.cer`.

## [1.0.2] - 2026-10-06

### Fixed

- **`Add-SetupCertOption.ps1`'s restore path always failed verification.** `$disposition` was
  assigned only in the branch that writes `setup.cfg` fresh, but the structural check after the
  commit compares the written disposition against that variable on BOTH paths. On the restore
  path (a previous run interrupted after the `setup.cfg` edit, component folder missing) the
  variable was `$null`, so the check always threw - and the rollback then deleted the folder the
  script had just restored, leaving the package in the same broken state with no way out. The
  variable is now defined before the branch, so the restore path verifies against the intended
  disposition.
- **The installer checkbox re-added the redundant `CA` trust entry.** `templates\GpuUnlockCert.nvi.template`
  still ran `certutil -addstore CA` in both its install and repair phases, even though the project
  deliberately stopped writing the `CA` store for self-signed certificates (see
  `Approve-DriverPatchCert.ps1` and the README) - so every package built with the default
  pipeline re-created the redundant second trusted-authority entry. The two `CA` phases are
  removed from the template; only the `Root` entry remains, and the component's description text
  no longer claims a "root/intermediate CA".
- **`Unpack-DriverExe.ps1` left a partial folder behind after a failed extraction.** The output
  folder was created before 7z ran, so an extraction that failed partway (corrupt archive, full
  disk) left a partial folder that made the next run die instantly on the "Output path already
  exists" guard. The extraction is now wrapped so a failure removes the partial folder before
  rethrowing, and a re-run starts clean.

### Changed

- **`New-DriverSigningCert.ps1` exports `DriverPatchSigning_<thumbprint>.cer`** instead of
  overwriting the fixed-name `DriverPatchSigning.cer` on every run. Each minted certificate now
  has its own unambiguous public file, and minting a new certificate no longer silently re-points
  the old file. The pipeline checks the thumbprint-named files (newest first) before the legacy
  fixed name, and `Approve-DriverPatchCert.ps1` falls back to the most recently minted one when
  the legacy name is absent - so existing `DriverPatchSigning.cer` files keep working unchanged.
- **`Add-ExtraGpuSupport.ps1`'s section-reuse check now sees past extra line qualifiers.** The
  pattern that looks for an already-whitelisted bare device id required the line to end right
  after `DEV`/`SUBSYS`, so a stock line carrying an extra qualifier (e.g. `&CC_030000`) was
  missed and a fresh section family was created from the template instead of reusing the
  existing one. The pattern now also accepts a following `&`, so the reuse optimization applies
  to those lines too.

## [1.0.1] - 2026-09-18

### Added

- **Automatic cleanup of old signing keys.** Every pipeline run now prunes the pile of old
  driver-patch signing certificates from `Cert:\CurrentUser\My`, keeping only the certificate that
  run signed with. This is the safe half of certificate cleanup: per-user, no elevation, and it
  withdraws no trust, so it cannot break an already-patched package. Pass `-KeepAllOldCerts` to
  opt out. The destructive half — withdrawing trust from the Root / CA / TrustedPublisher stores —
  remains opt-in via `Remove-DriverPatchCert.ps1`.

### Fixed

- **7z discovery in `Unpack-DriverExe.ps1` skipped NanaZip.** The unpack step carried its own
  simplified `Find-SevenZip` that did not check the NanaZip candidate, so a machine with only
  NanaZip installed passed the pipeline's preflight (which does check NanaZip) but then failed at
  extraction, after the run had already started. The unpack step now reuses the shared
  `Find-SevenZip` from `PatchToolDiscovery.ps1` via dot-source, so preflight and extraction always
  agree on which 7z CLI to use.
- **INF patches silently flipped the file's BOM state.** `Set-Content -Encoding UTF8` always writes
  a UTF-8 BOM, but NVIDIA's stock INFs are BOM-less UTF-8, so a patch that rewrote an INF added a
  BOM the stock file did not have - an unnecessary encoding diff in a signed package. The patching
  scripts now rewrite INFs through a shared `Write-InfLines` helper (in `PatchToolDiscovery.ps1`)
  that detects the file's original BOM state and matches it. `Add-ExtraGpuSupport.ps1`,
  `Add-RmCapabilityOverride.ps1` and `Enable-OptionalComponents.ps1` all use it now.
- **GUI status label rendered over the buttons.** The status label was positioned at
  `ClientSize.Height - 25`, which put it on top of the "Show details" / "Open log folder" buttons
  the moment a run finished, its text rendering over them. It now sits at a fixed position in a
  dedicated status row below the buttons, and the window heights were adjusted to make room.
- **GUI could hang when the child filled the stderr buffer.** The GUI read only stdout and never
  drained stderr. In a redirected, non-interactive context the pipeline's `Write-Host` banners land
  on stderr, so a child that filled the stderr buffer would block on write and never exit, hanging
  the GUI with no reason. The GUI now drains both streams concurrently and waits for the 20 s
  timeout before consuming them, so the bound is real rather than checked after the fact.
- **Signing password lingered in the box after a run.** The password field is now cleared once a
  run finishes, so a signing password is not left sitting on screen. Retyping it for a retry is the
  price of not keeping it visible.

## [1.0.0] - 2026-09-11

First public release. Everything below describes the state of the toolkit at that point rather
than a change against a previous published version.

### Added

- **`Chameleon-Patcher.exe`** - a WinForms GUI over the whole pipeline, compiled by the .NET
  Framework's built-in `csc.exe`. No SDK, no package restore and no internet access needed.
- **`Scripts\Invoke-DriverPatchPipeline.ps1`** - one command from a downloaded driver `.exe` to a
  patched, signed package: unpack, patch, verify, sign, add the installer checkbox.
- **PCI device/subsystem whitelist patching** (`Add-ExtraGpuSupport.ps1`) driven by
  `whitelist.json`, with no hardcoded INF section numbers, so it survives NVIDIA renumbering
  sections between releases.
- **RM capability override** (`Add-RmCapabilityOverride.ps1`) - adds `RM1457588` to every
  `nv_miscBase_addreg__*` section, fixing VRAM misreporting and broken compute on unlocked GPUs.
  This is a second, separate unlock from the PCI ID whitelist.
- **A verification gate** (`Test-DriverPatch.ps1`) that runs before signing and refuses to
  continue if the patches did not actually apply, so a silently-unpatched package can never be
  signed and shipped as finished.
- **Passwordless signing** from the certificate store, keeping the signing key non-exportable in
  `Cert:\CurrentUser\My` so no `.pfx` password ever reaches a command line.
- **`-PruneForeignOemInfs`** - drops OEM display INFs that cannot match the building machine,
  taking a run from roughly 57 minutes to about 2.
- **Optional-component enabling** (`Enable-OptionalComponents.ps1`) so PhysX and the NVIDIA App
  are offered for unlocked GPUs, and the NVIDIA App can be unticked.
- **Certificate lifecycle scripts** for creating, trusting and later removing patch certificates.
- **Per-run logging** to `Logs\patch-YYYYMMDD-HHMMSS.log`, flushed per line so a log survives a
  crash or a kill, and carrying the tool version, real Windows build and full child command line.
- **Version metadata** in the executable's Win32 version resource, its window title bar and every
  log header, all read from one set of assembly attributes.
- **`Source\`** - the GUI's commented source and `Build.ps1`, which rebuilds the `.exe` into the
  project root and prints the version resource it produced.

### Fixed

- **INF filename resolution across driver releases.** NVIDIA renames display INFs between builds,
  and in two different ways: 616.86 appends a letter (`nv_dispi.inf` becomes `nv_dispig.inf`)
  while 616.92 Studio replaces the trailing one (`nv_dispsi.inf`). Resolution now tries an exact
  match, then `<stem>*.inf`, then `<stem minus its last character>*.inf`, reporting which file
  stood in. Previously a rename made the whitelist step silently patch nothing while the rest of
  the pipeline reported success, producing a correctly signed package with no GPU unlock at all.
- **Pruning could delete every display INF.** The "never prune to nothing" guard resolved its
  fallback set through the same renaming-aware lookup, so on 616.92 the fallback itself matched
  nothing, the keep set stayed empty, and all 45 display INFs were deleted - leaving a 3.6 GB
  package containing no INF and reporting `Manifest and disk agree: 0 INF(s) each` on the way
  out. The guard now re-asserts after the fallback and refuses to prune instead.

## Reference notes

Material that used to live in the README, moved here in 1.0.6 and brought up to date with it. The
release entries above say what changed; these notes say how things work and why.

### Running the steps by hand

`cd Scripts`, then in this order - the gate has to come after every step that edits INFs, and
signing last, because `Add-RmCapabilityOverride.ps1` and `Enable-OptionalComponents.ps1` change
files that are hashed into the catalog:

```powershell
.\Unpack-DriverExe.ps1            -ExePath "621.24-....exe" -OutputPath "621.24_Patched"
.\Add-ExtraGpuSupport.ps1         -DisplayDriverPath "621.24_Patched\Display.Driver"
.\Add-RmCapabilityOverride.ps1    -DisplayDriverPath "621.24_Patched\Display.Driver"
.\Enable-OptionalComponents.ps1   -PackageRoot "621.24_Patched"
.\Test-DriverPatch.ps1            -DisplayDriverPath "621.24_Patched\Display.Driver"   # -ReportOnly to look without failing
.\New-DriverSigningCert.ps1
.\Sign-DriverPackage.ps1          -DisplayDriverPath "621.24_Patched\Display.Driver"
.\Add-SetupCertOption.ps1         -PackageRoot "621.24_Patched" -CerPath "..\Certificates\DriverPatchSigning_<thumbprint>.cer"
```

The standalone scripts do not verify the source; `Invoke-DriverPatchPipeline.ps1` does.

### Coverage

`whitelist.json` carries 61 entries covering 51 PCI device IDs: 35 under `SUBSYS_000010DE`, 3
`SUBSYS_44494D50`, 3 `SUBSYS_00000000`, 16 with no subsystem (any subsystem of that device), and 4
specific OEM subsystems (MSI, ASUS, Lenovo). Blackwell (RTX 50) is out of scope: the one entry,
`DEV_2D00` under a null subsystem, is unlikely to match real hardware. End-to-end runs: 616.86,
616.92 Studio, 617.14, 617.42, 621.01, 621.24. A release nobody has run is unverified; on one, watch
the gate's `N/N` line and any "this release has no X.inf" note.

### INF renames

`whitelist.json` is keyed by INF file name, and NVIDIA renames them per build: 616.86 desktop-notebook
appends `g` (`nv_dispig.inf`, `nvamig.inf`), 616.92 Studio replaces the last letter with `si`
(`nv_dispsi.inf`, `nvamsi.inf`), 581.94 uses the ordinary names. `Resolve-WhitelistInf` resolves a key
in three tiers - exact name, `<stem>*.inf`, `<stem minus its last character>*.inf` (core of at least
four characters) - and reports every substitution. Since 1.0.6 a widened tier that matches more than
one file is an error rather than a guess. A rename beyond a shared core makes the patcher throw with
"whitelist.json needs updating".

### The verification gate

`Test-DriverPatch.ps1` runs between patching and signing and asserts, per INF named in the
whitelist (exact or renamed): at least one `[NVIDIA_Devices*]` block; every entry's DEV/SUBSYS in
every block (a `...&REV_A1` line counts only for that revision; trailing comments ignored); each
device line's install section exists; every `%token%` is defined in `[Strings]`; the references of
spliced `SectionExtraGPU*` families and of stock sections whitelisted lines point at resolve; no
spliced family lacks a job its closest stock section does; every `nv_miscBase_addreg__NN` section
writes `RM1457588`. A whitelist INF missing for any reason other than `-PrunedInf` is an error.
`CopyINF`/`Include` targets outside `Display.Driver` (`nvppc.inf`, `nvpcf.inf`) are informational.

Known limit: every matcher reads one physical line at a time. Trailing-backslash continuations
inside the patched sections are reported with their line numbers as a warning, not folded.

### Build for this PC only (`-PruneForeignOemInfs`)

`Inf2Cat` re-validates the whole folder per INF and its cost is superlinear in INF count, unaffected
by the `/os` list (measured on a 2.71 GB `Display.Driver`: 1 INF 79.7 s, 2 INFs 128.1 s, 4 INFs
147.4 s, 8 INFs 583.8 s). All INFs declare `CatalogFile = NV_DISP.CAT`, so the build cannot be split.
Measured on 616.86: unpruned ~57 min (catalog ~3000 s), pruned to 2 INFs 7.6 min, to 1 INF 2.2 min.
Trimming whitelist entries makes no difference.

An INF survives the prune if it can match a GPU present (exact DEV+SUBSYS, a bare DEV line, or a line
with extra qualifiers, which is kept to be safe), if it is a whitelist INF with an entry naming
present hardware, or if `-KeepInf` names it. Multi-GPU machines keep the union; the HD Audio function
is ignored. Safety rules:

- Preflight refuses a pruned build when no GPU here is one the whitelist unlocks
  (`-AllowUnsupportedGpu` overrides; an unreadable GPU only warns).
- Pruning to zero INFs throws, whatever emptied the keep set.
- Pruned INFs move to a staging folder and the `.nvi` manifest is edited as text; any failure before
  the manifest/disk cross-check moves them back and restores the manifest bytes. Afterwards the
  deletion is final.
- Kept INFs are scanned for `Include=` / `Needs=` / `CopyINF=` naming a pruned INF (literal names,
  one physical line at a time, `Display.Driver` only).
- Companions of a pruned INF (its own `.cat`) stay on disk and in the manifest; no INF declares
  them, so the signing step leaves them unsigned.

### PhysX and the NVIDIA App

`setup.cfg` offers "PhysX System Software" and the NVIDIA App only when the device's INF install
section carries `NVSupportPhysx = 1` / `NVSupportGFExperienceUDA = 1` (the constraints are
`level="silent"`, so a missing flag hides the row without a message). In stock 616.64's main INF,
55 of 105 install sections carry the PhysX flag and 28 the App flag. `Enable-OptionalComponents.ps1`
sets both on the sections the whitelisted devices use (cloning a section NVIDIA's own devices share)
and makes `Display.NvApp` user-selectable. It never deletes the `setup.cfg` constraints, which would
force the components on for every GPU. Not confirmed through a real install.

### Why VRAM / compute needs RM1457588

Symptom without it: the driver installs on a whitelisted GPU, but VRAM is misreported and
CUDA/NVENC/OptiX do not work. The driver performs a second, Resource-Manager-level hardware check
beyond the INF whitelist. In stock 595.79, `nvmsoai.inf` (MSI OEM) carries
`HKR,,RM1457588,%REG_DWORD%,1` in both its `nv_miscBase_addreg__NN` sections, and the key name also
appears in `nvlddmkm.sys` and the `gsp_*.bin` images. That also explains the old "install the
hand-patched driver first" workaround: a driver update does not clear per-device values the new INF
does not mention. The override is added to every misc section of every INF rather than to the ones
the whitelisted sections reference - resolving that per release was judged more fragile, and the
key has had no observed effect on hardware that passes the check anyway. Narrowing it needs a
hardware test that has not been done.

### Signing identity

`signtool /sha1 <thumbprint>` signs from `Cert:\CurrentUser\My`, where `New-SelfSignedCertificate`
leaves the key, so the machine that minted the certificate never needs a password. Resolution order:
`-CertThumbprint`; the `.cer` files in `Certificates\` (`DriverPatchSigning_<thumbprint>.cer` newest
first, then the legacy `DriverPatchSigning.cer`) whose key is in the store and unexpired; a store
search by subject (project certificate with key and time left, one trusted in `LocalMachine\Root`
first, then the latest expiry - this stops a deleted `Certificates\` folder from causing a new key
and the cleanup of the old one); then a `.pfx` (imported) or a newly minted certificate.
`Approve-DriverPatchCert.ps1` uses only the `.cer` list, deliberately: a target PC has the `.cer`
and no key. `Add-SetupCertOption.ps1` binds the embedded `.cer` to the certificate that actually
signed `NV_DISP.CAT` and throws on a mismatch. To check a package by hand:

```powershell
Get-AuthenticodeSignature "<pkg>\Display.Driver\NV_DISP.CAT" | Select-Object -ExpandProperty SignerCertificate | Select-Object Thumbprint, Subject
```

Timestamping is best-effort; an un-timestamped signature stops validating when the certificate
expires (3 years from minting by default).

`New-DriverSigningCert.ps1` names the `.cer`/`.pfx` after the thumbprint and never overwrites
either; it refuses to mint a second *valid* certificate under a subject already in the store
(`-Force` overrides; an expired namesake does not block). The default subject is
`CN=Chameleon Project - Customised driver for Nvidia GPU`; a subject cannot be changed afterwards.
The subject patterns the toolkit recognises (`*Chameleon*`, `*Driver Patch*`, `*FrankenDriver*`)
must only ever be extended, or older certificates become invisible to resolution and cleanup.

### Certificate cleanup

After a successful signing run the pipeline removes other project certificates from
`Cert:\CurrentUser\My`, keeping the one it signed with (`-KeepAllOldCerts` opts out; skipped when
the run minted a new certificate or signed with an imported `.pfx`). This withdraws no trust.
Withdrawing trust is `Remove-DriverPatchCert.ps1`'s job: read-only by default; `-Thumbprint`,
or `-AllPatchCerts -KeepThumbprint`; `-Scope CurrentUser|LocalMachine|Both`; `-IncludePrivateKeys`
also removes cert+key pairs from `My` (irreversible for a non-exportable key, and under `Both` that
includes `LocalMachine\My`). `CurrentUser` trust stores are a merged view - an entry inherited from
`LocalMachine` cannot be deleted there; the script says so and prints the elevated command. There is
deliberately no `CA` store entry (a self-signed certificate is its own root); any found is removed.

### Installing and checking catalogs

`pnputil` and `setup.exe` pick catalogs by what the INFs declare. To see what is signed:

```powershell
Get-ChildItem "<name>_Patched\Display.Driver" -Filter *.cat | ForEach-Object {
    $s = Get-AuthenticodeSignature $_.FullName
    "{0,-24} {1,-10} {2}" -f $_.Name, $s.Status, $(if ($s.SignerCertificate) { $s.SignerCertificate.Thumbprint } else { "(unsigned)" })
}
```

The declared `NV_DISP.CAT` should show your thumbprint; leftovers of pruned INFs keep NVIDIA's
(now invalid) signature and are not used. The installer's cert row adds the certificate to `Root`
and `TrustedPublisher` before `Display.Driver` installs (`disposition="default"`, ticked;
`-Unchecked` starts it unticked); the row's rendering is confirmed, a full ticked install is not.
Alternative to Test Signing: Shift+Restart > Troubleshoot > Startup Settings > Disable driver
signature enforcement, for one boot.

### The GUI

`Chameleon-Patcher.exe` (WinForms, .NET Framework 4.x) runs the pipeline as a child
`powershell.exe -NonInteractive` and follows its `=== N/M: ... ===` banners. Before a run it asks the
pipeline: `-CheckSource` (and offers `-SkipSourceVerification` for an untrusted source),
`-CheckLocalGpuSupport` for a pruned build (offering the portable build instead), `-ShowOutputPath`,
and `-CheckPatchTools` (refusing with download buttons when a tool is missing). A `.pfx` password
travels in the child's environment (`DRIVER_PATCH_PFX_PASSWORD`), which the pipeline reads and
removes before anything else; it is never on a command line or in a log. The GUI recognises the
`.pfx` failure by the phrase `none was supplied and prompting is disabled` - keep that wording in
`Invoke-DriverPatchPipeline.ps1` and `Sign-DriverPackage.ps1`. Closing mid-run asks, then kills the
whole child tree (`taskkill /T`) and records it; the output folder is left incomplete.

Logs: `Logs\patch-YYYYMMDD-HHMMSS.log` beside the `.exe` (fallbacks: `%LOCALAPPDATA%`, `%TEMP%`),
flushed per line, with tool version, Windows build, elevation, inputs, the child command line, every
output line with elapsed time, exit code and duration; the 20 newest are kept. A terminal run is not
logged: `... *> patch.log`.

### Version policy

`AssemblyVersion` stays at `x.y.0.0`; `AssemblyFileVersion` / `AssemblyInformationalVersion` carry
the release. The scripts are read from `Scripts\` at run time, so a run is identified by the `.exe`
version plus the revision of `Scripts\` beside it - commit the rebuilt `.exe` with the scripts.
`Build.ps1` writes to the project root on purpose (the app finds `Scripts\` relative to itself) and
embeds `Assets\Chameleon.ico`.

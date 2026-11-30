# Signing and trust

How the patched catalog is signed, how the certificate becomes trusted, and how to take that trust away again. Part of the [Chameleon Patcher](../README.md) documentation.

## Signing

### One-time key (the default since 1.3.0)

Each run mints its own certificate, signs the catalog with it and **deletes the private key** as soon
as `signtool` has finished - certificate and key container both (`Remove-Item -DeleteKey`), and again
in the pipeline's `finally` block if the run fails between minting and signing. The certificate is
minted only after the catalog has been rebuilt, so the key exists for the few seconds of signing,
not for the minutes to an hour `Inf2Cat` takes; the log line that reports the deletion says how long
it was. What is left is the
public `.cer`: in `Certificates\` as `DriverPatchSigning_<thumbprint>.cer`, and inside the package for
the installer's certificate row.

The reason is what a trusted certificate means. Once it is in `LocalMachine\Root`, anything signed
with its key is accepted by this machine. Up to 1.2.1 that key stayed in `Cert:\CurrentUser\My` for as
long as the certificate was trusted - non-exportable, but usable by any code running as you. A key
that no longer exists cannot sign anything, so a one-time certificate vouches for exactly one thing:
the catalog of the package it came with.

What it costs:

- **Every package has its own certificate and needs its own trust step.** The installer's
  *Chameleon GPU cert.* box does it as part of the install; `Approve-DriverPatchCert.ps1` with no
  arguments takes the newest `.cer` in `Certificates\`, which is the last run's.
- **Trust entries would accumulate**, one per package installed, so trusting a certificate
  **replaces the older project certificates** - see
  [Replacing older certificates](#replacing-older-certificates). A one-time subject carries
  the time it was minted - `CN=Chameleon Project - Customised driver for Nvidia GPU (one-time key
  20261130-133322)` - so entries can be told apart.
- A one-time run never uses or deletes an older kept key; it lists any it finds.

`-KeepSigningKey` selects the old behaviour: one key, kept in the store, reused on every run, trusted
once. Naming a key with `-CertThumbprint` or `-PfxPath` implies it. Everything from here to
[The certificate itself](#the-certificate-itself) describes that kept-key mode.

### Kept key (`-KeepSigningKey`)

Signing always runs `signtool sign /sha1 <thumbprint> /fd SHA256 nv_disp.cat` against a key in
`Cert:\CurrentUser\My` - in both modes. `New-SelfSignedCertificate` puts the private key there, not only in an exported
`.pfx`, so on the machine that minted the certificate there is **no password to type and no `.pfx` to
unlock** - on the first run and on every later driver release. That is the only route, and there is a
security reason for it, not only convenience: `signtool` cannot read a `.pfx` password from stdin, so
the `/f` + `/p` form would have to put it on a child process's command line, where any process listing
can read it. That route no longer exists; signing from the store means no password is on any command
line.

The certificate is resolved in this order:

1. `-CertThumbprint`, if you passed one.
2. The **public** `.cer` files in `Certificates\` - `DriverPatchSigning_<thumbprint>.cer` newest
   first, then the legacy fixed name - taking the first whose private key is in your store and has not
   expired. Reading a `.cer` needs no password.
3. A search of `Cert:\CurrentUser\My` for a project signing certificate with a private key and time left
   on it, preferring one already trusted in `LocalMachine\Root`, then the one expiring last. The missing
   `.cer` is re-exported. This is what stops a deleted `Certificates\` folder from costing you the key:
   without it the run would mint a new certificate, and the cleanup of old keys would delete the
   existing one - which cannot be recovered, because the key is non-exportable.
4. Only then a `.pfx` (with its password) or a newly minted certificate.

A certificate counts as a **project certificate** only if it is self-signed, has a Code Signing EKU, is
not a CA, and carries a project subject (`Test-ProjectSigningCertificate`). Passing `-PfxPath` skips
step 3, since you have said which key to use.

**On a machine that has only the `.pfx`**, the pipeline imports it once (`Import-SigningPfx`, key
non-exportable) and signs from the store from then on. You can do the same by hand:

```powershell
Import-PfxCertificate -FilePath "Certificates\DriverPatchSigning_<thumbprint>.pfx" -CertStoreLocation Cert:\CurrentUser\My
```

Exports are named after the certificate, so a folder can hold several `.pfx` files; the newest is what
the GUI offers when a run stops for lack of a key. A run that signed with an imported `.pfx` skips the
old-key cleanup, so a foreign key can never cost this PC its own key.

To check which certificate signed a package:

```powershell
Get-AuthenticodeSignature "<pkg>\Display.Driver\nv_disp.cat" | Select-Object -ExpandProperty SignerCertificate | Select-Object Thumbprint, Subject
```

`Add-SetupCertOption.ps1` enforces the match: its `-ExpectThumbprint` defaults to the certificate that
actually signed the package's `nv_disp*.cat`, and it throws on a mismatch.

**Timestamping is best-effort.** A timestamp is attempted first; an unreachable timestamp server
leaves the catalog signed with a warning instead of failing the run, and `-SkipTimestamp` skips the
attempt entirely (RFC 3161 over `http://` is normal - the response is itself signed). An un-timestamped
signature only loses validity past the signing certificate's own expiry, counted from when you **minted**
it. For a 3-year certificate that is rarely a concern; it
becomes one when an older kept key is reused for a later release, or when `-ValidityYears` was raised.

**Catalogs are paired by `CatalogFile=`.** All display INFs declare `NV_DISP.CAT`; file names do not
carry the pairing. Only declared catalogs are signed, and after signing every INF must be a member of
its declared catalog. Catalogs of pruned OEM INFs stay on disk with NVIDIA's (now invalid) signature;
nothing declares them.

### The certificate itself

`New-DriverSigningCert.ps1` mints a **non-exportable** key (unless `-Exportable`), with a critical
Basic Constraints `CA=false`, Code Signing EKU only, and 3-year validity, so a certificate sitting in
`Root` cannot vouch for other certificates. It never overwrites a certificate you already trusted: the
`.cer` and `.pfx` are named after the thumbprint and neither is rewritten if it exists. Minting a second
**valid** certificate under a subject already in the store is refused - two certificates under one
subject are indistinguishable in every UI that shows them, and trusting one while signing with the
other gives a driver install Windows refuses for no visible reason - and the message names the
thumbprint to use instead, with `-Force` if a second one is really wanted. An expired namesake does not
block. A `-Subject` outside the patterns this toolkit uses to recognise a project certificate gets a
warning, because that certificate is invisible to the next run's resolution and to the cleanup alike.

The name Windows shows for the key is its subject, set at creation:

```
CN=Chameleon Project - Customised driver for Nvidia GPU
```

It appears in the certificate manager, in `signtool` output, and as the publisher on the
"Would you like to install this device software?" prompt. `-Subject` overrides it. A subject **cannot
be edited afterwards** - it is bound into the signed structure - so a new name means a new
certificate, with a new thumbprint, no trust yet (run `Approve-DriverPatchCert.ps1` again), and no
`.pfx` backup unless you pass `-Exportable`; packages signed earlier keep the old certificate and work
only while it stays trusted. Renaming is worth doing when you are minting anyway, and rarely worth
doing on its own. If you do rename, the subject patterns of `Remove-DriverPatchCert.ps1`
(`-SubjectPattern`, which already cover the current name plus two legacy names) must only ever
**grow**: **add** to that list, do not replace it, or a renamed certificate becomes invisible to the
tool meant to clean it up and quietly accumulates as an untracked trusted root.

## Trusting the certificate

Signing alone is not enough: Plug and Play accepts a driver package only if its catalog's signature
chains to a root this machine trusts, and a self-signed certificate is its own root. There is no
"driver-only" trust store and `pnputil` does not establish
trust, so adding the certificate to `Root` is the cost of the goal, not a flaw to avoid - what this
toolkit does is keep that trust narrow, explicit and removable. The pipeline itself **never** adds
trust.

**Test Signing mode is not needed, and Secure Boot can stay on.** Versions up to 1.2.1 said the
opposite, reasoning that Windows loads a kernel driver only when its signature chains to a
Microsoft-anchored certificate unless the machine is in Test Signing mode. That rule is about the
driver **binary**, and the patch does not touch the binaries: `nvlddmkm.sys` keeps NVIDIA's embedded
signature, which is what the kernel checks when it loads the file. Only the catalog is self-signed,
and the catalog is what Plug and Play checks at install time, against the ordinary trust stores.
Measured on 2026-11-30 (Windows 11 26200, Secure Boot on, Test Signing off, memory integrity
running): a patched 621.40 package installed and its `nvlddmkm.sys` loaded on an RTX A2000m. If you
turned Test Signing on for an earlier version, `bcdedit /set testsigning off` and a reboot put the
machine back. The exception is a source whose binaries were themselves modified (taken with
`-SkipSourceVerification`): such a file has no valid signature of its own.

Three ways to trust the certificate:

**1. `Scripts\Approve-DriverPatchCert.ps1`** (recommended), from an elevated prompt, separately from
the installer:

```powershell
.\Scripts\Approve-DriverPatchCert.ps1
```

It prints what it is about to trust and asks for confirmation before running `certutil`. It refuses
anything that is not a self-signed, code-signing, non-CA project certificate, and notes it if Test
Signing is on, since nothing here needs it (read from the registry, so it does not depend
on the display language the way matching `bcdedit`'s output did). Prefer this path: you watch it happen, and it is the one verified end to end. With no `-CerPath`
it takes the `.cer` whose private key is on this machine, or the newest `.cer` in `Certificates\` when
no key is here - the normal case with a one-time key, and on a target PC that has only the copied `.cer`. It does not check that the `.cer`
actually signed your package, so pass the file you minted - `Add-SetupCertOption.ps1` is the stricter
route, refusing a `.cer` whose thumbprint did not sign the package.

**2. Manually**, if you want the raw commands:

```powershell
certutil -addstore Root             "Certificates\DriverPatchSigning_<thumbprint>.cer"
certutil -addstore TrustedPublisher "Certificates\DriverPatchSigning_<thumbprint>.cer"
```

`Root` is what makes a self-signed signature chain at all and is the only one strictly required.
`TrustedPublisher` stops the "Would you like to install this device software?" prompt. There is
deliberately **no `CA` entry**: a self-signed certificate is its own root, so there is no intermediate
to chain through, and `Remove-DriverPatchCert.ps1` removes any `CA` entry it finds for a patch
certificate.

**3. The installer checkbox** - *observed through one full install, see below*. `Custom Installation Options` in
`setup.exe` shows a **"Chameleon GPU cert."** row alongside the Graphics/Audio Driver, **ticked by
default**. Left ticked, `setup.exe` runs `certutil -addstore` itself, elevated, before installing the
driver, into the same two stores as option 1; unticked, nothing about your trust settings changes.
What has been confirmed is that the row renders with the intended title, description and disposition
(`disposition="default"`, so it starts ticked and stays user-selectable; `-Unchecked` starts it
unticked). The checked-through-a-full-install case was observed once (621.40, 2026-11-30): `certutil` ran in the
installer's elevated context, the certificate ended up in both stores and the older project
certificates were removed. That is one install on one machine, so option 1 remains the route you
watch happen. The row has no uninstall phase - trust outlives the driver.
Check the result with `certutil -store Root <thumbprint>`.

Both stores are `LocalMachine` stores. The same entries also show up under `CurrentUser\Root` and
`CurrentUser\TrustedPublisher`, because Windows presents those as a merged view of the machine
stores - it is not a second copy, and nothing writes one.

### Replacing older certificates

Both `Approve-DriverPatchCert.ps1` and the installer checkbox, after adding the new certificate,
**remove the older project certificates** from `Root` and `TrustedPublisher`, so the machine carries
one project root at a time instead of one per package. Only certificates that pass the project
identity check are removed (self-signed, Code Signing EKU, not a CA, project subject) - never the
one being trusted, and nothing at all if that one cannot be read.

- `Approve-DriverPatchCert.ps1` looks at the stores when it runs and lists what it will remove
  inside the same confirmation as the addition.
- The installer checkbox cannot decide at install time without running a script from an unsigned
  manifest, so the list is fixed **when the package is built** and written into
  `GpuUnlockCert\GpuUnlockCert.nvi` as plain `certutil -delstore <store> <thumbprint>` steps - open
  the file to see exactly what goes. The run prints the list. It comes from two places: the trust
  stores of the PC the package is built on, and the `DriverPatchSigning*.cer` files in
  `Certificates\`, where every run leaves its package's public certificate.
- **A universal package installed on another PC** therefore removes the certificates of the
  packages the same patcher built earlier - that is what the `Certificates\` folder contributes;
  the build PC's own stores say nothing about the other machine. A thumbprint that is not there is
  skipped silently. What it cannot reach: certificates of packages built by another copy of the
  patcher, or built before `Certificates\` was emptied. For packages that travel, the cleanup row
  below (`-RemoveCertAfterInstall`) sidesteps the whole question.

What it costs: a package signed with a removed certificate no longer validates, so it cannot be
installed again until its certificate is trusted again - that includes rolling the driver back to
an older patched package still in the driver store. `-KeepOlderTrustedCerts` (on the pipeline,
`Add-SetupCertOption.ps1` and `Approve-DriverPatchCert.ps1`) leaves the older certificates alone.

### Removing the certificate again after the install (opt-in)

`-RemoveCertAfterInstall` on the pipeline (`-RemoveAfterInstall` on `Add-SetupCertOption.ps1`) adds a
second row to the installer, **"Chameleon cert. cleanup"**. It runs after the graphics driver and
removes the package's own certificate from `Root` and `TrustedPublisher` again, so the machine ends
up with no project root at all. The certificate is needed while Windows imports the package; after
that the driver loads on NVIDIA's signatures.

Off by default, because of what is and is not known:

- Measured (one PC, Windows 11 26200, 621.40): with the certificate gone, the staged package kept
  working through a device reinstall from the driver store and a reboot.
- Not measured: a Windows feature update, which migrates drivers and may verify them again. If the
  driver were dropped there, the fix is to install the package again.
- Installing the same package again (`setup.exe`, `pnputil`) needs the certificate again - leave
  the *Chameleon GPU cert.* row ticked and it is added and removed in the same install.

Untick the cleanup row and the certificate stays, as without the switch.
`Approve-DriverPatchCert.ps1` has no equivalent, since it installs nothing; after installing by hand,
`.\Scripts\Remove-DriverPatchCert.ps1 -Thumbprint <thumbprint>` does the same.

## Cleaning up trusted certificates

With a one-time key there is no key to clean up: it is deleted in the run that made it, and that run
leaves older kept keys alone. With a kept key (`-KeepSigningKey`), after the catalog is signed the
pipeline prunes old signing **keys** from `Cert:\CurrentUser\My`,
keeping only the one that run signed with (`-KeepAllOldCerts` opts out). That is the safe half:
per-user, no elevation, withdraws no trust, so it cannot break an already-patched package. It does not
run if signing failed, it is skipped on a run that had to mint a new certificate, and it is skipped on
a run that used an imported `.pfx` - keys are never deleted in the same run that replaced them.

Withdrawing **trust** is the destructive half, and it is yours to decide. Every trusted entry is a
self-signed authority your machine will accept code from until you take it
back out, and a trust entry outlives the key it belongs to - with one-time keys that is the normal
state of every entry. Trusting a new certificate already replaces the older ones (above); this is
for removing the last one, or one that route did not reach. Inventory first - the bare run is
read-only:

```powershell
.\Scripts\Remove-DriverPatchCert.ps1                                   # list: expiry, stores
.\Scripts\Remove-DriverPatchCert.ps1 -Thumbprint <tp>                  # remove one, by name
.\Scripts\Remove-DriverPatchCert.ps1 -AllPatchCerts -KeepThumbprint <the one you use>
```

Removing trust means catalogs that key signed stop validating, so a patched package signed with it can
no longer be installed (an already-installed driver keeps running). Work out which key signed which
package first, with the `Get-AuthenticodeSignature` line in [Signing](#signing).

Notes on what gets selected:

- Subject patterns (`*Chameleon*`, `*Driver Patch*`, `*FrankenDriver*`) only find **candidates**. Every
  automatic or bulk action (`-AllPatchCerts`, the pipeline's own cleanup) additionally requires the
  identity check - self-signed, Code Signing EKU, not a CA - so a third-party certificate that merely
  contains one of those words is neither deleted nor trusted.
- `-Thumbprint` bypasses the identity check on purpose: naming a thumbprint is the explicit request.
- A `CurrentUser` trust store is a **merged view**: entries inherited from the matching `LocalMachine`
  store cannot be deleted through the user view - access-denied even when elevated - and the script
  detects that, skips those entries, and prints the elevated `-Scope LocalMachine -Thumbprint ...`
  command to finish the job.
- `-IncludePrivateKeys` also drops leftover cert+key pairs, and under the default `-Scope Both` that
  includes `LocalMachine\My` - broader than the per-user cleanup its help text describes, so inventory
  first, and note that removing a non-exportable key is irreversible.

# Helpers shared by the test suites. Dot-sourced by each *.Tests.ps1; not a suite itself
# (Invoke-Pester only picks up *.Tests.ps1).

function New-ScratchDir {
    param([string]$Hint = 'scratch')
    $root = Join-Path ([System.IO.Path]::GetTempPath()) 'chameleon-patcher-tests'
    $dir = Join-Path $root ($Hint + '-' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Remove-ScratchDir {
    param([string]$Path)
    if ($Path -and (Test-Path -LiteralPath $Path)) { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue }
}

# A certificate built in memory with CertificateRequest - nothing touches a certificate store.
# By default it is what the toolkit mints: self-signed, Code Signing EKU, Basic Constraints CA=false.
function New-TestCert {
    param([string]$Subject = 'CN=Chameleon Project - Test', [switch]$NoEku, [switch]$Ca, $Issuer)
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    $req = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest($Subject, $rsa,
        [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    if (-not $NoEku) {
        $oids = New-Object System.Security.Cryptography.OidCollection
        [void]$oids.Add((New-Object System.Security.Cryptography.Oid '1.3.6.1.5.5.7.3.3'))
        $req.CertificateExtensions.Add((New-Object System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension($oids, $false)))
    }
    $req.CertificateExtensions.Add((New-Object System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension([bool]$Ca, $false, 0, $true)))
    if ($Issuer) {
        $serial = [byte[]](1, 2, 3, 4)
        # Inside the issuer's own validity, not a fresh "now +/- 1 day": Create() refuses a
        # notAfter later than the issuer's, and a second ticking over between the issuer's
        # creation and this call made exactly that happen on a CI runner (1.2.1).
        return $req.Create($Issuer, $Issuer.NotBefore, $Issuer.NotAfter, $serial)
    }
    return $req.CreateSelfSigned((Get-Date).AddDays(-1), (Get-Date).AddDays(1))
}

# Writes a test certificate's public half as a .cer file and returns its thumbprint.
function New-TestCerFile {
    param([Parameter(Mandatory = $true)][string]$Path, [string]$Subject = 'CN=Chameleon Project - Test', [switch]$NoEku)
    $c = New-TestCert -Subject $Subject -NoEku:$NoEku
    [System.IO.File]::WriteAllBytes($Path, $c.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
    return $c.Thumbprint
}

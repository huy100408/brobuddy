# BroBuddy installer for Windows 10/11 (64-bit). Installs the built release, not source.
# Usage, in PowerShell:  irm https://huy100408.github.io/jarvis-install/install.ps1 | iex
# Older builds are refused unless $env:BROBUDDY_ALLOW_DOWNGRADE is set. A failure ends with an error
# (exit code 1 for powershell -File/-Command), never a quiet success.
# Windows PowerShell 5.1 compatible; keep this file ASCII only.
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $site = 'https://huy100408.github.io/jarvis-install'
    $pythonUrl = 'https://www.python.org/ftp/python/3.12.10/python-3.12.10-amd64.exe'

    function Find-BroBuddyPython {
        $found = @()
        $launcher = Get-Command py.exe -ErrorAction SilentlyContinue
        if ($launcher) {
            try {
                $path = & $launcher.Source -3.12 -c "import sys; print(sys.executable)"
                if ($LASTEXITCODE -eq 0 -and $path) { $found += "$path".Trim() }
            } catch { }
        }
        $found += (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe')
        $found += (Join-Path $env:ProgramFiles 'Python312\python.exe')
        foreach ($candidate in $found) {
            if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
        }
        return $null
    }

    # BEGIN update-verify (identical in install.ps1 and scripts/jarvis.ps1; scripts/tests checks it)
    # Release manifests are signed (RSA-3072, SHA-256) by scripts/build_release.py. Nothing
    # inside a manifest (hash, file name) is trusted before Test-ManifestSignature passes.
    $UpdatePublicKey = @'
-----BEGIN PUBLIC KEY-----
MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAvgIvLaWJXZ9Mz8HhRE9j
lZRbNWOP48MCgjdD7LwlSgAO4kT9K5fGwML1LYcPnC+TPXtzEygcHeDuqDnD3MT2
sZtgMS+5m7KlZV2b2kJw84xJylSnzsFqaXmzbvXgRo4+xSwd+9QFw+srgfh9qDj1
NYNj4i6Mu/l+2jjgEjq3pjD5b7dsiH7ERuYXuIjzwaopBS8x/U17BeDvaj5VeIVI
NQ9unCaC26upDllCzzQET91T22g799QcQ88kSO4beDNMAF74Jt/b1WqhHjyROYc9
n1HO95xBPr8FyZ8o+evETp5A+yDNXjstsOstHzTgvR46QRl8wEMlE+Xs1f3K+NiZ
yogcL5W0kIArkgcUIg37K9J9q3X8YJeGX2oWWM/JQeUYF6FlVUfutjDftpqBZ3oa
FCuajkVKGIbj4d8/IVMY8wNNdiopef0MiJJNbN36Bp9OsCoiqE6Cl6lA3Yw4jKjF
8nQzyG05e9uCL6ITpqsrwEGQAmaLAEHQugqesulBJ8ZlAgMBAAE=
-----END PUBLIC KEY-----
'@
    function Read-DerLength([byte[]]$Der, [ref]$Pos) {
        $n = [int]$Der[$Pos.Value]
        $Pos.Value++
        if ($n -ge 128) {
            $count = $n -band 127
            $n = 0
            for ($k = 0; $k -lt $count; $k++) { $n = ($n * 256) + [int]$Der[$Pos.Value]; $Pos.Value++ }
        }
        return $n
    }
    function Read-DerInteger([byte[]]$Der, [ref]$Pos) {
        $Pos.Value++   # INTEGER tag
        $total = Read-DerLength $Der $Pos
        $start = $Pos.Value
        $len = $total
        if ($Der[$start] -eq 0) { $start++; $len-- }
        $value = New-Object byte[] $len
        [Array]::Copy($Der, $start, $value, 0, $len)
        $Pos.Value = $Pos.Value + $total
        return ,$value
    }
    function ConvertFrom-PublicKeyPem([string]$Pem) {
        $b64 = (($Pem -split "`r?`n") | Where-Object { $_ -and $_ -notlike '-----*' }) -join ''
        $der = [Convert]::FromBase64String($b64)
        $p = 0
        # SubjectPublicKeyInfo: SEQUENCE { SEQUENCE algorithm, BIT STRING { SEQUENCE { INTEGER n, INTEGER e } } }
        $p++; [void](Read-DerLength $der ([ref]$p))
        $p++; $skip = Read-DerLength $der ([ref]$p); $p += $skip
        $p++; [void](Read-DerLength $der ([ref]$p)); $p++
        $p++; [void](Read-DerLength $der ([ref]$p))
        $rsaKey = New-Object Security.Cryptography.RSAParameters
        $rsaKey.Modulus = Read-DerInteger $der ([ref]$p)
        $rsaKey.Exponent = Read-DerInteger $der ([ref]$p)
        return $rsaKey
    }
    function Test-ManifestSignature([byte[]]$Data, [byte[]]$Signature) {
        try {
            $rsa = [Security.Cryptography.RSA]::Create()
            $rsa.ImportParameters((ConvertFrom-PublicKeyPem $UpdatePublicKey))
            $ok = $rsa.VerifyData($Data, $Signature, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
            $rsa.Dispose()
            return [bool]$ok
        } catch { return $false }
    }
    # Download <name> and <name>.sig, verify, then parse the JSON. Throws when unsigned or invalid.
    function Get-SignedManifest([string]$SiteUrl, [string]$Name) {
        $client = New-Object Net.WebClient
        try {
            $client.Headers.Add('Cache-Control', 'no-cache')
            $stamp = [DateTime]::UtcNow.Ticks
            $data = $client.DownloadData("$SiteUrl/${Name}?t=$stamp")
            try { $sig = $client.DownloadData("$SiteUrl/${Name}.sig?t=$stamp") } catch { throw 'The release has no signature. Refusing to use it.' }
        } finally { $client.Dispose() }
        if (-not (Test-ManifestSignature $data $sig)) { throw 'The release signature is invalid. Refusing to use it.' }
        return ([Text.Encoding]::UTF8.GetString($data) | ConvertFrom-Json)
    }
    # 2026.12.12.1030-abcd1234-win -> 202612121030 ($null when not a release version)
    function Get-VersionStamp([string]$Version) {
        if ($Version -match '^(\d{4})\.(\d{2})\.(\d{2})\.(\d{4})') { return [int64]($Matches[1] + $Matches[2] + $Matches[3] + $Matches[4]) }
        return $null
    }
    # True when the offered build is older than the installed one.
    function Test-Downgrade([string]$Installed, [string]$Offered) {
        $have = Get-VersionStamp $Installed
        $want = Get-VersionStamp $Offered
        return (($null -ne $have) -and ($null -ne $want) -and ($want -lt $have))
    }
    # END update-verify

    $temp = Join-Path ([IO.Path]::GetTempPath()) ('brobuddy-' + [Guid]::NewGuid().ToString('N'))
    try {
        if (-not [Environment]::Is64BitOperatingSystem) { throw 'BroBuddy needs 64-bit Windows 10 or 11.' }
        if ([Environment]::OSVersion.Version.Major -lt 10) { throw 'BroBuddy needs Windows 10 or 11.' }
        New-Item -ItemType Directory -Force -Path $temp | Out-Null

        if (-not (Find-BroBuddyPython)) {
            Write-Host 'Downloading Python 3.12...'
            $setup = Join-Path $temp 'python-3.12-setup.exe'
            Invoke-WebRequest -UseBasicParsing -Uri $pythonUrl -OutFile $setup
            $signature = Get-AuthenticodeSignature -LiteralPath $setup
            if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notlike '*Python Software Foundation*') {
                throw 'The Python download failed its signature check. Nothing was installed.'
            }
            Write-Host 'Installing Python 3.12 for this user (no administrator rights needed)...'
            $run = Start-Process -FilePath $setup -Wait -PassThru -ArgumentList '/quiet', 'InstallAllUsers=0', 'PrependPath=0', 'Include_test=0', 'Include_doc=0', 'Include_launcher=0', 'Shortcuts=0'
            if ($run.ExitCode -ne 0 -or -not (Find-BroBuddyPython)) {
                throw "Python 3.12 could not be installed (code $($run.ExitCode)). Install it from python.org, then run this installer again."
            }
        }

        Write-Host 'Downloading BroBuddy...'
        # The manifest is signed; verify it before trusting any hash or file name in it.
        $latest = Get-SignedManifest $site 'latest-windows.json'
        if ($null -eq (Get-VersionStamp "$($latest.version)")) { throw 'The release has an unreadable version. Nothing was installed.' }
        $installedFile = Join-Path $env:LOCALAPPDATA 'Jarvis\VERSION'
        if ((Test-Path -LiteralPath $installedFile) -and -not $env:BROBUDDY_ALLOW_DOWNGRADE) {
            $installed = ([IO.File]::ReadAllText($installedFile)).Trim()
            if (Test-Downgrade $installed "$($latest.version)") {
                throw "Refusing to install an older release ($installed -> $($latest.version)). Set BROBUDDY_ALLOW_DOWNGRADE=1 to force it."
            }
        }
        $zip = Join-Path $temp 'brobuddy.zip'
        Invoke-WebRequest -UseBasicParsing -Uri "$site/$($latest.file)" -OutFile $zip
        $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower()
        if ($hash -ne "$($latest.sha256)".ToLower()) { throw 'Download check failed (hash mismatch). Nothing was installed.' }
        Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $temp 'pkg') -Force

        # The release's top folder and launcher keep their pre-rename names (see scripts/build_release.py).
        $package = Join-Path $temp 'pkg\Jarvis'
        & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass `
            -File (Join-Path $package 'scripts\jarvis.ps1') install-package $package
        if ($LASTEXITCODE -ne 0) { throw 'The installation did not finish. Read the message above, then run this installer again.' }
    } catch {
        # Re-raise (not just print): powershell -File/-Command then exits 1 and the NSIS setup can see it.
        Write-Error -Message $_.Exception.Message -ErrorAction Stop
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

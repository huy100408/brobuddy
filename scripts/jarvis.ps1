# BroBuddy launcher for Windows 10/11. Windows PowerShell 5.1 compatible; keep this file ASCII only.
# Usage: brobuddy {launch|stop|status|update [--force] [--allow-downgrade]|rollback|uninstall [-Yes] [-KeepData]|install-package <folder>}
# The file keeps its pre-rename name (jarvis.ps1), and installs keep the LOCALAPPDATA\Jarvis
# folder: existing installs, their `jarvis` command and the old updater run it by these paths.
param([string]$Command = 'launch', [string]$Arg = '')
$Rest = @($args)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Site = 'https://huy100408.github.io/jarvis-install'
$Dest = Join-Path $env:LOCALAPPDATA 'Jarvis'
$LogDir = Join-Path $env:LOCALAPPDATA 'Jarvis-logs'
$TokenFile = Join-Path $env:USERPROFILE '.brobuddy\server_token'
# Token location before the rename; copied once so paired devices keep working.
$LegacyTokenFile = Join-Path $env:USERPROFILE '.jarvis\server_token'
$Port = 20129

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

function Find-Python312 {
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

function Test-Python312([string]$Python) {
    if (-not (Test-Path -LiteralPath $Python)) { return $false }
    try {
        & $Python -c "import sys; sys.exit(0 if sys.version_info[:2] == (3, 12) else 1)"
        return ($LASTEXITCODE -eq 0)
    } catch { return $false }
}

function Get-ServerProcesses {
    Get-CimInstance Win32_Process -Filter "Name = 'python.exe'" |
        Where-Object { $_.CommandLine -and ($_.CommandLine -like '*brobuddy_server*' -or $_.CommandLine -like '*jarvis_server*') }
}

function Get-BridgeProcesses {
    # The token bridge was removed; this only stops one left running by an older install.
    Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine -like '*jarvis-bridge*' -and $_.CommandLine -like '*cli.js*' }
}

function Stop-BroBuddy {
    foreach ($proc in @(@(Get-ServerProcesses) + @(Get-BridgeProcesses))) {
        Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
    }
}

function Test-DevCopy {
    return (Test-Path -LiteralPath (Join-Path $Dest '.brobuddy-dev')) -or (Test-Path -LiteralPath (Join-Path $Dest '.jarvis-dev'))
}

function Test-Port([int]$Number) {
    $client = New-Object Net.Sockets.TcpClient
    try { $client.Connect('127.0.0.1', $Number); return $true } catch { return $false } finally { $client.Close() }
}

function Test-Server { return (Test-Port $Port) }

function Initialize-Token {
    # A fresh random token per computer, written before the server first starts.
    $current = ''
    if (-not (Test-Path -LiteralPath $TokenFile) -and (Test-Path -LiteralPath $LegacyTokenFile)) {
        New-Item -ItemType Directory -Force -Path (Split-Path $TokenFile) | Out-Null
        Copy-Item -LiteralPath $LegacyTokenFile -Destination $TokenFile
    }
    if (Test-Path -LiteralPath $TokenFile) { $current = ([IO.File]::ReadAllText($TokenFile)).Trim() }
    if ($current.Length -ge 32) { return }
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $rng.Dispose()
    $token = -join ($bytes | ForEach-Object { $_.ToString('x2') })
    New-Item -ItemType Directory -Force -Path (Split-Path $TokenFile) | Out-Null
    [IO.File]::WriteAllText($TokenFile, $token)
}

function Show-Problem([string]$Message) {
    Write-Host $Message -ForegroundColor Red
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show($Message, 'BroBuddy')
    } catch { }
}

function Start-Server {
    $python = Join-Path $Dest '.venv312\Scripts\python.exe'
    if (-not (Test-Path -LiteralPath $python)) { throw "BroBuddy is not installed correctly. Run the installer again." }
    Initialize-Token
    New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
    $env:PYTHONUTF8 = '1'
    $env:PYTHONPATH = (Join-Path $Dest 'brobuddy-core\src') + ';' + (Join-Path $Dest 'brobuddy-server\src')
    Start-Process -FilePath $python -WorkingDirectory $Dest -WindowStyle Hidden `
        -ArgumentList '-m', 'brobuddy_server', 'serve', '--port', "$Port" `
        -RedirectStandardOutput (Join-Path $LogDir 'server.log') `
        -RedirectStandardError (Join-Path $LogDir 'server.err.log')
}

function Open-Hud {
    $token = ([IO.File]::ReadAllText($TokenFile)).Trim()
    # The token rides in the URL fragment, which the browser never sends to any server.
    $url = "http://127.0.0.1:$Port/hud#token=$token"
    $browsers = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe'),
        (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe')
    )
    foreach ($browser in $browsers) {
        if ($browser -and (Test-Path -LiteralPath $browser)) {
            Start-Process -FilePath $browser -ArgumentList "--app=$url", '--window-size=1040,800'
            return
        }
    }
    Start-Process $url
}

function Start-BroBuddy {
    if (-not (Test-Server)) {
        Start-Server
        $ready = $false
        for ($i = 0; $i -lt 90; $i++) {
            Start-Sleep -Seconds 1
            if (Test-Server) { $ready = $true; break }
        }
        if (-not $ready) {
            Show-Problem "BroBuddy did not start. Details are in $LogDir\server.err.log"
            exit 1
        }
    }
    Open-Hud
}

function New-Shortcut([string]$Folder) {
    if (-not $Folder -or -not (Test-Path -LiteralPath $Folder)) { return }
    # The shortcut was named Jarvis before the rename; replace it.
    Remove-Item -LiteralPath (Join-Path $Folder 'Jarvis.lnk') -Force -ErrorAction SilentlyContinue
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut((Join-Path $Folder 'BroBuddy.lnk'))
    $link.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $link.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $Dest 'scripts\jarvis.ps1') + '" launch'
    $link.WorkingDirectory = $Dest
    $link.IconLocation = Join-Path $Dest 'BroBuddy.ico'
    $link.WindowStyle = 7
    $link.Description = 'BroBuddy'
    $link.Save()
}

function Install-Package([string]$Source) {
    if (-not $Source -or -not (Test-Path -LiteralPath (Join-Path $Source 'VERSION'))) {
        throw "Not a BroBuddy release folder: $Source"
    }
    if (Test-DevCopy) {
        throw "This is a development copy ($Dest). Not replacing it."
    }
    $python312 = Find-Python312
    if (-not $python312 -or -not (Test-Python312 $python312)) {
        throw "BroBuddy needs Python 3.12. Nothing was changed. Run the installer again."
    }

    # Stop the running copy, then swap folders. The previous install stays in $Dest.previous
    # (with its Python environment, so `brobuddy rollback` works) until the next update.
    Stop-BroBuddy
    Start-Sleep -Seconds 1
    $previous = "$Dest.previous"
    if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Recurse -Force }
    $hadPrevious = Test-Path -LiteralPath $Dest
    if ($hadPrevious) { Move-Item -LiteralPath $Dest -Destination $previous }
    try {
        Copy-Item -LiteralPath $Source -Destination $Dest -Recurse -Force

        $venv = Join-Path $Dest '.venv312'
        $venvPython = Join-Path $venv 'Scripts\python.exe'
        $oldVenv = Join-Path $previous '.venv312'
        if (Test-Python312 (Join-Path $oldVenv 'Scripts\python.exe')) {
            Copy-Item -LiteralPath $oldVenv -Destination $venv -Recurse -Force
        } else {
            Write-Host 'Creating the Python environment...'
            & $python312 -m venv $venv
            if ($LASTEXITCODE -ne 0) { throw 'Could not create the Python environment.' }
        }
        Write-Host 'Installing Python packages (a few minutes the first time)...'
        & $venvPython -m pip install --quiet --disable-pip-version-check --upgrade pip
        $lock = Join-Path $Dest 'requirements.lock'
        if (Test-Path -LiteralPath $lock) {
            & $venvPython -m pip install --quiet --disable-pip-version-check --require-hashes -r $lock
        } else {
            Write-Host 'WARNING: this release has no requirements.lock; installing unpinned dependencies.' -ForegroundColor Yellow
            & $venvPython -m pip install --quiet --disable-pip-version-check -r (Join-Path $Dest 'requirements.txt')
        }
        if ($LASTEXITCODE -ne 0) { throw 'Installing Python packages failed. Check the internet connection and run the installer again.' }
    } catch {
        $failure = $_.Exception.Message
        Write-Host 'The install failed; restoring the previous BroBuddy...' -ForegroundColor Red
        if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Recurse -Force -ErrorAction SilentlyContinue }
        if ($hadPrevious -and (Test-Path -LiteralPath $previous)) { Move-Item -LiteralPath $previous -Destination $Dest }
        throw $failure
    }

    Initialize-Token

    # "brobuddy" command, plus the "jarvis" alias: this folder is on every user's PATH on Windows 10 and 11.
    $apps = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    if (Test-Path -LiteralPath $apps) {
        Copy-Item -LiteralPath (Join-Path $Dest 'scripts\brobuddy.cmd') -Destination (Join-Path $apps 'brobuddy.cmd') -Force
        Copy-Item -LiteralPath (Join-Path $Dest 'scripts\jarvis.cmd') -Destination (Join-Path $apps 'jarvis.cmd') -Force
    }
    New-Shortcut ([Environment]::GetFolderPath('Programs'))
    New-Shortcut ([Environment]::GetFolderPath('Desktop'))

    $version = ([IO.File]::ReadAllText((Join-Path $Dest 'VERSION'))).Trim()
    Write-Host "BroBuddy $version is installed. Opening it now..." -ForegroundColor Green
    Write-Host 'Next time, open BroBuddy from the Start Menu or the desktop shortcut.'
    Start-BroBuddy
}

function Update-BroBuddy([bool]$Force, [bool]$AllowDowngrade) {
    if (Test-DevCopy) {
        throw "This is a development copy ($Dest). Not replacing it."
    }
    # The manifest must carry a valid signature before any hash or file name in it is trusted.
    $latest = Get-SignedManifest $Site 'latest-windows.json'
    if ($null -eq (Get-VersionStamp "$($latest.version)")) { throw 'The release has an unreadable version. Refusing to use it.' }
    $local = 'none'
    $versionFile = Join-Path $Dest 'VERSION'
    if (Test-Path -LiteralPath $versionFile) { $local = ([IO.File]::ReadAllText($versionFile)).Trim() }
    if ($local -eq $latest.version -and -not $Force) {
        Write-Host "BroBuddy is already up to date ($local)."
        return
    }
    if ((Test-Downgrade $local "$($latest.version)") -and -not $AllowDowngrade) {
        throw "Refusing to install an older release ($local -> $($latest.version)). Use --allow-downgrade to force it."
    }
    Write-Host "Updating BroBuddy $local -> $($latest.version)..."
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('brobuddy-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $temp | Out-Null
    try {
        $zip = Join-Path $temp 'brobuddy.zip'
        Invoke-WebRequest -UseBasicParsing -Uri "$Site/$($latest.file)" -OutFile $zip
        $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower()
        if ($hash -ne "$($latest.sha256)".ToLower()) { throw 'Download check failed (hash mismatch). Keeping the current version.' }
        Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $temp 'pkg') -Force
        # The new release installs itself, so new install steps always run. Its top folder
        # stays Jarvis so older launchers can update too (see scripts/build_release.py).
        $package = Join-Path $temp 'pkg\Jarvis'
        & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass `
            -File (Join-Path $package 'scripts\jarvis.ps1') install-package $package
        if ($LASTEXITCODE -ne 0) { throw 'The update did not finish.' }
    } finally {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Restore-Previous {
    # Swap the previous install (kept in $Dest.previous) back in. Run it again to go forward.
    $previous = "$Dest.previous"
    if (-not (Test-Path -LiteralPath (Join-Path $previous '.venv312\Scripts\python.exe'))) {
        throw 'There is no previous install to roll back to.'
    }
    if (Test-DevCopy) { throw "This is a development copy ($Dest). Not replacing it." }
    Stop-BroBuddy
    Start-Sleep -Seconds 1
    $swap = "$Dest.swap"
    if (Test-Path -LiteralPath $swap) { Remove-Item -LiteralPath $swap -Recurse -Force }
    Move-Item -LiteralPath $Dest -Destination $swap
    Move-Item -LiteralPath $previous -Destination $Dest
    Move-Item -LiteralPath $swap -Destination $previous
    Write-Host ('BroBuddy ' + ([IO.File]::ReadAllText((Join-Path $Dest 'VERSION'))).Trim() + ' restored. Opening it now...')
    Start-BroBuddy
}

function Uninstall-BroBuddy([string[]]$Options) {
    # Run a copy from TEMP: the uninstaller deletes this script's folder.
    $copy = Join-Path ([IO.Path]::GetTempPath()) ('brobuddy-uninstall-' + [Guid]::NewGuid().ToString('N') + '.ps1')
    $packaged = Join-Path $Dest 'uninstall.ps1'
    if (Test-Path -LiteralPath $packaged) { Copy-Item -LiteralPath $packaged -Destination $copy }
    else { Invoke-WebRequest -UseBasicParsing -Uri "$Site/uninstall.ps1" -OutFile $copy }
    Set-Location -LiteralPath $env:TEMP
    try { & $copy @Options } finally { Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue }
}

try {
    switch ($Command) {
        'launch' { Start-BroBuddy }
        'stop' { Stop-BroBuddy; Write-Host 'BroBuddy stopped.' }
        'status' {
            $versionFile = Join-Path $Dest 'VERSION'
            if (Test-Path -LiteralPath $versionFile) { Write-Host ('Version: ' + ([IO.File]::ReadAllText($versionFile)).Trim()) }
            if (Test-Server) { Write-Host 'BroBuddy is running.' } else { Write-Host 'BroBuddy is not running.' }
        }
        'update' {
            $flags = @($Arg) + $Rest
            Update-BroBuddy ($flags -contains '--force') ($flags -contains '--allow-downgrade')
        }
        'rollback' { Restore-Previous }
        'install-package' { Install-Package $Arg }
        'uninstall' { Uninstall-BroBuddy (@($Arg) + $Rest) }
        default { Write-Host 'Usage: brobuddy {launch|stop|status|update [--force] [--allow-downgrade]|rollback|uninstall [-Yes] [-KeepData]}'; exit 1 }
    }
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

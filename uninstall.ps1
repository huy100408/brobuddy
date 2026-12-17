# Remove BroBuddy from this Windows PC completely.
# In PowerShell:  irm https://huy100408.github.io/jarvis-install/uninstall.ps1 | iex
# With options:   & ([scriptblock]::Create((irm https://huy100408.github.io/jarvis-install/uninstall.ps1))) -Yes -KeepData
# Or:             brobuddy uninstall [-Yes] [-KeepData] [-DryRun]
#   -KeepData  keep settings and saved credentials (a reinstall picks them up)
#   -DryRun    only list what would be removed
# Python 3.12 is left installed: other apps may use it.
# Windows PowerShell 5.1 compatible; keep this file ASCII only.
# No 'exit' here: under irm | iex it would close the user's PowerShell window.
& {
    $ErrorActionPreference = 'Stop'
    $flags = @($args | Where-Object { "$_" -ne '' } | ForEach-Object { "$_".ToLower() -replace '^--', '-' -replace '^-keep-data$', '-keepdata' -replace '^-dry-run$', '-dryrun' -replace '^-y$', '-yes' })
    $yes = $flags -contains '-yes'
    $keep = $flags -contains '-keepdata'
    $dry = $flags -contains '-dryrun'
    foreach ($f in $flags) {
        if (@('-yes', '-keepdata', '-dryrun') -notcontains $f) { Write-Host "Unknown option: $f (use -Yes, -KeepData, -DryRun)"; return }
    }

    # Install folder, registry key and launcher keep their pre-rename names (live installs use them).
    $dest = Join-Path $env:LOCALAPPDATA 'Jarvis'
    $uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Jarvis'
    if ((Test-Path -LiteralPath (Join-Path $dest '.jarvis-dev')) -or (Test-Path -LiteralPath (Join-Path $dest '.brobuddy-dev'))) {
        Write-Host "$dest is a development copy. Not removing anything."
        return
    }

    $program = @()
    # Only folders that are BroBuddy installs (a VERSION file), never a same-named folder.
    foreach ($d in @($dest, "$dest.previous")) {
        if (Test-Path -LiteralPath (Join-Path $d 'VERSION')) { $program += $d }
    }
    $program += (Join-Path $env:LOCALAPPDATA 'Jarvis-logs')
    $program += (Join-Path $env:LOCALAPPDATA 'JarvisInstaller')
    foreach ($folder in @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'))) {
        if ($folder) { $program += (Join-Path $folder 'BroBuddy.lnk'); $program += (Join-Path $folder 'Jarvis.lnk') }
    }
    foreach ($name in @('brobuddy.cmd', 'jarvis.cmd')) {
        $shim = Join-Path $env:LOCALAPPDATA ('Microsoft\WindowsApps\' + $name)
        if ((Test-Path -LiteralPath $shim) -and ((Get-Content -LiteralPath $shim -Raw) -match 'jarvis\.ps1')) { $program += $shim }
    }

    $profileDir = $env:USERPROFILE
    # Retired account database: removed even with -KeepData (nothing reads it any more).
    foreach ($d in @('.brobuddy', '.jarvis')) { $program += (Join-Path (Join-Path $profileDir $d) 'accounts.db') }
    $data = @(
        (Join-Path $profileDir '.brobuddy'),
        (Join-Path $profileDir 'Library\Application Support\BroBuddy'),
        (Join-Path $profileDir '.config\brobuddy'),
        (Join-Path $profileDir '.jarvis'),
        (Join-Path $profileDir 'Library\Application Support\JARVIS'),
        (Join-Path $profileDir '.config\jarvis')
    )
    # Saved credentials (Windows Credential Manager) written by BroBuddy (service names keep the com.jarvis prefix).
    $credentials = @()
    foreach ($line in @(cmdkey /list 2>$null)) {
        # Match on the value, not the label: cmdkey labels are translated.
        # Includes items older versions wrote (account sign-in, token bridge).
        if ($line -match '(?:^|\s)(\S*(?:com\.jarvis|local\.jarvis)\S*)\s*$') {
            $credentials += ($Matches[1] -replace '^.*target=', '')
        }
    }

    $targets = $program
    if (-not $keep) { $targets += $data }
    $present = @($targets | Where-Object { Test-Path -LiteralPath $_ })

    Write-Host 'BroBuddy uninstaller'
    Write-Host ''
    Write-Host 'Will remove:'
    if ($present.Count -eq 0) { Write-Host '  (no BroBuddy files found)' }
    foreach ($p in $present) { Write-Host "  $p" }
    if (Test-Path -LiteralPath $uninstallKey) { Write-Host '  BroBuddy entry in Settings > Apps' }
    if ($keep) {
        Write-Host 'Keeping settings and saved credentials (-KeepData).'
    } elseif ($credentials.Count -gt 0) {
        Write-Host "  $($credentials.Count) saved BroBuddy credential(s) in Credential Manager"
    }
    Write-Host ''

    if ($dry) { Write-Host 'Dry run: nothing was removed.'; return }
    if (-not $yes) {
        $answer = ''
        try { $answer = Read-Host 'Remove BroBuddy now? Type yes to continue' } catch {
            Write-Host 'No console to confirm in. Re-run with -Yes. Nothing was removed.'; return
        }
        if ($answer -ne 'yes') { Write-Host 'Cancelled. Nothing was removed.'; return }
    }

    Write-Host 'Stopping BroBuddy...'
    Get-CimInstance Win32_Process -Filter "Name = 'python.exe' OR Name = 'pythonw.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and ($_.CommandLine -like '*brobuddy_server*' -or $_.CommandLine -like '*jarvis_server*') } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    # Token bridge left running by an older install.
    Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -like '*jarvis-bridge*' -and $_.CommandLine -like '*cli.js*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 2
    Set-Location -LiteralPath $env:TEMP

    $failed = @()
    foreach ($p in $present) {
        try { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction Stop } catch { $failed += $p }
    }
    if (Test-Path -LiteralPath $uninstallKey) { Remove-Item -LiteralPath $uninstallKey -Recurse -Force -ErrorAction SilentlyContinue }
    if (-not $keep) {
        foreach ($target in $credentials) { cmdkey "/delete:$target" 2>$null | Out-Null }
        # Remove the Library folders BroBuddy created, only if nothing else is in them.
        foreach ($empty in @((Join-Path $profileDir 'Library\Application Support'), (Join-Path $profileDir 'Library'))) {
            if ((Test-Path -LiteralPath $empty) -and -not (Get-ChildItem -LiteralPath $empty -Force)) {
                Remove-Item -LiteralPath $empty -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Write-Host ''
    if ($failed.Count -gt 0) {
        Write-Host 'Could not remove (close BroBuddy windows and try again):' -ForegroundColor Yellow
        foreach ($p in $failed) { Write-Host "  $p" }
        return
    }
    Write-Host 'BroBuddy was removed.' -ForegroundColor Green
    Write-Host 'Python 3.12 was left installed (other apps may use it). Remove it in Settings > Apps if nothing else needs it.'
} @args

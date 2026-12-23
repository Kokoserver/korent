$ErrorActionPreference = 'Stop'

$Repo = "Kokoserver/korent"
$Version = if ($env:KORENT_VERSION) { $env:KORENT_VERSION } else { "latest" }
$InstallDir = if ($env:KORENT_INSTALL_DIR) { $env:KORENT_INSTALL_DIR } else { Join-Path $HOME ".korent\bin" }
$Asset = "korent-x86_64-windows.exe"
$UseLatest = $Version -eq "latest"

if ($UseLatest) {
    # Resolve the tag first so a stale latest-download redirect cannot select an older binary.
    $Release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -UseBasicParsing
    $Version = $Release.tag_name
    if (-not $Version) {
        throw "GitHub did not return a release tag for $Repo."
    }
}
$Url = "https://github.com/$Repo/releases/download/$Version/$Asset"

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
$Dest = Join-Path $InstallDir "korent.exe"
$Tmp = "$Dest.tmp.$PID.exe"
$Old = "$Dest.old.$PID.$([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())"

function Get-KorentVersion($Executable) {
    $Output = (cmd /d /c "`"$Executable`" version 2>&1" | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $Output -notmatch '^korent (\S+)$') {
        throw "Could not read the Korent version from $Executable."
    }
    return $Matches[1]
}

# Clean up any previously renamed binaries that are no longer running.
Get-ChildItem -Path $InstallDir -Filter "korent.exe.old*" -ErrorAction SilentlyContinue | ForEach-Object {
    Remove-Item -Force -Path $_.FullName -ErrorAction SilentlyContinue
}

Write-Host "Downloading korent ($Version) from $Url..."
try {
    Invoke-WebRequest -Uri $Url -OutFile $Tmp -UseBasicParsing
    $ExpectedVersion = $Version -creplace '^v', ''
    $DownloadedVersion = Get-KorentVersion $Tmp
    if ($DownloadedVersion -cne $ExpectedVersion) {
        throw "Downloaded Korent $DownloadedVersion but expected $ExpectedVersion."
    }
    if (Test-Path $Dest) {
        if ($UseLatest) {
            $InstalledVersion = $null
            try { $InstalledVersion = Get-KorentVersion $Dest } catch {}
            if ($InstalledVersion -match '^\d+\.\d+\.\d+$' -and
                $DownloadedVersion -match '^\d+\.\d+\.\d+$' -and
                [version]$DownloadedVersion -lt [version]$InstalledVersion) {
                throw "GitHub returned Korent $DownloadedVersion, older than the installed $InstalledVersion."
            }
        }
        try {
            Move-Item -Force -Path $Tmp -Destination $Dest
        } catch {
            # Windows locks running executables against overwrite, but allows renaming them.
            Move-Item -Force -Path $Dest -Destination $Old
            Move-Item -Force -Path $Tmp -Destination $Dest
        }
    } else {
        Move-Item -Force -Path $Tmp -Destination $Dest
    }
} finally {
    if (Test-Path $Tmp) { Remove-Item -Force $Tmp }
}

$UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
$Parts = ($UserPath -split ';') | Where-Object { $_ -ne '' }
if ($Parts -notcontains $InstallDir) {
    $NewUserPath = (@($Parts) + $InstallDir) -join ';'
    [Environment]::SetEnvironmentVariable("Path", $NewUserPath, "User")
    Write-Host "Added $InstallDir to your User PATH."
}

if (($env:Path -split ';') -notcontains $InstallDir) {
    $env:Path = "$InstallDir;$env:Path"
}

Write-Host "Installed korent to $Dest"
& $Dest version
Write-Host ""
Write-Host "Get started:"
Write-Host "  korent new my-api"

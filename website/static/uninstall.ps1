$ErrorActionPreference = 'Stop'

$InstallDir = if ($env:KORENT_INSTALL_DIR) { $env:KORENT_INSTALL_DIR } else { Join-Path $HOME ".korent\bin" }
$BinPath = Join-Path $InstallDir "korent.exe"

if (Test-Path $BinPath) {
    Remove-Item -Force -Path $BinPath
    Write-Host "Removed $BinPath"
} else {
    Write-Host "korent.exe was not found at $BinPath"
}

if (Test-Path $InstallDir) {
    $Remaining = Get-ChildItem -Force -Path $InstallDir
    if (-not $Remaining) {
        Remove-Item -Force -Path $InstallDir
        $ParentDir = Split-Path -Parent $InstallDir
        if ((Split-Path -Leaf $ParentDir) -eq ".korent" -and (Test-Path $ParentDir)) {
            if (-not (Get-ChildItem -Force -Path $ParentDir)) {
                Remove-Item -Force -Path $ParentDir
            }
        }
    }
}

$UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
$Parts = ($UserPath -split ';') | Where-Object { $_ -ne '' -and $_ -ne $InstallDir }
$NewUserPath = $Parts -join ';'
if ($NewUserPath -ne $UserPath) {
    [Environment]::SetEnvironmentVariable("Path", $NewUserPath, "User")
    Write-Host "Removed $InstallDir from your User PATH."
}

$env:Path = (($env:Path -split ';') | Where-Object { $_ -ne '' -and $_ -ne $InstallDir }) -join ';'
Write-Host "Uninstalled korent CLI."

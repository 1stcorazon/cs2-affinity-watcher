#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$root         = $PSScriptRoot
$src          = Join-Path $root 'src\cs2-affinity.cs'
$installerDir = Join-Path $root 'installer'
$dist         = Join-Path $root 'dist'
$releaseDir   = Join-Path $dist 'CS2Affinity-Setup'
$zipPath      = Join-Path $dist 'CS2Affinity-Setup.zip'
$outExe       = Join-Path $releaseDir 'cs2-affinity.exe'

if (-not (Test-Path $src)) {
    throw "Source file not found: $src"
}

if (-not (Test-Path (Join-Path $installerDir 'Install-CS2Affinity.ps1'))) {
    throw "Installer not found in: $installerDir"
}

if (-not (Test-Path (Join-Path $installerDir 'Uninstall-CS2Affinity.ps1'))) {
    throw "Uninstaller not found in: $installerDir"
}

# Clean previous build output.
if (Test-Path $dist) {
    Remove-Item $dist -Recurse -Force
}
New-Item -ItemType Directory -Path $releaseDir -Force | Out-Null

# Compile the watcher with the C# compiler included in Windows.
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) {
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
}
if (-not (Test-Path $csc)) {
    throw 'The .NET C# compiler (csc.exe) was not found.'
}

Write-Host "Compiling cs2-affinity.exe..."
& $csc /nologo /target:winexe /optimize+ "/out:$outExe" $src
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $outExe)) {
    throw 'Compilation failed.'
}

# Assemble the portable setup folder. The installer expects the exe and the
# source file to sit next to it.
Copy-Item (Join-Path $installerDir 'Install-CS2Affinity.ps1') $releaseDir -Force
Copy-Item (Join-Path $installerDir 'Install-CS2Affinity.cmd') $releaseDir -Force
Copy-Item (Join-Path $installerDir 'Uninstall-CS2Affinity.ps1') $releaseDir -Force
Copy-Item (Join-Path $installerDir 'Uninstall-CS2Affinity.cmd') $releaseDir -Force
Copy-Item (Join-Path $installerDir 'README.txt') $releaseDir -Force
Copy-Item (Join-Path $root 'LICENSE') $releaseDir -Force
Copy-Item $src (Join-Path $releaseDir 'cs2-affinity.cs') -Force

# Build the release archive with the files at the ZIP root, so users can
# extract it anywhere and double-click Install-CS2Affinity.cmd.
Write-Host "Creating CS2Affinity-Setup.zip..."
Compress-Archive -Path (Join-Path $releaseDir '*') -DestinationPath $zipPath -CompressionLevel Optimal -Force

Write-Host ""
Write-Host "Build complete." -ForegroundColor Green
Write-Host "  Setup folder : $releaseDir"
Write-Host "  Release ZIP  : $zipPath"
Write-Host ""
Write-Host "Attach the ZIP to a GitHub Release; do not commit it to the repo."

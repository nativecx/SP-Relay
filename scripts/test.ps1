# Default to the offline suite. Add -Package and/or -GameDir to exercise the Windows builds.
[CmdletBinding()]
param(
    [string]$Godot = $env:GODOT,
    [switch]$Package,
    [string]$GameDir,
    [string]$Gdre = $env:GDRE,
    [string]$PreviousPck,
    [switch]$Benchmark
)
$ErrorActionPreference = 'Stop'
$tests = Join-Path (Split-Path -Parent $PSScriptRoot) 'tests'
if ($PreviousPck -and !$GameDir) { throw '-PreviousPck requires -GameDir.' }
if ($Benchmark -and !$GameDir) { throw '-Benchmark requires -GameDir.' }

& "$tests/offline.ps1" -Godot $Godot
if ($Package) {
    & "$PSScriptRoot/build.ps1"
    & powershell.exe -NoProfile -STA -File "$tests/setup.ps1"
    if ($LASTEXITCODE -ne 0) { throw 'Packaged installer checks failed.' }
}
if ($GameDir) {
    & "$tests/installer.ps1" -GameDir $GameDir -Gdre $Gdre -PreviousPck $PreviousPck -Gameplay -Godot $Godot -Benchmark:$Benchmark
}

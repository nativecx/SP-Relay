param([string]$Godot = $env:GODOT)
$ErrorActionPreference = 'Stop'
if (!$Godot) { $Godot = 'godot' }
$root = Split-Path -Parent $PSScriptRoot
$profilePath = Join-Path ([IO.Path]::GetTempPath()) ('SP-Relay-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $profilePath | Out-Null
$oldApp = $env:APPDATA
$oldLocal = $env:LOCALAPPDATA
try {
    $env:APPDATA = $profilePath
    $env:LOCALAPPDATA = $profilePath
    Copy-Item -LiteralPath "$PSScriptRoot/project.godot" -Destination $profilePath
    $suite = New-Item -ItemType Directory -Path "$profilePath/tests"
    Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.gd' -File | Copy-Item -Destination $suite.FullName
    Copy-Item -LiteralPath "$root/src/mods" -Destination $profilePath -Recurse
    $arguments = @('--headless','--quit-after','2','--path',$profilePath,'--script','res://tests/runner.gd')
    $success = 'RESULT checks=[1-9]\d* failed=0'
    $ErrorActionPreference = 'Continue'
    $output = & $Godot @arguments 2>&1 | ForEach-Object { $_.ToString() }
    $exit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    $output
    if ($exit -ne 0 -or !($output -match $success) -or ($output -match 'SCRIPT ERROR|^ERROR:|^FAIL ')) {
        throw 'Offline tests failed.'
    }
} finally {
    $env:APPDATA = $oldApp
    $env:LOCALAPPDATA = $oldLocal
    $dir = Get-Item -LiteralPath $profilePath -Force
    if ($dir.FullName -eq $profilePath -and !($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $dir.FullName -Recurse -Force
    }
}

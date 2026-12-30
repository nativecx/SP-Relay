param([string]$Godot = $env:GODOT)
$ErrorActionPreference = 'Stop'
if (!$Godot) { $Godot = 'godot' }
$root = Split-Path -Parent $PSScriptRoot
$profilePath = Join-Path ([IO.Path]::GetTempPath()) ('SP-ModLoader-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $profilePath | Out-Null
$oldApp = $env:APPDATA
$oldLocal = $env:LOCALAPPDATA
try {
    $env:APPDATA = $profilePath
    $env:LOCALAPPDATA = $profilePath
    Copy-Item -LiteralPath "$root/tests/project.godot","$root/tests/runner.gd" -Destination $profilePath
    Copy-Item -LiteralPath "$root/src/mods" -Destination $profilePath -Recurse
    $arguments = @('--headless','--path',$profilePath,'--script','res://runner.gd')
    $success = 'RESULT checks=[1-9]\d* failed=0'
    $ErrorActionPreference = 'Continue'
    $output = & $Godot @arguments 2>&1 | ForEach-Object { $_.ToString() }
    $exit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    $output
    if ($exit -ne 0 -or !($output -match $success) -or ($output -match 'SCRIPT ERROR|^ERROR:|^FAIL ')) {
        throw "Tests failed. Inspect $profilePath"
    }
} finally {
    $env:APPDATA = $oldApp
    $env:LOCALAPPDATA = $oldLocal
}

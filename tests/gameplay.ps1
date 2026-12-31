# Run only in the temporary profile prepared by installer.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Source,
    [Parameter(Mandatory)][string]$InstalledPck,
    [Parameter(Mandatory)][string]$Profile,
    [string]$Gdre,
    [string]$Godot = $env:GODOT
)
$ErrorActionPreference = 'Stop'
if ($env:APPDATA -ne $Profile -or $env:LOCALAPPDATA -ne $Profile -or
    (Split-Path -Leaf $Profile) -notmatch '^SP install test [a-f0-9]{32}$') {
    throw 'Gameplay tests require the disposable installer profile.'
}
if (!$Gdre) { $Gdre = 'gdre_tools.exe' }
$tool = (Get-Command $Gdre -CommandType Application | Select-Object -First 1).Source
$game = Join-Path $Profile 'Gameplay'
New-Item -ItemType Directory -Path $game | Out-Null
# The Windows console launcher delegates to the engine next to it. Run that engine
# directly so the timeout and exit status apply to the actual test process.
if (!$Godot) { $Godot = 'godot' }
$engine = (Get-Command $Godot -CommandType Application | Select-Object -First 1).Source -replace '_console[.]exe$', '.exe'
Copy-Item -LiteralPath $engine -Destination "$game/godot.exe"
# Godot selects the editor/debug filenames in the game's GDExtension descriptors.
Copy-Item -LiteralPath "$Source/libdd3d.windows.template_release.x86_64.dll" -Destination "$game/libdd3d.windows.editor.x86_64.dll"
Copy-Item -LiteralPath "$Source/libgodotsteam.windows.template_release.x86_64.dll" -Destination "$game/libgodotsteam.windows.template_debug.x86_64.dll"
Copy-Item -LiteralPath "$Source/steam_api64.dll" -Destination $game

# Add tests to a second copy so the installer's own copy can still be verified and restored.
$pack = Join-Path $game 'Standard_Procedures.pck'
$options = @("--pck-patch=$InstalledPck", "--output=$pack")
foreach ($script in Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.gd' -File) {
    $options += "--patch-file=$($script.FullName)=res://tests/$($script.Name)"
}
$arguments = @('--headless') + @($options | ForEach-Object { '"' + $_ + '"' })
$process = Start-Process -FilePath $tool -ArgumentList $arguments -WorkingDirectory $game -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput "$game/pack.log" -RedirectStandardError "$game/pack.err"
if ($process.ExitCode -ne 0 -or !(Test-Path -LiteralPath $pack)) {
    Get-Content -LiteralPath "$game/pack.log","$game/pack.err" | Select-Object -Last 12
    throw 'Could not create the gameplay test package.'
}
Set-Content -LiteralPath "$game/override.cfg" -Encoding ascii -Value '[autoload]','ModLoader="*res://tests/gameplay.gd"'
$oldProfile = $env:SP_RELAY_TEST_PROFILE
try {
    $env:SP_RELAY_TEST_PROFILE = $Profile.Replace('\', '/')
    $process = Start-Process -FilePath "$game/godot.exe" -WorkingDirectory $game -WindowStyle Hidden -PassThru -ArgumentList '--headless --main-pack Standard_Procedures.pck --log-file gameplay.log -- --mod-selftest'
    if (!$process.WaitForExit(180000)) {
        $process.Kill()
        $process.WaitForExit()
        throw 'Gameplay tests timed out.'
    }
} finally { $env:SP_RELAY_TEST_PROFILE = $oldProfile }
$lines = Get-Content -LiteralPath "$game/gameplay.log"
$count = @($lines -match '^\[SELFTEST] PASS ').Count
$errors = @($lines -match 'SCRIPT ERROR|Steam failed to initialize|\[SELFTEST] FAIL')
if ($process.ExitCode -ne 0 -or !$count -or $errors.Count -or !($lines -match '^\[SELFTEST] RESULT: ALL PASS$')) {
    $errors | Select-Object -First 15
    $lines | Select-Object -Last 12
    throw "Gameplay tests failed (exit $($process.ExitCode), $count checks passed)."
}
Write-Output "PASS gameplay ($count checks)"

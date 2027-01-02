# Run only in the temporary profile prepared by installer.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Source,
    [Parameter(Mandatory)][string]$InstalledPck,
    [Parameter(Mandatory)][string]$Profile,
    [string]$Gdre,
    [string]$Godot = $env:GODOT,
    [switch]$Benchmark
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
function Invoke-GameplayTest([string]$Name, [string]$RunProfile, [string]$UserArgs, [string]$LogName = $Name) {
    Set-Content -LiteralPath "$game/override.cfg" -Encoding ascii -Value '[autoload]',('ModLoader="*res://tests/' + $Name + '.gd"')
    $oldProfile = $env:SP_RELAY_TEST_PROFILE
    $log = Join-Path $RunProfile "$LogName.log"
    try {
        $env:APPDATA = $RunProfile
        $env:LOCALAPPDATA = $RunProfile
        $env:SP_RELAY_TEST_PROFILE = $RunProfile.Replace('\', '/')
        # Keep headless tests from running unbounded frames while the game loads
        # resources in the background. Benchmarks retain their own timing setup.
        $frameLimit = if ($Name -eq 'benchmark') { '' } else { '--max-fps 60 ' }
        $arguments = '--headless ' + $frameLimit + '--main-pack Standard_Procedures.pck --log-file "' + $log + '" -- ' + $UserArgs
        $process = Start-Process -FilePath "$game/godot.exe" -WorkingDirectory $game -WindowStyle Hidden -PassThru -ArgumentList $arguments
        if (!$process.WaitForExit(180000)) {
            $process.Kill()
            $process.WaitForExit()
            if (Test-Path -LiteralPath $log) {
                Get-Content -LiteralPath $log -Tail 60 | Write-Host
            }
            throw "$Name timed out."
        }
    } finally {
        $env:APPDATA = $Profile
        $env:LOCALAPPDATA = $Profile
        $env:SP_RELAY_TEST_PROFILE = $oldProfile
    }
    $lines = Get-Content -LiteralPath $log
    $errors = @($lines -match 'SCRIPT ERROR|Steam failed to initialize|\[SELFTEST] FAIL|\[BENCHMARK] FAIL|COMPAT_FAIL|Parent node is busy setting up children')
    if ($process.ExitCode -ne 0 -or $errors.Count) {
        $lines | Select-String -Pattern 'SCRIPT ERROR|Steam failed to initialize|\[SELFTEST] FAIL|\[BENCHMARK] FAIL|COMPAT_FAIL|Parent node is busy setting up children' -Context 0,10 | Select-Object -First 15 | ForEach-Object { $_.Line; $_.Context.PostContext } | Write-Host
        $lines | Select-Object -Last 12 | Write-Host
        throw "$Name failed (exit $($process.ExitCode))."
    }
    return $lines
}

$lines = Invoke-GameplayTest 'gameplay' $Profile '--mod-selftest'
$count = @($lines -match '^\[SELFTEST] PASS ').Count
if (!$count -or !($lines -match '^\[SELFTEST] RESULT: ALL PASS$')) {
    $lines | Select-Object -Last 12
    throw "Gameplay tests failed ($count checks passed)."
}
Write-Output "PASS gameplay ($count checks)"

# Exercise the actual autoload bootstrap with persisted choices across launches.
$compatProfile = New-Item -ItemType Directory -Path (Join-Path $Profile 'compat-startup')
foreach ($phase in 'prepare', 'safe', 'skipped', 'blocked', 'start', 'stop') {
    $phaseArgs = "--mod-compat-$phase"
    if ($phase -eq 'safe') { $phaseArgs += ' --mod-safe-mode' }
    $lines = Invoke-GameplayTest 'compat_startup' $compatProfile.FullName $phaseArgs "compat-$phase"
    if (@($lines -match "^COMPAT_PASS $phase`$").Count -ne 1) {
        $lines | Select-Object -Last 15 | Write-Host
        throw "Compatibility startup phase $phase did not complete."
    }
    Write-Output "PASS compatibility startup ($phase)"
}

if ($Benchmark) {
    $sizes = 0, 10, 50, 100
    $samples = foreach ($run in 1..3) {
        foreach ($size in $sizes) {
            $dir = New-Item -ItemType Directory -Path (Join-Path $Profile "benchmark-$run-$size")
            $lines = Invoke-GameplayTest 'benchmark' $dir.FullName "--mod-benchmark $size"
            $result = @($lines -match '^BENCHMARK_SAMPLE ')
            if ($result.Count -ne 1) { throw "Missing or duplicate benchmark result for $size mods, run $run." }
            $sample = $result[0].Substring('BENCHMARK_SAMPLE '.Length) | ConvertFrom-Json
            if ($sample.mods -ne $size) { throw "Expected $size mods, got $($sample.mods)." }
            $sample | Add-Member -NotePropertyName run -NotePropertyValue $run -PassThru
        }
    }
    Write-Output 'Benchmark medians over three fresh starts'
    Write-Output 'User mods    Ready (ms)    Static delta (KiB)    Idle (us)    Physics (us)'
    foreach ($size in $sizes) {
        $rows = @($samples | Where-Object { $_.mods -eq $size })
        $ready = ($rows.ready_us | Sort-Object)[1] / 1000
        $memory = ($rows.static_delta_bytes | Sort-Object)[1] / 1024
        $idle = ($rows.idle_us | Sort-Object)[1]
        $physics = ($rows.physics_us | Sort-Object)[1]
        Write-Output ('{0,9} {1,13:F3} {2,21:F1} {3,12:F3} {4,15:F3}' -f $size, $ready, $memory, $idle, $physics)
    }
    Write-Output ('BENCHMARK_JSON ' + (ConvertTo-Json -InputObject $samples -Compress))
}

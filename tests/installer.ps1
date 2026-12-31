# Run only against copies. Pass a vanilla 1.0.9 PCK with -PreviousPck to test the Steam update path.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$GameDir,
    [string]$Gdre = $env:GDRE,
    [string]$PreviousPck,
    [switch]$Gameplay,
    [string]$Godot = $env:GODOT,
    [switch]$Benchmark
)
$ErrorActionPreference = 'Stop'
$installer = Join-Path (Split-Path -Parent $PSScriptRoot) 'installer/Install.ps1'
$source = (Get-Item -LiteralPath $GameDir).FullName
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$testRoot = Join-Path $temp ('SP install test ' + [guid]::NewGuid().ToString('N'))
$copy = Join-Path $testRoot 'Game copy'
$exe = 'Standard_Procedures.exe'
$pack = 'Standard_Procedures.pck'
$target = Join-Path $copy $pack
$oldApp = $env:APPDATA
$oldLocal = $env:LOCALAPPDATA
function Get-TestDigest([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}
function Assert-Refusal([string]$Reason, [switch]$Install) {
    $before = Get-TestDigest $target
    $action = if ($Install) { 'install' } else { 'restore' }
    try { & $installer -GameDir $copy -Gdre $Gdre -Restore:(!$Install) }
    catch {
        if ($_.Exception.Message -notlike $Reason -or (Get-TestDigest $target) -ne $before) { throw }
        Write-Output "PASS refused $action. $($_.Exception.Message)"
        return
    }
    throw "Expected $action refusal"
}
function Assert-ChangedFileRefusal([string]$Path, [string]$Reason, [switch]$Install) {
    $length = (Get-Item -LiteralPath $Path).Length
    [IO.File]::AppendAllText($Path, 'test')
    Assert-Refusal $Reason -Install:$Install
    $stream = [IO.File]::OpenWrite($Path)
    try { $stream.SetLength($length) } finally { $stream.Dispose() }
}
function Assert-LegacyPair([string]$Folder) {
    if ((Get-TestDigest (Join-Path $Folder "$pack.vanilla")) -ne $previousHash -or
        (Get-TestDigest (Join-Path $Folder "$pack.sp-loader.json")) -ne $previousRecordHash) {
        throw 'The 1.0.9 backup or install record changed.'
    }
}
$original = Get-TestDigest (Join-Path $source $pack)
$exeHash = Get-TestDigest (Join-Path $source $exe)
New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
    New-Item -ItemType Directory -Path $copy | Out-Null
    $env:APPDATA = $testRoot
    $env:LOCALAPPDATA = $testRoot
    Copy-Item -LiteralPath (Join-Path $source $exe) -Destination $copy
    if ($PreviousPck) {
        $previousHash = Get-TestDigest $PreviousPck
        Copy-Item -LiteralPath $PreviousPck -Destination $target
        Assert-Refusal 'Expected unmodified Standard Procedures 1.0.10.' -Install
        if (@(Get-ChildItem -Force -LiteralPath $copy).Count -ne 2) { throw 'Rejected 1.0.9 install left files behind.' }
        # Recreate the original two-hash record. Steam replaces the installed PCK only.
        [IO.File]::Move($target, "$target.vanilla")
        [IO.File]::WriteAllText($target, 'simulated modded 1.0.9')
        $legacy = @{original=$previousHash; installed=(Get-TestDigest $target)} | ConvertTo-Json
        [IO.File]::WriteAllText("$target.sp-loader.json", $legacy)
        $previousRecordHash = Get-TestDigest "$target.sp-loader.json"
    }
    Copy-Item -LiteralPath (Join-Path $source $pack) -Destination $target
    if ($PreviousPck) {
        Assert-Refusal 'The game changed*'
        Assert-LegacyPair $copy
        Assert-ChangedFileRefusal $target 'The game changed*' -Install
        Assert-LegacyPair $copy
        if (@(Get-ChildItem -Force -LiteralPath $copy).Count -ne 4) { throw 'Rejected upgrade left files behind.' }
    } else { Assert-Refusal 'No managed installation*' }
    foreach ($step in 'install','reinstall') {
        & $installer -GameDir $copy -Gdre $Gdre
        $state = Get-Content -LiteralPath "$target.sp-loader.json" -Raw | ConvertFrom-Json
        if ($state.original -ne $original -or (Get-TestDigest "$target.vanilla") -ne $original -or
            $state.installed -eq $original -or (Get-TestDigest $target) -ne $state.installed) { throw "Failed $step" }
        if ($PreviousPck) {
            $archives = @(Get-ChildItem -LiteralPath $copy -Directory -Filter 'SP-Relay-backup-1.0.9-?*')
            if ($archives.Count -ne 1) { throw "Expected one 1.0.9 archive after $step" }
            if ($step -eq 'install') { $archive = $archives[0].FullName }
            Assert-LegacyPair $archive
        }
        Write-Output "PASS $step and backup"
    }
    if ($Gameplay -or $Benchmark) {
        & "$PSScriptRoot/gameplay.ps1" -Source $source -InstalledPck $target -Profile $testRoot -Gdre $Gdre -Godot $Godot -Benchmark:$Benchmark
    }
    $recordHash = Get-TestDigest "$target.sp-loader.json"
    Assert-ChangedFileRefusal $target 'The game changed*'
    Assert-ChangedFileRefusal "$target.vanilla" 'Original backup is missing or changed*'
    & $installer -GameDir $copy -Restore
    & $installer -GameDir $copy -Restore
    if ((Get-TestDigest $target) -ne $original -or (Get-TestDigest "$target.vanilla") -ne $original -or
        (Get-TestDigest "$target.sp-loader.json") -ne $recordHash -or
        (Get-TestDigest (Join-Path $copy $exe)) -ne $exeHash -or (Get-TestDigest (Join-Path $source $pack)) -ne $original -or
        (Get-TestDigest (Join-Path $source $exe)) -ne $exeHash) { throw 'File hash mismatch' }
    $expectedCount = 4
    if ($PreviousPck) {
        Assert-LegacyPair $archive
        if ((Get-TestDigest $PreviousPck) -ne $previousHash) { throw 'Source 1.0.9 PCK changed.' }
        $expectedCount++
        Write-Output 'PASS upgrade preserved the 1.0.9 backup and record through reinstall and restore'
    }
    if (@(Get-ChildItem -Force -LiteralPath $copy).Count -ne $expectedCount) { throw 'Unexpected files in game copy' }
    Write-Output "PASS repeated restore, game and EXE unchanged. Vanilla SHA256 $original"
} finally {
    $env:APPDATA = $oldApp
    $env:LOCALAPPDATA = $oldLocal
    $resolved = (Get-Item -LiteralPath $testRoot -Force).FullName
    if ((Split-Path -Parent $resolved) -eq $temp -and (Split-Path -Leaf $resolved) -match '^SP install test [a-f0-9]{32}$' -and
        !((Get-Item -LiteralPath $resolved -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}

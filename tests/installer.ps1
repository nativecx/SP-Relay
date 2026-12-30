# Run only against copies. No game process is launched.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$GameDir, [string]$Gdre = $env:GDRE)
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
function Assert-Refusal([string]$Reason) {
    $before = Get-TestDigest $target
    try { & $installer -GameDir $copy -Restore }
    catch {
        if ($_.Exception.Message -notlike $Reason -or (Get-TestDigest $target) -ne $before) { throw }
        Write-Output "PASS refused restore. $($_.Exception.Message)"
        return
    }
    throw 'Expected restore refusal'
}
$original = Get-TestDigest (Join-Path $source $pack)
$exeHash = Get-TestDigest (Join-Path $source $exe)
New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
    New-Item -ItemType Directory -Path $copy | Out-Null
    $env:APPDATA = $testRoot
    $env:LOCALAPPDATA = $testRoot
    foreach ($file in $pack,$exe) { Copy-Item -LiteralPath (Join-Path $source $file) -Destination $copy }
    Assert-Refusal 'No managed installation*'
    foreach ($step in 'install','reinstall') {
        & $installer -GameDir $copy -Gdre $Gdre
        $state = Get-Content -LiteralPath "$target.sp-loader.json" -Raw | ConvertFrom-Json
        if ($state.original -ne $original -or (Get-TestDigest "$target.vanilla") -ne $original -or
            $state.installed -eq $original -or (Get-TestDigest $target) -ne $state.installed) { throw "Failed $step" }
        Write-Output "PASS $step and backup"
    }
    [IO.File]::AppendAllText($target, 'test')
    Assert-Refusal 'The game changed*'
    $stream = [IO.File]::OpenWrite($target)
    try { $stream.SetLength($stream.Length - 4) } finally { $stream.Dispose() }
    [IO.File]::AppendAllText("$target.vanilla", 'test')
    Assert-Refusal 'Original backup is missing or changed*'
    $stream = [IO.File]::OpenWrite("$target.vanilla")
    try { $stream.SetLength($stream.Length - 4) } finally { $stream.Dispose() }
    & $installer -GameDir $copy -Restore
    & $installer -GameDir $copy -Restore
    if ((Get-TestDigest $target) -ne $original -or (Get-TestDigest "$target.vanilla") -ne $original -or
        (Get-TestDigest (Join-Path $copy $exe)) -ne $exeHash -or (Get-TestDigest (Join-Path $source $pack)) -ne $original -or
        (Get-TestDigest (Join-Path $source $exe)) -ne $exeHash) { throw 'File hash mismatch' }
    if (@(Get-ChildItem -Force -LiteralPath $copy).Count -ne 4) { throw 'Unexpected files in game copy' }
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

# Operates only on the selected game's existing PCK. Never ship the PCK in a release.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$GameDir,
    [string]$Gdre = $env:GDRE,
    [switch]$Restore,
    [switch]$ReportStages
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$game = (Get-Item -LiteralPath $GameDir).FullName
$exe = Join-Path $game 'Standard_Procedures.exe'
$pck = Join-Path $game 'Standard_Procedures.pck'
$backup = "$pck.vanilla"
$record = "$pck.sp-loader.json"

function Get-Digest([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Invoke-PackTool([string[]]$Options) {
    $argsList = @('--headless') + @($Options | ForEach-Object { '"' + $_ + '"' })
    $out = Join-Path $work 'output.log'
    $err = Join-Path $work 'errors.log'
    $process = Start-Process -FilePath $tool -ArgumentList $argsList -WorkingDirectory $work -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err
    $lines = Get-Content -LiteralPath $out,$err
    if ($process.ExitCode -ne 0 -or ($lines -match '^ERROR:')) {
        throw "GDRE $($Options[0]) failed ($($process.ExitCode)). $($lines | Select-Object -Last 10)"
    }
}

foreach ($path in $exe, $pck) {
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing $path" }
}
if (Get-Process Standard_Procedures -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe }) {
    throw 'Close the selected game before changing its files.'
}
foreach ($path in $pck,$backup,$record) {
    if ((Test-Path -LiteralPath $path) -and ((Get-Item -Force -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Redirected path: $path"
    }
}
if ($ReportStages) { Write-Output 'STAGE check' }
$current = Get-Digest $pck
$prior = $null
if (Test-Path -LiteralPath $record) {
    $prior = Get-Content -LiteralPath $record -Raw | ConvertFrom-Json
    if ((Get-Digest $backup) -ne $prior.original) { throw 'Original backup is missing or changed.' }
    if ($current -notin @($prior.original,$prior.installed)) {
        throw 'The game changed outside this installer. Keep your backup and verify the game in Steam before reinstalling.'
    }
} elseif (Test-Path -LiteralPath $backup) {
    throw 'An unmanaged .vanilla backup exists. Resolve the previous installation first.'
}
$work = Join-Path $game ('.sp-work-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$pending = Join-Path $work 'pending.pck'
try {
    if ($Restore) {
        if (!$prior) { throw 'No managed installation found.' }
        if ($ReportStages) { Write-Output 'STAGE restore' }
        Copy-Item -LiteralPath $backup -Destination $pending
        if ((Get-Digest $pending) -ne $prior.original) { throw 'Restore verification failed.' }
        if ($current -ne $prior.original) {
            [IO.File]::Replace($pending,$pck,(Join-Path $work 'previous.pck'))
        }
        if ((Get-Digest $pck) -ne $prior.original) { throw 'Restore incomplete. Keep the .vanilla backup.' }
        Write-Output 'Restored. Verified backup and install record retained.'
        return
    }
    if (!$Gdre) { $Gdre = 'gdre_tools.exe' }
    $tool = (Get-Command $Gdre -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $original = $pck
    if ($prior) {
        $original = Join-Path $work 'original.pck'
        Copy-Item -LiteralPath $backup -Destination $original
    }
    $sourceHash = Get-Digest $original
    $mods = Get-Item -LiteralPath (Join-Path $root 'src/mods')
    $config = Join-Path $work 'project.godot'
    $binary = Join-Path $work 'project.binary'
    if ($ReportStages) { Write-Output 'STAGE version' }
    Invoke-PackTool @("--extract=$original",'--include=res://project.binary',"--output=$work/settings")
    Invoke-PackTool @("--bin-to-txt=$work/settings/project.binary")
    $text = [IO.File]::ReadAllText($config)
    if ($text -notmatch '(?m)^config/version="1\.0\.9"\r?$' -or $text -match '(?m)^(ModLoader|ModNet)=') {
        throw 'Expected unmodified Standard Procedures 1.0.9.'
    }
    $anchor = 'SaveSystem="*res://tools/autoload/savesystem.gd"'
    if (!$text.Contains($anchor)) { throw 'SaveSystem autoload not found.' }
    $lines = @($anchor,'ModLoader="*res://mods/mod_loader.gd"','ModNet="*res://mods/mod_net.gd"')
    [IO.File]::WriteAllText($config,$text.Replace($anchor,($lines -join [Environment]::NewLine)),[Text.UTF8Encoding]::new($false))
    Invoke-PackTool @("--txt-to-bin=$config")
    $files = [ordered]@{'project.binary'=$binary}
    foreach ($file in (Get-ChildItem -LiteralPath $mods.FullName -Recurse -File | Sort-Object FullName)) {
        if ($file.Extension -notin '.gd','.uid') { throw "Unexpected file $file" }
        $rel = $file.FullName.Substring($mods.FullName.Length + 1).Replace('\','/')
        $files["mods/$rel"] = $file.FullName
    }
    foreach ($required in 'mod_loader.gd','mod_net.gd','mod_base.gd','core/peer_diagnostics.gd','local_freedom.gd') {
        if (!$files.Contains("mods/$required")) { throw "Missing $required" }
    }
    $options = @("--pck-patch=$original","--output=$pending")
    foreach ($entry in $files.GetEnumerator()) {
        $options += "--patch-file=$($entry.Value)=res://$($entry.Key)"
    }
    if ($ReportStages) { Write-Output 'STAGE patch' }
    Invoke-PackTool $options
    if ($ReportStages) { Write-Output 'STAGE verify' }
    Invoke-PackTool @("--extract=$pending",'--include=res://project.binary','--include=res://mods/**',"--output=$work/verify")
    $extracted = @(Get-ChildItem -LiteralPath "$work/verify/mods" -File -Recurse -Force)
    if ($extracted.Count -ne ($files.Count - 1)) { throw 'Unexpected files in the installed mods folder.' }
    foreach ($entry in $files.GetEnumerator()) {
        if ((Get-Digest (Join-Path "$work/verify" $entry.Key)) -ne (Get-Digest $entry.Value)) {
            throw "Verification failed on $($entry.Key)"
        }
    }
    $installed = Get-Digest $pending
    if ((Get-Item -LiteralPath $pending).Length -lt (Get-Item -LiteralPath $original).Length -or
        (Get-Digest $pck) -ne $current -or (Get-Digest $original) -ne $sourceHash) {
        throw 'Unexpected PCK size or concurrent game update.'
    }
    if ($ReportStages) { Write-Output 'STAGE backup' }
    if (!$prior) {
        [IO.File]::Copy($original,$backup,$false)
    }
    if ((Get-Digest $backup) -ne $sourceHash -or (Get-Digest $pck) -ne $current) { throw 'Backup verification failed or game changed.' }
    $state = @{original=$sourceHash; installed=$installed} | ConvertTo-Json
    $tempRecord = Join-Path $work 'new.json'
    [IO.File]::WriteAllText($tempRecord,$state)
    $oldRecord = Join-Path $work 'old.json'
    if ($prior) { [IO.File]::Replace($tempRecord,$record,$oldRecord) }
    else { [IO.File]::Move($tempRecord,$record) }
    if ($ReportStages) { Write-Output 'STAGE apply' }
    try {
        [IO.File]::Replace($pending,$pck,(Join-Path $work 'previous.pck'))
    } catch {
        if ($prior) { [IO.File]::Replace($oldRecord,$record,$tempRecord) }
        throw
    }
    Write-Output "Installed API 8. Original verified at $backup"
} finally {
    if ((Split-Path -Parent $work) -eq $game -and (Split-Path -Leaf $work) -match '^\.sp-work-[a-f0-9]{32}$' -and
        !((Get-Item -LiteralPath $work -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        try { Remove-Item -LiteralPath $work -Recurse -Force }
        catch { Write-Warning "Could not clean up $work. $_" }
    }
}

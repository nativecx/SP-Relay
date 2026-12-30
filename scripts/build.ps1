# Package only the loader scripts, installer and public documentation.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dest = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dest | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem
$entries = @('LICENSE','CHANGELOG.md','CONTRIBUTING.md','README.md','README.ru.md','THIRD_PARTY_NOTICES.md','SECURITY.md','docs/sp-relay-logo.png','installer/Install.ps1')
$mods = Join-Path $root 'src/mods'
foreach ($file in (Get-ChildItem -LiteralPath $mods -File -Recurse | Sort-Object FullName)) {
    if ($file.Name -notmatch '\.gd(\.uid)?$') { throw "Unexpected file $file" }
    $entry = $file.FullName.Substring($root.Length + 1).Replace('\','/')
    if ($entry -like 'src/mods/studio/*') { throw "The experimental Studio bridge cannot be packaged." }
    $entries += $entry
}
if ('src/mods/local_freedom.gd' -notin $entries) { throw 'Local Freedom is missing.' }
$path = Join-Path $dest 'SP-Relay.zip'
$pending = Join-Path $dest ([guid]::NewGuid().ToString('N') + '.zip')
$zip = [IO.Compression.ZipFile]::Open($pending, 'Create')
try {
    foreach ($name in $entries) {
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,(Join-Path $root $name),$name) | Out-Null
    }
} finally { $zip.Dispose() }
Move-Item -LiteralPath $pending -Destination $path -Force
Get-FileHash -LiteralPath $path

# Windows' .NET Framework compiler builds a single WPF application from the same ZIP.
$framework = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319'
$gui = Join-Path $root 'installer/gui'
$setup = Join-Path $dest 'SP-Relay-Setup.exe'
$options = @('/nologo','/target:winexe','/platform:x64','/optimize+','/warnaserror+',
    '/codepage:65001',"/out:$setup","/win32icon:$gui\Setup.ico",
    '/reference:System.IO.Compression.dll','/reference:System.IO.Compression.FileSystem.dll',
    '/reference:System.Xaml.dll',"/reference:$framework\WPF\WindowsBase.dll",
    "/reference:$framework\WPF\PresentationCore.dll","/reference:$framework\WPF\PresentationFramework.dll",
    "/resource:$path,payload.zip","/resource:$gui\Setup.xaml,Setup.xaml",
    "/resource:$gui\Setup.ico,Setup.ico",
    "$gui\Setup.cs","$gui\SteamLocator.cs","$gui\Package.cs")
& "$framework/csc.exe" @options
if ($LASTEXITCODE -ne 0) { throw 'Failed to compile SP Relay Setup.' }
$hashes = Get-FileHash -LiteralPath $setup,$path -Algorithm SHA256
$hashes
$hashes | ForEach-Object { '{0}  {1}' -f $_.Hash.ToLowerInvariant(), (Split-Path -Leaf $_.Path) } |
    Set-Content -LiteralPath (Join-Path $dest 'SHA256SUMS.txt') -Encoding ascii

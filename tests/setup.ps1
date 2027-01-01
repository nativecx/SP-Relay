# Run with 64-bit Windows PowerShell 5.1 in STA mode after scripts/build.ps1.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$assembly = [Reflection.Assembly]::LoadFile((Join-Path $root 'dist/SP-Relay-Setup.exe'))
if ($assembly.GetName().Version -ne [version]'1.0.3.0') { throw 'Unexpected SP Relay setup version.' }
$resources = $assembly.GetManifestResourceNames() | Sort-Object
if (($resources -join ',') -ne 'payload.zip,Setup.ico,Setup.xaml') {
    throw 'Setup has unexpected embedded resources.'
}
$package = $assembly.GetType('SPSetup.Package', $true)
$flags = [Reflection.BindingFlags]'NonPublic,Static'
$payload = $package.GetMethod('Resource', $flags).Invoke($null, @('payload.zip'))
try {
    if ((Get-FileHash -InputStream $payload).Hash -ne (Get-FileHash "$root/dist/SP-Relay.zip").Hash) {
        throw 'Embedded package differs from the release ZIP.'
    }
} finally { $payload.Dispose() }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $root 'dist/SP-Relay.zip'))
try {
    foreach ($entry in $zip.Entries) {
        $name = $entry.FullName.Replace('\', '/')
        if ($name -like 'tests/*' -or $name -like 'src/mods/tests/*' -or $name -like '*/v3_selftest.gd*') {
            throw "Test file in release ZIP: $name"
        }
        if ($name -notlike '*.gd') { continue }
        $reader = [IO.StreamReader]::new($entry.Open())
        try {
            if ($reader.ReadToEnd().Contains('_run_selftest')) { throw "Embedded self-test in release ZIP: $name" }
        } finally { $reader.Dispose() }
    }
} finally { $zip.Dispose() }
$run = $package.GetMethod('Run', $flags)
$dir = Join-Path ([IO.Path]::GetTempPath()) ('SP setup test ' + [Guid]::NewGuid().ToString('N'))
$game = [IO.Path]::Combine($dir, 'Game Copy')
$oldLocal = $env:LOCALAPPDATA
$oldModules = $env:PSModulePath
try {
    New-Item -ItemType Directory -Path $game | Out-Null
    $env:LOCALAPPDATA = $dir
    $report = [Action[string]]{ param($stage) Write-Output $stage }
    function Assert-Rejected([bool]$Restore, [string]$Expected) {
        try { $null = $run.Invoke($null, @($game, '', $Restore, $false, $report)) }
        catch {
            if ($_.Exception.InnerException.Message -notlike "*$Expected*") { throw }
            return
        }
        throw "Expected rejection: $Expected"
    }
    Assert-Rejected $true 'Select the Standard Procedures game folder'
    $pck = Join-Path $game 'Standard_Procedures.pck'
    [IO.File]::WriteAllText($pck, 'synthetic fixture')
    [IO.File]::WriteAllText((Join-Path $game 'Standard_Procedures.exe'), 'synthetic fixture')
    $hash = (Get-FileHash -LiteralPath $pck).Hash
    $cache = Join-Path $dir 'SP-Relay'
    New-Item -ItemType Directory -Path $cache | Out-Null
    [IO.File]::WriteAllText((Join-Path $cache 'GDRE_tools-v2.7.4-windows.zip'), 'corrupted archive')
    Assert-Rejected $false 'GDRE Tools SHA-256 mismatch'
    # Simulate launching Setup from a shell with a different PowerShell module tree.
    $env:PSModulePath = Join-Path $dir 'Wrong Module Path'
    Assert-Rejected $true 'No managed installation found'
    $env:PSModulePath = $oldModules
    if ((Get-FileHash -LiteralPath $pck).Hash -ne $hash -or (Get-ChildItem -LiteralPath $game -Force).Count -ne 2) {
        throw 'Setup modified a rejected game folder.'
    }
    $ui = [SPSetup.Setup]::new($game)
    $window = $ui.Window
    try {
        if ($window.Title -cne 'SP Relay' -or $window.FindName('Heading').Text -cne 'SP Relay' -or !$window.FindName('TitleIcon').Source) {
            throw 'Setup window is missing SP Relay branding or its icon.'
        }
        $subtitlePattern = '^(For|\u0414\u043b\u044f) Standard Procedures 1\.0\.10$'
        $subtitle = $window.FindName('Subtitle').Text
        if ($subtitle -cnotmatch $subtitlePattern) { throw 'Unexpected setup subtitle.' }
        $button = $window.FindName('Primary')
        if (!$button.IsEnabled -or $window.FindName('Secondary').IsEnabled) { throw 'Unexpected actions for an unmodified game.' }
        $install = $window.FindName('ActionLabel').Text
        $original = $window.FindName('Caption').Text
        if ($original -notlike '*1.0.3*') { throw 'Missing release version in setup title bar.' }
        $click = [System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent)
        $window.FindName('Lang').RaiseEvent($click)
        if ($original -eq $window.FindName('Caption').Text) { throw 'Language toggle did not update the caption.' }
        $translated = $window.FindName('Subtitle').Text
        if ($translated -ceq $subtitle -or $translated -cnotmatch $subtitlePattern) { throw 'Unexpected translated setup subtitle.' }
        $translatedInstall = $window.FindName('ActionLabel').Text
        # Only exercise the selection screen. The installer verifies the pair on confirmation.
        [IO.File]::Copy($pck, "$pck.vanilla")
        [IO.File]::WriteAllText("$pck.sp-loader.json", '{}')
        foreach ($expected in $install, $translatedInstall) {
            $window.FindName('Lang').RaiseEvent($click)
            $status = $window.FindName('Status').Text
            if (!$button.IsEnabled -or !$window.FindName('Secondary').IsEnabled -or
                $window.FindName('ActionLabel').Text -cne $expected -or
                $status -notlike '*1.0.9*' -or $status -notlike '*1.0.10*') {
                throw 'Missing Install action or upgrade guidance for an existing backup.'
            }
        }
        $button.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
        if ($window.FindName('Review').Visibility -ne 'Visible' -or $window.FindName('Target').Text -ne $game) {
            throw 'Setup did not present the target for review.'
        }
    } finally { $window.Close() }
    Write-Output 'PASS setup payload, language toggle, upgrade guidance, review, invalid game, corrupted GDRE and restore refusal'
} finally {
    $env:LOCALAPPDATA = $oldLocal
    $env:PSModulePath = $oldModules
    $resolved = Get-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
    if ($resolved -and $resolved.Parent.FullName -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        $resolved.Name -match '^SP setup test [a-f0-9]{32}$' -and
        !($resolved.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $resolved.FullName -Recurse -Force
    }
}

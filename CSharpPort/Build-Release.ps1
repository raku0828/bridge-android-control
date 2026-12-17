param([string]$OutputDirectory)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$sourceRoot = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($OutputDirectory)) { $OutputDirectory = Join-Path $sourceRoot 'BuildOutput' }
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
if (-not (Test-Path -LiteralPath $OutputDirectory)) { New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null }

$version = '0.1.0'
$appSource = Join-Path $sourceRoot 'BridgeApp.cs'
$setupSource = Join-Path $projectRoot 'Installer\BridgeSetup.cs'
$icon = Join-Path $projectRoot 'Bridge.ico'
$appExe = Join-Path $OutputDirectory 'Bridge.exe'
$portableZip = Join-Path $OutputDirectory ('Bridge-Portable-{0}.zip' -f $version)
$installerExe = Join-Path $OutputDirectory ('Bridge-Setup-{0}.exe' -f $version)
$checksumFile = Join-Path $OutputDirectory 'SHA256SUMS.txt'
$compiler = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) { $compiler = 'C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path -LiteralPath $compiler)) { throw 'Windows .NET Framework C# compiler was not found.' }
$framework = Split-Path -Parent $compiler

foreach ($path in @($appSource, $setupSource, $icon)) { if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw ('Required build input is missing: ' + $path) } }
$appCode = Get-Content -LiteralPath $appSource -Raw
$setupCode = Get-Content -LiteralPath $setupSource -Raw
if ($appCode -notmatch ('internal const string Version = "' + [regex]::Escape($version) + '"')) { throw ('C# application version does not match {0}.' -f $version) }
if ($appCode -notmatch ('AssemblyInformationalVersion\("' + [regex]::Escape($version) + '"\)')) { throw 'C# application assembly version is inconsistent.' }
if ($setupCode -notmatch ('AppVersion = "' + [regex]::Escape($version) + '"')) { throw ('Installer version does not match {0}.' -f $version) }
if ($setupCode -notmatch ('AssemblyInformationalVersion\("' + [regex]::Escape($version) + '"\)')) { throw 'Installer assembly version is inconsistent.' }

$appArguments = @(
    '/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/codepage:65001',
    ('/out:' + $appExe), ('/win32icon:' + $icon),
    ('/reference:' + (Join-Path $framework 'System.dll')),
    ('/reference:' + (Join-Path $framework 'System.Drawing.dll')),
    ('/reference:' + (Join-Path $framework 'System.Windows.Forms.dll')),
    ('/reference:' + (Join-Path $framework 'System.Web.Extensions.dll')),
    $appSource
)
& $compiler @appArguments
if ($LASTEXITCODE -ne 0) { throw ('C# application compiler exited with code {0}.' -f $LASTEXITCODE) }
if (-not (Test-Path -LiteralPath $appExe -PathType Leaf)) { throw 'C# application executable was not produced.' }

# This allowlist intentionally excludes Bridge.ps1, Bridge.cmd, README.md, all C# source, and internal notes.
$packageFiles = @(
    'Bridge.exe',
    'Bridge.ico',
    'BridgeLogo.png',
    'scrcpy\adb.exe',
    'scrcpy\AdbWinApi.dll',
    'scrcpy\AdbWinUsbApi.dll',
    'scrcpy\avcodec-63.dll',
    'scrcpy\avformat-63.dll',
    'scrcpy\avutil-61.dll',
    'scrcpy\disconnected.png',
    'scrcpy\libusb-1.0.dll',
    'scrcpy\LICENSE.txt',
    'scrcpy\scrcpy-server',
    'scrcpy\scrcpy.exe',
    'scrcpy\scrcpy.png',
    'scrcpy\SDL3.dll',
    'scrcpy\swresample-7.dll'
)
$workRoot = Join-Path $env:TEMP ('Bridge-CSharp-Release-' + [guid]::NewGuid().ToString('N'))
$stageRoot = Join-Path $workRoot 'payload'
$tempZip = Join-Path $workRoot ('Bridge-Portable-{0}.zip' -f $version)
New-Item -ItemType Directory -Path $workRoot -Force | Out-Null
New-Item -ItemType Directory -Path $stageRoot -Force | Out-Null

try {
    foreach ($relativePath in $packageFiles) {
        if ($relativePath -eq 'Bridge.exe') { $sourcePath = $appExe }
        elseif ($relativePath -eq 'Bridge.ico') { $sourcePath = $icon }
        else { $sourcePath = Join-Path $projectRoot $relativePath }
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) { throw ('Required package file is missing: ' + $relativePath) }
        $destinationPath = Join-Path $stageRoot $relativePath
        $destinationDirectory = Split-Path -Parent $destinationPath
        if (-not (Test-Path -LiteralPath $destinationDirectory)) { New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null }
        Copy-Item -LiteralPath $sourcePath -Destination $destinationPath -Force
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($stageRoot, $tempZip, [IO.Compression.CompressionLevel]::Optimal, $false)
    $archive = [IO.Compression.ZipFile]::OpenRead($tempZip)
    try {
        $actualFiles = @($archive.Entries | Where-Object { -not $_.FullName.EndsWith('/') } | ForEach-Object { $_.FullName.Replace('/', '\') } | Sort-Object)
        $expectedFiles = @($packageFiles | Sort-Object)
        if ($actualFiles.Count -ne $expectedFiles.Count) { throw ('Portable ZIP contains {0} files, expected {1}.' -f $actualFiles.Count, $expectedFiles.Count) }
        if (Compare-Object -ReferenceObject $expectedFiles -DifferenceObject $actualFiles) { throw 'Portable ZIP file names differ from the explicit allowlist.' }
        $forbidden = @($archive.Entries | Where-Object { $_.FullName -match '(?i)(^|/)(Bridge\.ps1|Bridge\.cmd|README\.md|[^/]+\.cs|[^/]+\.ps1|[^/]+\.pdb)$' })
        if ($forbidden.Count -gt 0) { throw ('Forbidden source or documentation entry found: ' + ($forbidden.FullName -join ', ')) }
    }
    finally { $archive.Dispose() }
    Move-Item -LiteralPath $tempZip -Destination $portableZip -Force

    $setupArguments = @(
        '/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/codepage:65001',
        ('/out:' + $installerExe), ('/win32icon:' + $icon),
        ('/resource:' + $portableZip + ',BridgePayload.zip'),
        ('/reference:' + (Join-Path $framework 'System.dll')),
        ('/reference:' + (Join-Path $framework 'System.Core.dll')),
        ('/reference:' + (Join-Path $framework 'System.Drawing.dll')),
        ('/reference:' + (Join-Path $framework 'System.Windows.Forms.dll')),
        ('/reference:' + (Join-Path $framework 'System.IO.Compression.dll')),
        $setupSource
    )
    & $compiler @setupArguments
    if ($LASTEXITCODE -ne 0) { throw ('C# installer compiler exited with code {0}.' -f $LASTEXITCODE) }
    if (-not (Test-Path -LiteralPath $installerExe -PathType Leaf)) { throw 'Installer executable was not produced.' }

    $appVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($appExe).ProductVersion
    $setupVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($installerExe).ProductVersion
    if ($appVersion -notlike "$version*") { throw ('Application product version is {0}, expected {1}.' -f $appVersion, $version) }
    if ($setupVersion -notlike "$version*") { throw ('Installer product version is {0}, expected {1}.' -f $setupVersion, $version) }

    $sumLines = @()
    foreach ($path in @($installerExe, $portableZip)) {
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        $sumLines += ($hash + '  ' + [IO.Path]::GetFileName($path))
    }
    [IO.File]::WriteAllText($checksumFile, ($sumLines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))

    $releaseFiles = @($installerExe, $portableZip, $checksumFile)
    foreach ($path in $releaseFiles) {
        $item = Get-Item -LiteralPath $path
        [pscustomobject]@{ Name = $item.Name; SizeBytes = $item.Length; SHA256 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() }
    }
    Write-Output 'Portable file allowlist verified; original PowerShell source and README are not included.'
}
finally {
    if (Test-Path -LiteralPath $workRoot) { Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

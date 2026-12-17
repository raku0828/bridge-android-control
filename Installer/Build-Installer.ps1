param([string]$InstallerOutputDirectory)

$ErrorActionPreference = 'Stop'
$installerSource = $PSScriptRoot
$projectRoot = Split-Path -Parent $installerSource
$userRoot = Split-Path -Parent $projectRoot
$portableZip = Join-Path $userRoot 'Bridge-Portable-0.1.0.zip'
if ([string]::IsNullOrWhiteSpace($InstallerOutputDirectory)) { $InstallerOutputDirectory = $userRoot }
$InstallerOutputDirectory = [IO.Path]::GetFullPath($InstallerOutputDirectory)
if (-not (Test-Path -LiteralPath $InstallerOutputDirectory)) { New-Item -ItemType Directory -Path $InstallerOutputDirectory -Force | Out-Null }
$version = '0.1.0'
$installerPath = Join-Path $InstallerOutputDirectory ('Bridge-Setup-{0}.exe' -f $version)
$compiler = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) { $compiler = 'C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path -LiteralPath $compiler)) { throw 'Windows .NET Framework C# compiler was not found.' }

$packageFiles = @(
    'Bridge.cmd',
    'Bridge.ico',
    'Bridge.ps1',
    'BridgeLogo.png',
    'BridgeLogo.svg',
    'README.md',
    'scrcpy\adb.exe',
    'scrcpy\AdbWinApi.dll',
    'scrcpy\AdbWinUsbApi.dll',
    'scrcpy\avcodec-63.dll',
    'scrcpy\avformat-63.dll',
    'scrcpy\avutil-61.dll',
    'scrcpy\disconnected.png',
    'scrcpy\libusb-1.0.dll',
    'scrcpy\LICENSE.txt',
    'scrcpy\open_a_terminal_here.bat',
    'scrcpy\scrcpy-noconsole.vbs',
    'scrcpy\scrcpy-server',
    'scrcpy\scrcpy.exe',
    'scrcpy\scrcpy.png',
    'scrcpy\SDL3.dll',
    'scrcpy\swresample-7.dll'
)
if ($packageFiles.Count -ne 22) { throw ('Portable package list must have 22 entries; found {0}.' -f $packageFiles.Count) }

$source = Get-Content -LiteralPath (Join-Path $projectRoot 'Bridge.ps1') -Raw
if ($source -notmatch "\`$script:AppVersion\s*=\s*'(?<version>[^']+)'" -or $matches.version -ne $version) {
    throw ('Bridge.ps1 version does not match installer version {0}.' -f $version)
}
$installerCode = Get-Content -LiteralPath (Join-Path $installerSource 'BridgeSetup.cs') -Raw
if ($installerCode -notmatch ('AppVersion = "' + [regex]::Escape($version) + '"')) { throw 'Installer source version is inconsistent with Bridge.ps1.' }
if ($installerCode -notmatch ('AssemblyInformationalVersion\("' + [regex]::Escape($version) + '"\)')) { throw 'Installer assembly version is inconsistent.' }

$workRoot = Join-Path $env:TEMP ('BridgeInstaller-' + [guid]::NewGuid().ToString('N'))
$stageRoot = Join-Path $workRoot 'payload'
$tempZip = Join-Path $workRoot 'Bridge-Portable-0.1.0.zip'
New-Item -ItemType Directory -Path $stageRoot -Force | Out-Null
New-Item -ItemType Directory -Path $workRoot -Force | Out-Null

try {
    foreach ($relativePath in $packageFiles) {
        $sourcePath = Join-Path $projectRoot $relativePath
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) { throw ('Required package file is missing: ' + $relativePath) }
        $destinationPath = Join-Path $stageRoot $relativePath
        $destinationDirectory = Split-Path -Parent $destinationPath
        if (-not (Test-Path -LiteralPath $destinationDirectory)) { New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null }
        Copy-Item -LiteralPath $sourcePath -Destination $destinationPath -Force
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($stageRoot, $tempZip, [IO.Compression.CompressionLevel]::Optimal, $false)
    $check = [IO.Compression.ZipFile]::OpenRead($tempZip)
    try {
        $actualEntries = @($check.Entries | ForEach-Object { $_.FullName })
        if ($actualEntries.Count -ne 22) { throw ('Portable ZIP contains {0} items, expected 22.' -f $actualEntries.Count) }
        $expectedSet = @($packageFiles | Sort-Object)
        $actualSet = @($actualEntries | Sort-Object)
        if (Compare-Object -ReferenceObject $expectedSet -DifferenceObject $actualSet) { throw 'Portable ZIP item names differ from the required 22-file list.' }
    }
    finally { $check.Dispose() }
    Move-Item -LiteralPath $tempZip -Destination $portableZip -Force

    $framework = Split-Path -Parent $compiler
    $arguments = @(
        '/nologo',
        '/target:winexe',
        '/platform:anycpu',
        '/optimize+',
        ('/out:' + $installerPath),
        ('/win32icon:' + (Join-Path $projectRoot 'Bridge.ico')),
        ('/resource:' + $portableZip + ',BridgePayload.zip'),
        ('/reference:' + (Join-Path $framework 'System.dll')),
        ('/reference:' + (Join-Path $framework 'System.Core.dll')),
        ('/reference:' + (Join-Path $framework 'System.Drawing.dll')),
        ('/reference:' + (Join-Path $framework 'System.Windows.Forms.dll')),
        ('/reference:' + (Join-Path $framework 'System.IO.Compression.dll')),
        (Join-Path $installerSource 'BridgeSetup.cs')
    )
    & $compiler @arguments
    if ($LASTEXITCODE -ne 0) { throw ('C# compiler exited with code {0}.' -f $LASTEXITCODE) }
    if (-not (Test-Path -LiteralPath $installerPath -PathType Leaf)) { throw 'Installer executable was not produced.' }

    $installerHash = (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $checksumPath = $installerPath + '.sha256'
    $checksumText = $installerHash + '  ' + [IO.Path]::GetFileName($installerPath) + "`r`n"
    [IO.File]::WriteAllText($checksumPath, $checksumText, (New-Object System.Text.UTF8Encoding($false)))

    $fileInfo = Get-Item -LiteralPath $installerPath
    $fileVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($installerPath)
    [pscustomobject]@{
        Installer = $fileInfo.FullName
        SizeBytes = $fileInfo.Length
        ProductVersion = $fileVersion.ProductVersion
        SHA256 = $installerHash
        ChecksumFile = $checksumPath
        PortableZip = $portableZip
        PortableEntries = 22
    } | Format-List
}
finally {
    if (Test-Path -LiteralPath $workRoot) { Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

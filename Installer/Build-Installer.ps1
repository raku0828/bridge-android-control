param([string]$InstallerOutputDirectory)

$ErrorActionPreference = 'Stop'
$buildScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'CSharpPort\Build-Release.ps1'
if (-not (Test-Path -LiteralPath $buildScript -PathType Leaf)) { throw 'C# release build script was not found.' }
if ([string]::IsNullOrWhiteSpace($InstallerOutputDirectory)) {
    & $buildScript
}
else {
    & $buildScript -OutputDirectory $InstallerOutputDirectory
}

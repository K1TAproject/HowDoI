# Native x64 .NET Framework fallback for hosts that can't start the NSIS compiler.
param(
  [Parameter(Mandatory)][string]$ReleaseDir,
  [Parameter(Mandatory)][string]$OutputFile,
  [string]$IsolatedRoot
)
$ErrorActionPreference = 'Stop'
$OutputFile = [IO.Path]::GetFullPath($OutputFile)
$root = Split-Path $PSScriptRoot -Parent
$ReleaseDir = (Resolve-Path -LiteralPath $ReleaseDir).Path
& "$PSScriptRoot\Assert-WindowsPayload.ps1" -ReleaseDir $ReleaseDir
$version = [regex]::Match((Get-Content "$root/pubspec.yaml" -Raw),'(?m)^version:\s*((\d+\.\d+\.\d+)\+(\d+))\s*$').Groups[1].Value
if (!$version -or (Get-Item "$ReleaseDir/howdoi.exe").VersionInfo.ProductVersion -ne $version) { throw 'Release version mismatch' }
$numeric = $version.Replace('+','.')
$compiler = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$icon = "$root\windows\runner\resources\app_icon.ico"
$iconName = 'howdoi-icon-' + (Get-FileHash $icon).Hash.Substring(0,16).ToLowerInvariant() + '.ico'
$stage = Join-Path $root 'work\installer\managed'
New-Item -ItemType Directory -Force -Path $stage | Out-Null
$keys = @('Software\K1TAproject\HowDoI','Software\Microsoft\Windows\CurrentVersion\Uninstall\HowDoI')
$desktop = 'Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory)'
$menu = 'Environment.GetFolderPath(Environment.SpecialFolder.Programs)'
if ($IsolatedRoot) {
  $IsolatedRoot = (Resolve-Path -LiteralPath $IsolatedRoot).Path
  if (!$IsolatedRoot.StartsWith("$root\work\",[StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid test folder' }
  if (!$OutputFile.StartsWith("$IsolatedRoot\",[StringComparison]::OrdinalIgnoreCase)) { throw 'Test package must stay in test folder' }
  $stage = Join-Path $IsolatedRoot 'build'
  New-Item -ItemType Directory -Path $stage -Force | Out-Null
  $keys[0] = 'HowDoI'
  $keys[1] = $keys[0] + '\Uninstall'
  $desktop = '@"' + $IsolatedRoot + '\Desktop"'
  $menu = '@"' + $IsolatedRoot + '\Programs"'
}
$files = @(Get-ChildItem -LiteralPath $ReleaseDir -File -Recurse | ForEach-Object {
  $_.FullName.Substring($ReleaseDir.Length+1)
})
$names = ($files + $iconName + 'Uninstall.exe' | ForEach-Object { '@"' + $_ + '"' }) -join ",`n"
@"
using System;
using System.Reflection;
[assembly: AssemblyProduct("HowDoI")]
[assembly: AssemblyTitle("HowDoI")]
[assembly: AssemblyVersion("$numeric")]
[assembly: AssemblyFileVersion("$numeric")]
[assembly: AssemblyInformationalVersion("$version")]
partial class Setup {
    const string Version = "$version", IconFile = "$iconName";
    const string InstallKey = @"$($keys[0])", UninstallKey = @"$($keys[1])";
    static readonly string Desktop = $desktop, Menu = $menu;
    static readonly string[] Files = { $names };
}
"@ | Set-Content -Encoding utf8BOM -LiteralPath "$stage\Config.cs"
$options = @('/nologo','/target:winexe','/platform:x64','/optimize+','/codepage:65001',"/win32icon:$icon",
  '/reference:System.IO.Compression.dll','/reference:System.IO.Compression.FileSystem.dll',
  '/reference:System.Windows.Forms.dll','/reference:System.Drawing.dll','/reference:Microsoft.CSharp.dll')
$sources = @("$stage\Config.cs","$PSScriptRoot\ManagedSetup.cs")
if ($IsolatedRoot) { $sources += "$root\test\SetupTestRegistry.cs" }
& $compiler @options /define:UNINSTALL "/out:$stage\Uninstall.exe" @sources
if ($LASTEXITCODE) { throw 'Uninstaller compile failed' }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = Join-Path $stage 'payload.zip'
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip }
$archive = [IO.Compression.ZipFile]::Open($zip,[IO.Compression.ZipArchiveMode]::Create)
try {
  foreach ($name in $files) {
    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,(Join-Path $ReleaseDir $name),$name)
  }
  [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$icon,$iconName)
  [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,"$stage\Uninstall.exe",'Uninstall.exe')
} finally { $archive.Dispose() }
& $compiler @options "/resource:$zip,payload" "/out:$OutputFile" @sources
if ($LASTEXITCODE) { throw 'Installer compile failed' }

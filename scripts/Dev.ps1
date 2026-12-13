[CmdletBinding(DefaultParameterSetName='Run')]
param(
  [Parameter(ParameterSetName='Run', Position=0)]
  [ValidateNotNullOrEmpty()][string]$DeviceId = 'windows',
  [Parameter(ParameterSetName='Preview', Mandatory=$true)][switch]$Phone,
  [Parameter(ParameterSetName='List', Mandatory=$true)][switch]$Devices
)
$ErrorActionPreference = 'Stop'
$flutter = Join-Path $PSScriptRoot 'Flutter.ps1'
if ($Devices) {
  & $flutter devices
  exit $LASTEXITCODE
}
if (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot '../.dart_tool/package_config.json'))) {
  & $flutter pub get
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
$runArgs = @('run', '--debug', '--no-pub', '-d', $DeviceId)
if ($Phone) { $runArgs += '--dart-define=HOWDOI_PHONE=true' }
# Skip native PDB generation (MSVC LNK1101). Flutter still runs in Dart debug mode.
$previousLink = $env:_LINK_
try {
  if ($DeviceId -eq 'windows') { $env:_LINK_ = "$previousLink /DEBUG:NONE /INCREMENTAL:NO".Trim() }
  & $flutter @runArgs
  $code = $LASTEXITCODE
} finally {
  $env:_LINK_ = $previousLink
}
exit $code

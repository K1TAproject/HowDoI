param([switch]$UpgradeFrom023)
$ErrorActionPreference='Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
$version = ([regex]::Match((Get-Content pubspec.yaml -Raw),'(?m)^version:\s*([0-9.+]+)')).Groups[1].Value
$testDir=New-Item -ItemType Directory -Path (Join-Path $PWD ('work\setup0200-'+[Guid]::NewGuid().ToString('N')))
$testRoot=$testDir.FullName
$target="$testRoot\测试 安装目录"
$setup="$testRoot\installer.exe"
$release="$PWD\build\windows\x64\runner\Release"
& .\scripts\Build-ManagedSetup.ps1 -ReleaseDir $release -IsolatedRoot $testRoot -OutputFile $setup
Write-Output $testRoot
$registry="$testRoot\registry\HowDoI"
New-Item -ItemType Directory -Path $target | Out-Null
'preserve'|Set-Content -LiteralPath "$target\user-added.txt"
$db="$testRoot\isolated.db"
if($UpgradeFrom023){
  Expand-Archive -LiteralPath 'dist/HowDoI-0.1.23-windows-x64.zip' -DestinationPath $target
  if((Get-Item -LiteralPath "$target\howdoi.exe").VersionInfo.ProductVersion -ne '0.1.23+24'){throw 'Unexpected old version'}
  $oldReady="$testRoot\ready023"
  $old=Start-Process -FilePath "$target\howdoi.exe" -WorkingDirectory $target -WindowStyle Hidden -ArgumentList '--update-probe',$db,$oldReady -PassThru -Wait
  if($old.ExitCode -or !(Test-Path -LiteralPath $oldReady)){throw '0.1.23 startup failed'}
  Write-Output '0.1.23 startup OK'
}
foreach($pass in 1,2){
  $result=Start-Process -FilePath $setup -WindowStyle Hidden -Wait -PassThru -ArgumentList '/S',("/D=$target") -RedirectStandardError "$testRoot\error$pass.log"
  if($result.ExitCode -ne 0){Get-Content "$testRoot\error$pass.log";throw "Install failed: $($result.ExitCode)"}
  foreach($file in Get-ChildItem -LiteralPath $release -File -Recurse){
    $path=Join-Path $target $file.FullName.Substring($release.Length+1)
    if((Get-FileHash -LiteralPath $path).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash){throw "Mismatch $path"}
  }
  if((Get-Content -LiteralPath "$registry\InstallDir" -Raw) -ne $target){throw 'Incorrect directory'}
  if((Get-Content "$registry\Uninstall\DisplayVersion" -Raw) -ne $version){throw 'Wrong product version'}
  $shell=New-Object -ComObject WScript.Shell
  foreach($folder in 'Desktop','Programs'){
    $link=$shell.CreateShortcut("$testRoot\$folder\HowDoI.lnk")
    if($link.TargetPath -ne "$target\howdoi.exe"){throw 'Invalid shortcut'}
    if(!(Test-Path -LiteralPath ($link.IconLocation -split ',')[0])){throw 'Missing icon'}
  }
  Write-Output "Pass $pass : program file hashes, shortcuts, icon, location OK"
}
$ready="$testRoot\ready"

$probe=Start-Process -FilePath "$target\howdoi.exe" -WorkingDirectory $target -WindowStyle Hidden -ArgumentList '--update-probe',$db,$ready -PassThru -Wait
if($probe.ExitCode -or !(Test-Path -LiteralPath $ready)){throw 'Startup failed'}
Write-Output 'Startup OK'
$un=Start-Process -FilePath "$target\Uninstall.exe" -WindowStyle Hidden -ArgumentList '/S' -Wait -PassThru -RedirectStandardError "$testRoot\errorRemove.log"
Start-Sleep -Seconds 2
if($un.ExitCode -or (Test-Path -LiteralPath $registry) -or (Test-Path -LiteralPath "$testRoot\Desktop\HowDoI.lnk") -or (Test-Path -LiteralPath "$testRoot\Programs\HowDoI.lnk") -or (Get-ChildItem -LiteralPath $target).Count -ne 1 -or (Get-Content -LiteralPath "$target\user-added.txt") -ne 'preserve'){Get-Content "$testRoot\errorRemove.log";throw 'Uninstall failed'}
Write-Output 'Uninstall OK'

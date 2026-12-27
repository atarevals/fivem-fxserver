# Fetches submodules while the Windows SDK installs in the background.
$ErrorActionPreference = 'Stop'

function Get-VerifiedFile($Url, $Path, $Sha256) {
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest $Url -OutFile $Path
    if ((Get-FileHash $Path).Hash -ne $Sha256) { throw "Unexpected hash for $Url" }
}

# premake5.lua pins this SDK, but neither the image nor the Visual Studio 2022 installer carries it
Get-VerifiedFile 'https://download.microsoft.com/download/1/0/e/10e6da02-01f7-40d4-8942-b98b53b36cf9/windowssdk/winsdksetup.exe' `
    C:\b\winsdksetup.exe '521B6410D3FDD92ADBCFE941FC24746EA340288B3767FE39026BC70907AE0322'
$features = 'DesktopCPPx64', 'DesktopCPPx86', 'UWPCPP', 'UWPManaged', 'UWPLocalized', 'SigningTools' | ForEach-Object { "OptionId.$_" }
$sdk = Start-Process C:\b\winsdksetup.exe -PassThru -ArgumentList "/features $features /quiet /norestart"
$null = $sdk.Handle

# The image ships Node 26, the bundled webpack 4 build needs an older one
Get-VerifiedFile 'https://nodejs.org/dist/v22.24.0/node-v22.24.0-win-x64.zip' `
    C:\b\node.zip '4263B6F719B291CEEC663D4416100E745429F3981E76EB97D362409E635E3366'
tar -xf C:\b\node.zip -C C:\b
if ($LASTEXITCODE) { throw 'Failed to unpack Node.js' }

$watch = [Diagnostics.Stopwatch]::StartNew()
git -C $env:ROOT_REPO submodule --quiet update --init --depth=1 --jobs=16
if ($LASTEXITCODE) { throw 'Failed to fetch submodules' }
"Submodules ready after $([int]$watch.Elapsed.TotalSeconds)s"

$sdk.WaitForExit()
"Windows SDK installer exit code $($sdk.ExitCode) after $([int]$watch.Elapsed.TotalSeconds)s"
$kits = "${env:ProgramFiles(x86)}\Windows Kits\10"
foreach ($file in 'Include\10.0.22000.0\um\windows.h', 'Include\10.0.22000.0\winrt\windows.foundation.h', 'Include\10.0.22000.0\cppwinrt\winrt\base.h', 'Lib\10.0.22000.0\um\x64\kernel32.lib', 'bin\10.0.22000.0\x64\rc.exe') {
    if (!(Test-Path "$kits\$file")) { throw "Windows SDK file missing: $file" }
}

py -3 --version
py -3 -m pip --version
if ($LASTEXITCODE) { throw 'pip is not available for the selected Python' }
exit 0

# Submodules and the Windows SDK, fetched side by side. Anything a cache already restored is skipped.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$watch = [Diagnostics.Stopwatch]::StartNew()
function Write-Stage($Text) { "[{0,4}s] {1}" -f [int]$watch.Elapsed.TotalSeconds, $Text }

function Get-VerifiedFile($Url, $Path, $Sha256) {
    Invoke-WebRequest $Url -OutFile $Path -MaximumRetryCount 3 -RetryIntervalSec 5
    if ((Get-FileHash $Path).Hash -ne $Sha256) { throw "Unexpected hash for $Url" }
}

$tools = $env:TOOLS_DIR
New-Item -ItemType Directory -Force $tools | Out-Null

# premake5.lua pins this SDK, but neither the runner image nor the Visual Studio 2022 installer carries it
$kits = "${env:ProgramFiles(x86)}\Windows Kits\10"
$sdkFiles = 'Include\10.0.22000.0\um\windows.h', 'Include\10.0.22000.0\cppwinrt\winrt\base.h', 'Lib\10.0.22000.0\um\x64\kernel32.lib', 'bin\10.0.22000.0\x64\rc.exe'
function Test-Sdk { !($sdkFiles | Where-Object { !(Test-Path "$kits\$_") }) }
$sdk = $null
if (Test-Sdk) {
    Write-Stage 'Windows SDK 10.0.22000 restored from cache'
} else {
    Get-VerifiedFile 'https://download.microsoft.com/download/1/0/e/10e6da02-01f7-40d4-8942-b98b53b36cf9/windowssdk/winsdksetup.exe' `
        "$tools\winsdksetup.exe" '521B6410D3FDD92ADBCFE941FC24746EA340288B3767FE39026BC70907AE0322'
    $features = 'DesktopCPPx64', 'DesktopCPPx86', 'UWPCPP', 'UWPManaged', 'UWPLocalized', 'SigningTools' | ForEach-Object { "OptionId.$_" }
    $sdk = Start-Process "$tools\winsdksetup.exe" -PassThru -ArgumentList "/features $features /quiet /norestart"
    $null = $sdk.Handle
}

Set-Location $env:ROOT_REPO
$submodules = @(git config -f .gitmodules --get-regexp '\.path$' | ForEach-Object { ($_ -split ' ', 2)[1] })
if ($env:MODE -eq 'onesync') {
    Import-Module "$PSScriptRoot\BuildState.psm1"
    if (!(Read-BuildState $env:TOOLCHAIN)) { throw "No restored build for $env:TOOLCHAIN. Run an incremental or full build on this branch first." }
    if (Test-OneSyncOnly (Get-SourceChanges) $env:ONESYNC_PROJECT ($env:ONESYNC_IGNORED -split ' ')) {
        $submodules = @(Get-SubmodulesReadBy $env:ONESYNC_PROJECT)
        'ONESYNC_DIRECT=true' >> $env:GITHUB_ENV
        Write-Stage "Only $env:ONESYNC_PROJECT is affected, it reads $($submodules.Count) submodules"
    }
}

# one git process checks out the submodules one after another, so give each its own
git submodule --quiet init
$failed = $submodules | ForEach-Object -ThrottleLimit 12 -Parallel {
    foreach ($try in 1..3) {
        $output = git -C $using:PWD submodule --quiet update --depth=1 -- $_ 2>&1
        if (!$LASTEXITCODE) { return }
        Start-Sleep (5 * $try)
    }
    "${_}: $output"
}
if ($failed) { throw "Submodules failed:`n$($failed -join "`n")" }
# '-' is a missing checkout, '+' a different commit
$wrong = git submodule status -- $submodules | Where-Object { $_ -match '^[-+U]' }
if ($wrong) { throw "Submodules not at the recorded commit:`n$($wrong -join "`n")" }
Write-Stage 'Submodules ready'

if ($sdk) {
    $sdk.WaitForExit()
    Write-Stage "Windows SDK installer exit code $($sdk.ExitCode)"
    if (!(Test-Sdk)) { throw 'Windows SDK 10.0.22000 is incomplete' }
}
exit 0

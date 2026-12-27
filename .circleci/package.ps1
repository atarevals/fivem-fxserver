# Same package fixes and smoke test as .github/workflows/build_fxserver_windows.yml
$ErrorActionPreference = 'Stop'
$sevenZip = "$env:ROOT_REPO\code\tools\ci\7z.exe"
Move-Item "$env:ROOT_REPO\out\server.zip" $env:PACKAGE_ZIP
& $sevenZip x $env:PACKAGE_ZIP "-o$env:ROOT_PACKAGE" -y -bso0
if ($LASTEXITCODE) { throw 'Failed to unpack the server' }

# svadhesive is closed source and the server refuses to start while a listed component is missing
$componentsPath = "$env:ROOT_PACKAGE\components.json"
$components = Get-Content -Raw $componentsPath | ConvertFrom-Json | Where-Object { $_ -ne 'svadhesive' }
ConvertTo-Json $components | Set-Content $componentsPath
$missing = $components | Where-Object { !(Test-Path "$env:ROOT_PACKAGE\$($_ -replace ':', '-').dll") }
if ($missing) { throw "Components missing from the package: $($missing -join ', ')" }

# data/redist/crt carries an older runtime that crashes binaries built with this MSVC
$vc = "$env:ProgramFiles\Microsoft Visual Studio\2022\Community\VC"
$crtVersion = (Get-Content "$vc\Auxiliary\Build\Microsoft.VCRedistVersion.default.txt").Trim()
$crt = Get-ChildItem "$vc\Redist\MSVC\$crtVersion\x64\Microsoft.VC143.CRT\*.dll"
$crt | Copy-Item -Destination $env:ROOT_PACKAGE
"Runtime: $((Get-Item "$env:ROOT_PACKAGE\msvcp140.dll").VersionInfo.FileVersion)"

# Replaces only the changed files, so the archive is not compressed a second time
Push-Location $env:ROOT_PACKAGE
& $sevenZip u -mx=9 -bso0 $env:PACKAGE_ZIP components.json $crt.Name
if ($LASTEXITCODE) { throw 'Failed to update the package' }
Pop-Location

$data = 'C:\b\server-data'
$resource = "$data\resources\smoke"
New-Item -ItemType Directory $resource | Out-Null
"fx_version 'cerulean'`ngame 'gta5'`nlua54 'yes'`nserver_scripts { 'server.lua', 'server.js' }" | Set-Content "$resource\fxmanifest.lua"
"SaveResourceFile(GetCurrentResourceName(), 'lua.ok', _VERSION, -1)" | Set-Content "$resource\server.lua"
"SaveResourceFile(GetCurrentResourceName(), 'js.ok', process.version, -1)" | Set-Content "$resource\server.js"
"endpoint_add_tcp `"127.0.0.1:30120`"`nendpoint_add_udp `"127.0.0.1:30120`"`nsv_lan 1`nensure smoke" | Set-Content "$data\server.cfg"

$server = Start-Process "$env:ROOT_PACKAGE\FXServer.exe" -ArgumentList '+exec server.cfg' -WorkingDirectory $data -PassThru `
    -RedirectStandardOutput "$data\out.log" -RedirectStandardError "$data\err.log"
$null = $server.Handle
$info = $null
for ($i = 0; $i -lt 60 -and !$server.HasExited; $i++) {
    Start-Sleep 2
    try { $info = Invoke-RestMethod http://127.0.0.1:30120/info.json -TimeoutSec 5 } catch { continue }
    if ((Test-Path "$resource\lua.ok") -and (Test-Path "$resource\js.ok")) { break }
}
$exited = $server.HasExited
if ($exited) { "Server exited early with code $($server.ExitCode)" } else { Stop-Process $server }

Get-Content "$data\out.log", "$data\err.log"
foreach ($marker in 'lua.ok', 'js.ok') { "${marker}: $(Get-Content "$resource\$marker" -ErrorAction Ignore)" }
if ($exited -or !$info) { throw 'FXServer did not stay up and answer on port 30120' }
if (!(Test-Path "$resource\lua.ok") -or !(Test-Path "$resource\js.ok")) { throw 'A script runtime did not run the test resource' }
"Server answered as $($info.server)"
exit 0

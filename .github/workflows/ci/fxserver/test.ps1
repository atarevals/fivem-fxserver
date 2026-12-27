# Starts a packaged server and checks HTTP, Lua, JavaScript and server-side OneSync entities.
param(
    [Parameter(Mandatory)] [string] $Package,
    [string] $DataDir = 'D:\b\server-data',
    [int] $Port = 30120
)
$ErrorActionPreference = 'Stop'

$components = Get-Content -Raw "$Package\components.json" | ConvertFrom-Json
$missing = $components | Where-Object { !(Test-Path "$Package\$($_ -replace ':', '-').dll") }
if ($missing) { throw "Components missing from the package: $($missing -join ', ')" }

Remove-Item -Recurse -Force $DataDir -ErrorAction Ignore
$resource = "$DataDir\resources\smoke"
New-Item -ItemType Directory $resource | Out-Null
"fx_version 'cerulean'`ngame 'gta5'`nlua54 'yes'`nserver_scripts { 'server.lua', 'server.js' }" | Set-Content "$resource\fxmanifest.lua"
"SaveResourceFile(GetCurrentResourceName(), 'js.ok', process.version, -1)" | Set-Content "$resource\server.js"
# CreateVehicleServerSetter, the getters and the sync tree behind them live in citizen-server-state-fivesv.dll
@'
SaveResourceFile(GetCurrentResourceName(), 'lua.ok', _VERSION, -1)
CreateThread(function()
    Wait(1000)
    local position = vector3(100.0, 200.0, 30.0)
    local vehicle = CreateVehicleServerSetter(`blista`, 'automobile', position.x, position.y, position.z, 90.0)
    Wait(500)
    local listed = false
    for _, entity in ipairs(GetAllVehicles()) do listed = listed or entity == vehicle end
    assert(DoesEntityExist(vehicle), 'entity does not exist')
    assert(listed, 'entity is not listed')
    assert(GetEntityModel(vehicle) == `blista`, 'wrong model')
    assert(#(GetEntityCoords(vehicle) - position) < 0.1, 'wrong position: ' .. tostring(GetEntityCoords(vehicle)))
    assert(math.abs(GetEntityHeading(vehicle) - 90.0) < 0.5, 'wrong heading: ' .. GetEntityHeading(vehicle))
    Entity(vehicle).state:set('smoke', 'ok', true)
    assert(Entity(vehicle).state.smoke == 'ok', 'state bag lost')
    DeleteEntity(vehicle)
    Wait(500)
    assert(not DoesEntityExist(vehicle), 'entity was not deleted')
    SaveResourceFile(GetCurrentResourceName(), 'onesync.ok', 'create, read, state bag, delete', -1)
end)
'@ | Set-Content "$resource\server.lua"
"endpoint_add_tcp `"127.0.0.1:$Port`"`nendpoint_add_udp `"127.0.0.1:$Port`"`nsv_lan 1`nensure smoke" | Set-Content "$DataDir\server.cfg"

$markers = 'lua.ok', 'js.ok', 'onesync.ok'
$server = Start-Process "$Package\FXServer.exe" -ArgumentList '+set onesync on +exec server.cfg' -WorkingDirectory $DataDir -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput "$DataDir\out.log" -RedirectStandardError "$DataDir\err.log"
$null = $server.Handle
$info = $null
for ($i = 0; $i -lt 45 -and !$server.HasExited; $i++) {
    Start-Sleep 1
    try { $info = Invoke-RestMethod "http://127.0.0.1:$Port/info.json" -TimeoutSec 5 -NoProxy } catch { continue }
    if (!($markers | Where-Object { !(Test-Path "$resource\$_") })) { break }
}
$exited = $server.HasExited
if ($exited) { "Server exited early with code $($server.ExitCode)" } else { Stop-Process $server; $server.WaitForExit() }

Get-Content "$DataDir\out.log", "$DataDir\err.log"
if ($exited -or !$info) { throw "FXServer did not stay up and answer on port $Port" }
"Server answered as $($info.server), OneSync enabled: $($info.vars.onesync_enabled)"
foreach ($marker in $markers) {
    if (!(Test-Path "$resource\$marker")) { throw "Runtime check failed: $marker" }
    "${marker}: $(Get-Content "$resource\$marker")"
}
exit 0

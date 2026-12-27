# Self-check for BuildState.psm1 on a throwaway repository: pwsh BuildState.Tests.ps1 [-WorkDir <empty dir>]
param([string] $WorkDir = (Join-Path ([IO.Path]::GetTempPath()) "buildstate-$PID"))
$ErrorActionPreference = 'Stop'
$module = "$PSScriptRoot\BuildState.psm1"
$failures = 0
function Assert-That($Name, $Condition) { if ($Condition) { "ok    $Name" } else { "FAIL  $Name"; $script:failures++ } }
function Get-Age($Path) { (Get-Item $Path).LastWriteTimeUtc }
# a fresh runner: checkout again, only .build-cache survives
function Reset-Checkout {
    Get-ChildItem -Recurse -File -Force | Where-Object FullName -notmatch '\\(\.git|\.build-cache)\\' | ForEach-Object { $_.LastWriteTimeUtc = [datetime]::UtcNow }
    git clean -qfdx -e .build-cache; git checkout -q -- .
    git -C vendor/lib clean -qfdx; git -C vendor/lib checkout -q -- .
    Import-Module $module -Force -Scope Global
}
foreach ($name in 'AUTHOR', 'COMMITTER') { Set-Content "env:GIT_${name}_NAME" t; Set-Content "env:GIT_${name}_EMAIL" t@t }

New-Item -ItemType Directory "$WorkDir\lib\inc", "$WorkDir\repo\code\x" | Out-Null
Set-Location "$WorkDir\lib"
git init -q; git config core.autocrlf false; 'a' | Set-Content inc\lib.h; 'gen.c' | Set-Content .gitignore; git add .; git commit -qm 1
Set-Location "$WorkDir\repo"
git init -q; git config core.autocrlf false
foreach ($file in 'x\a.cpp', 'x\b.cpp', 'x\a.h', 'version.h') { '1' | Set-Content "code\$file" }
".build-cache/`nout/`n*.gen.h" | Set-Content .gitignore
git -c protocol.file.allow=always submodule --quiet add ../lib vendor/lib; git add .; git commit -qm 1
$env:ROOT_REPO = (Get-Location).Path
Import-Module $module -Force -Scope Global

function Invoke-Generators($Version = '2') { 'g1' | Set-Content code\x\i.gen.h; 'gen' | Set-Content vendor\lib\gen.c; $Version | Set-Content code\version.h }
Invoke-Generators
$logs = '.build-cache\build\obj'
New-Item -ItemType Directory "$logs\alpha.tlog", "$logs\be.1F2E3D4C.tlog" | Out-Null
'' | Set-Content "$logs\alpha.tlog\alpha.lastbuildstate"; '' | Set-Content "$logs\be.1F2E3D4C.tlog\beta.lastbuildstate"
"^X`r`n$("$PWD\code\x\a.h".ToUpper())" | Set-Content "$logs\alpha.tlog\Microsoft.Build.CPPTasks.CL.read.1.tlog" -Encoding unicode
"$PWD\vendor\lib\inc\lib.h".ToUpper() | Set-Content "$logs\be.1F2E3D4C.tlog\CL.read.1.tlog" -Encoding unicode
'obj' | Set-Content "$logs\a.obj"
Save-BuildState tc1 7
Assert-That 'state of another compiler is refused' ((Read-BuildState tc1).buildId -eq '7' -and !(Read-BuildState tc2))
Assert-That 'submodules read by a project' ((Get-SubmodulesReadBy beta) -eq 'vendor/lib' -and !(Get-SubmodulesReadBy alpha))

Reset-Checkout
$changes = Get-SourceChanges
Assert-That 'same commit has no changes' (!$changes.Changed -and !$changes.Added -and !$changes.Removed -and !$changes.Submodules)
Set-BaselineTimes $changes
Assert-That 'generated file is back' ((Get-Content code\x\i.gen.h) -eq 'g1' -and (Get-Content vendor\lib\gen.c) -eq 'gen')
Assert-That 'outputs are newer than sources' ((Get-Age "$logs\a.obj") -gt (Get-Age code\x\a.cpp) -and (Get-Age "$logs\a.obj") -gt (Get-Age vendor\lib\inc\lib.h))
Start-Sleep 1; Invoke-Generators
Assert-That 'identical regenerated files are not changes' (!(Update-GeneratedTimes))
Assert-That 'and do not look newer than outputs' ((Get-Age code\version.h) -le (Get-Age "$logs\a.obj") -and (Get-Age code\x\i.gen.h) -le (Get-Age "$logs\a.obj"))

# the committed version.h changes too: the generated copy of the old build must not come back over it
'9' | Set-Content code\x\a.h; git checkout -q -- code\version.h; 'edited' | Set-Content code\version.h; git commit -qam 2
Reset-Checkout
$changes = Get-SourceChanges
Assert-That 'committed changes are found' ((($changes.Changed | Sort-Object) -join ',') -eq 'code/version.h,code/x/a.h')
Set-BaselineTimes $changes
Assert-That 'a committed file is never replaced by an old generated one' ((Get-Content code\version.h) -eq 'edited')
Assert-That 'only changed sources are newer than outputs' ((Get-Age code\x\a.h) -gt (Get-Age "$logs\a.obj") -and (Get-Age code\x\b.cpp) -lt (Get-Age "$logs\a.obj"))
Invoke-Generators '3'
Assert-That 'different regenerated content is a change' ((Update-GeneratedTimes) -join ',' -eq 'code/version.h')
Assert-That 'project reading the change is affected' ((Get-ProjectsReading $changes.Changed) -eq 'alpha')
Save-BuildState tc1 7
Reset-Checkout; Set-BaselineTimes (Get-SourceChanges); Invoke-Generators '3'
Assert-That 'state saved after an incremental build is complete' (!(Get-SourceChanges).Changed -and !(Update-GeneratedTimes))

'n' | Set-Content code\new.h; New-Item -ItemType Directory code\y | Out-Null; 's' | Set-Content code\y\LIB.H; git rm -q code/x/b.cpp; git add .; git commit -qm 3
$changes = Get-SourceChanges
Assert-That 'added and removed files' ((($changes.Added | Sort-Object) -join ',') -eq 'code/new.h,code/y/LIB.H' -and $changes.Removed -eq 'code/x/b.cpp')
Assert-That 'only the header that hides another is reported' ((Get-ShadowingHeaders $changes.Added) -eq 'code/y/LIB.H')

# OneSync's direct path leaves out submodules the project does not read
Save-BuildState tc1 7; Reset-Checkout; Remove-Item -Recurse -Force vendor\lib; New-Item -ItemType Directory vendor\lib | Out-Null
$changes = Get-SourceChanges
$other = [pscustomobject]@{ Changed = @('vendor/lib/inc/lib.h') }
Assert-That 'direct path when nothing else is affected' ((Test-OneSyncOnly $changes alpha) -and !(Test-OneSyncOnly $other alpha) -and (Test-OneSyncOnly $other alpha 'x', 'beta'))
Rename-Item "$logs\alpha.tlog" alpha.off; Rename-Item "$logs\be.1F2E3D4C.tlog\CL.read.1.tlog" x
Assert-That 'missing compile logs are an error, not "nothing affected"' $(try { Get-ProjectsReading 'code/x/a.h'; $false } catch { $true })
Rename-Item "$logs\alpha.off" alpha.tlog; Rename-Item "$logs\be.1F2E3D4C.tlog\x" CL.read.1.tlog
Assert-That 'no direct path after a project definition changed' (!(Test-OneSyncOnly ([pscustomobject]@{ Changed = @('code/x/component.lua') }) alpha))
Set-BaselineTimes $changes; Invoke-Command { 'g1' | Set-Content code\x\i.gen.h; '3' | Set-Content code\version.h }
Assert-That 'generated files of a missing submodule are left alone' (!(Test-Path vendor\lib\gen.c) -and !(Update-GeneratedTimes))
git -c protocol.file.allow=always submodule --quiet update --force

Push-Location vendor\lib; 'b' | Set-Content inc\lib.h; 'v' | Set-Content inc\VERSION.H; git add .; git commit -qm 2; Pop-Location; git add vendor/lib; git commit -qm 4
$changes = Get-SourceChanges
Assert-That 'submodule update' ($changes.Submodules -eq 'vendor/lib' -and (Get-ShadowingHeaders @() $changes.Submodules) -eq 'vendor/lib/inc/VERSION.H')
Reset-Checkout; Set-BaselineTimes $changes
Assert-That 'its files are newer than outputs' ((Get-Age vendor\lib\inc\lib.h) -gt (Get-Age "$logs\a.obj"))
"$failures failures"
exit $failures

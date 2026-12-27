# Builds FXServer with upstream's own CI modules (code/tools/ci/psm1) on top of a restored .build-cache.
#   full         ignores any earlier result
#   incremental  lets MSBuild rebuild what changed since the restored build, or everything if there is none
#   onesync      builds citizen-server-state-fivesv and other projects that read the changed files, nothing else
using module ..\..\..\..\code\tools\ci\psm1\cfxBuildContext.psm1
using module ..\..\..\..\code\tools\ci\psm1\cfxBuildTools.psm1
using module ..\..\..\..\code\tools\ci\psm1\cfxGitlabSections.psm1
using module ..\..\..\..\code\tools\ci\psm1\cfxPackServer.psm1
using module ..\..\..\..\code\tools\ci\psm1\cfxRunMSBuild.psm1
using module ..\..\..\..\code\tools\ci\psm1\cfxRunPrebuild.psm1
using module ..\..\..\..\code\tools\ci\psm1\cfxRunPremake.psm1
using module ..\..\..\..\code\tools\ci\psm1\cfxSetupVS.psm1
using module ..\..\..\..\code\tools\ci\psm1\cfxUpdateVersionFiles.psm1
using module ..\..\..\..\code\tools\ci\psm1\cfxVersions.psm1
param([Parameter(Mandatory)] [ValidateSet('full', 'incremental', 'onesync')] [string] $Mode)

$direct = $Mode -eq 'onesync' -and $env:ONESYNC_DIRECT -eq 'true'
$timings = [ordered]@{}
function Measure-Stage([string] $Name, [scriptblock] $Block) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Invoke-LogSection $Name $Block
    $timings[$Name] = [math]::Round($watch.Elapsed.TotalSeconds, 1)
}
function Set-Output([string] $Name, $Value) { "$Name=$Value" >> $env:GITHUB_OUTPUT }

# Invoke-PackServer compresses the folder twice and then deletes it. Standing in for 7-Zip keeps the folder instead.
function global:Move-PackedServer {
    if ($args[2] -like '*.zip') {
        Move-Item (Split-Path $args[3]) $env:ROOT_PACKAGE
        New-Item -ItemType Directory (Split-Path $args[3]) | Out-Null
    }
}

try {
    Import-Module "$PSScriptRoot\BuildState.psm1"
    Set-Location $env:ROOT_REPO
    $cache = "$env:ROOT_REPO\.build-cache"

    $meta = if ($Mode -ne 'full') { Read-BuildState $env:TOOLCHAIN }
    if (!$meta) {
        Remove-Item -Recurse -Force $cache -ErrorAction Ignore
    }
    # the build id is compiled in, a new one every run would relink citizen-server-impl for nothing
    $buildId = if ($meta) { $meta.buildId } else { $env:GITHUB_RUN_NUMBER }
    $env:CI_PIPELINE_ID = $buildId

    $ctx = Get-CfxBuildContext -RequireProductName
    $tools = Get-CfxBuildTools -Context $ctx
    $versions = Get-CfxVersions -Context $ctx
    Invoke-CfxSetupVS -Context $ctx -Tools $tools

    $changes = $null
    $modified = @()
    if ($meta) {
        $changes = Get-SourceChanges
        $modified = @($changes.Changed) + @($changes.Added) + @($changes.Removed) + @($changes.Submodules)
        "Baseline $($meta.commit.Substring(0, 9)) (run $($meta.runId)): $($changes.Changed.Count) changed, $($changes.Added.Count) added, $($changes.Removed.Count) removed files, $($changes.Submodules.Count) moved submodules"
        $modified | Select-Object -First 40 | ForEach-Object { "  $_" }

        $shadowing = @(if ($changes.Added -or $changes.Submodules) { Get-ShadowingHeaders $changes.Added $changes.Submodules })
        if ($shadowing) {
            "New headers share a name with existing ones: $($shadowing -join ', ')"
            if ($Mode -eq 'onesync') { throw 'Such a header can change what any project includes. Run an incremental build.' }
            'Earlier results cannot be trusted, compiling everything.'
            Remove-Item -Recurse -Force $cache
            $changes = $null
        } else {
            Measure-Stage 'Setting file times' { Set-BaselineTimes $changes }.GetNewClosure()
        }
    }

    # natives come from the network and can change without a commit, OneSync does not use them
    if ($Mode -ne 'onesync') { Measure-Stage 'Running prebuild' { Invoke-RunPrebuild -Context $ctx }.GetNewClosure() }
    if ($env:RUST_WORKSPACES) { Measure-Stage 'Building Rust' { & "$PSScriptRoot\rust.ps1" }.GetNewClosure() }
    Measure-Stage 'Running premake' {
        Invoke-UpdateVersionFiles -Context $ctx -Versions $versions
        if (!$direct) { Invoke-RunPremake -Context $ctx -Tools $tools }
    }.GetNewClosure()
    if ($changes) {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $regenerated = @(Update-GeneratedTimes)
        $timings['Comparing generated files'] = [math]::Round($watch.Elapsed.TotalSeconds, 1)
        "Generated files that differ: $($regenerated.Count) $($regenerated -join ', ')"
    }

    $resources = $null
    $resourcesLog = "$env:TOOLS_DIR\system-resources.log"
    if ($Mode -ne 'onesync' -and !(Test-Path ext\system-resources\data\monitor)) {
        $resources = Start-Process cmd '/c build.cmd' -WorkingDirectory "$env:ROOT_REPO\ext\system-resources" -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $resourcesLog -RedirectStandardError "$resourcesLog.err"
        $null = $resources.Handle
    }

    $targets = @()
    $started = [datetime]::UtcNow
    if ($Mode -eq 'onesync') {
        $inSubmodules = @($changes.Submodules | ForEach-Object { [SourceTree]::List($env:ROOT_REPO, $_) })
        $targets = @(@($env:ONESYNC_PROJECT) + @(Get-ProjectsReading ($modified + $inSubmodules + $regenerated)) | Where-Object { $_ -and $_ -notin ($env:ONESYNC_IGNORED -split ' ') } | Select-Object -Unique)
        "Projects: $($targets -join ', ')"
        # a static library is also linked into DLLs that did not read the change themselves
        $libraries = @($targets | Where-Object { !(Test-Path "$($ctx.MSBuildOutput)\$_.dll") })
        if ($libraries) { throw "The change reaches $($libraries -join ', '), which other parts of the server contain too. Run an incremental build." }
        # as in cfxRunMSBuild.psm1
        $env:UseMultiToolTask = 'true'
        $env:EnforceProcessCountAcrossBuilds = 'true'
        $env:TargetPlatformVersion = '10.0.15063.0'
        Remove-Item Env:\platform -ErrorAction Ignore
        Measure-Stage 'Running MSBuild' {
            foreach ($project in $targets) {
                msbuild "$cache\build\server\windows\$project.vcxproj" -m -v:m -nr:False -nologo -p:Configuration=Release -p:Platform=x64 -p:PreferredToolArchitecture=x64 "-p:BuildProjectReferences=$(!$direct)"
                if ($LASTEXITCODE) { throw "MSBuild failed for $project" }
            }
        }.GetNewClosure()
    } else {
        Measure-Stage 'Running MSBuild' { Invoke-RunMSBuild -Context $ctx -Tools $tools }.GetNewClosure()
    }

    if ($env:ONESYNC_RUST_LIB) {
        $log = Get-ChildItem "$cache\build" -Recurse -Filter "$env:ONESYNC_PROJECT.lastbuildstate" | Select-Object -First 1
        if ((Get-Content -Raw "$($log.DirectoryName)\link.command.1.tlog") -notmatch 'onesync\.lib') { throw "$env:ONESYNC_PROJECT was linked without its Rust library" }
    }

    $objects = @(Get-ChildItem "$cache\build" -Recurse -Filter *.obj)
    $compiled = @($objects | Where-Object LastWriteTimeUtc -ge $started)
    $binaries = @(Get-ChildItem $ctx.MSBuildOutput -File | Where-Object Extension -in '.dll', '.exe')
    $linked = @($binaries | Where-Object LastWriteTimeUtc -ge $started)

    if ($resources) {
        $resources.WaitForExit()
        if ($resources.ExitCode) {
            Get-Content $resourcesLog, "$resourcesLog.err" -Tail 40
            throw 'Failed to build system resources'
        }
    }

    if ($Mode -eq 'onesync') {
        New-Item -ItemType Directory -Force $env:ROOT_PACKAGE | Out-Null
        Copy-Item "$($ctx.MSBuildOutput)\$env:ONESYNC_PROJECT.dll" $env:ROOT_PACKAGE
        $linked | Where-Object BaseName -notin ($env:ONESYNC_IGNORED -split ' ') | Copy-Item -Destination $env:ROOT_PACKAGE -Force
    } else {
        Measure-Stage 'Packing' {
            $tools.SevenZip = 'Move-PackedServer'
            Remove-Item -Recurse -Force $env:ROOT_PACKAGE -ErrorAction Ignore
            Invoke-PackServer -Context $ctx -Tools $tools

            # svadhesive is closed source and the server refuses to start while a listed component is missing
            $componentsPath = "$env:ROOT_PACKAGE\components.json"
            $components = Get-Content -Raw $componentsPath | ConvertFrom-Json | Where-Object { $_ -ne 'svadhesive' }
            ConvertTo-Json $components | Set-Content $componentsPath
            # data/redist/crt carries the 14.34 runtime, which crashes binaries built with a newer MSVC on startup
            $redist = (Get-Content "$($ctx.VSDir)\VC\Auxiliary\Build\Microsoft.VCRedistVersion.default.txt").Trim()
            Copy-Item "$($ctx.VSDir)\VC\Redist\MSVC\$redist\x64\Microsoft.VC143.CRT\*.dll" $env:ROOT_PACKAGE -ErrorAction Stop
        }.GetNewClosure()
    }
    if ($env:ONESYNC_RUST_LIB -and $Mode -ne 'onesync') {
        Measure-Stage 'Comparing Rust with C++' {
            # The test program loads the server's components, and exits with 0 and no output where it cannot find them.
            Copy-Item "$($ctx.MSBuildOutput)\CitiTest.exe" $env:ROOT_PACKAGE
            Push-Location $env:ROOT_PACKAGE
            $output = .\CitiTest.exe '[onesync-rust]' 2>&1 | Out-String
            Pop-Location
            Remove-Item "$env:ROOT_PACKAGE\CitiTest.exe"
            $output
            if ($output -notmatch 'All tests passed') { throw 'The comparison of the Rust and C++ parts of OneSync did not pass' }
        }.GetNewClosure()
    }
    [ordered]@{
        mode = $Mode; commit = $env:GITHUB_SHA; run = $env:GITHUB_RUN_ID; toolchain = $env:TOOLCHAIN
        baselineCommit = $meta.commit; baselineRun = $meta.runId; projects = $targets
    } | ConvertTo-Json | Set-Content "$env:ROOT_PACKAGE\build-info.json"

    Set-Output 'baseline-run' $meta.runId
    # an unchanged build has nothing new to keep, and a OneSync build only updated part of the state
    $save = $Mode -ne 'onesync' -and (!$changes -or $compiled -or $linked)
    if ($save) { Measure-Stage 'Recording build state' { Save-BuildState $env:TOOLCHAIN $buildId }.GetNewClosure() }
    Set-Output 'save' "$save".ToLower()

    $summary = @(
        "### $Mode build"
        ''
        '| | |'
        '|---|---|'
        "| Baseline | $(if ($changes) { "$($meta.commit.Substring(0, 9)), run $($meta.runId)" } else { 'none, compiled everything' }) |"
        "| Changed files | $(if ($changes) { $modified.Count } else { 'n/a' }) |"
        "| Compiled sources | $($compiled.Count) of $($objects.Count) ($([math]::Round(100 * (1 - $compiled.Count / [math]::Max(1, $objects.Count)), 1))% reused) |"
        "| Linked binaries | $($linked.Count) of $($binaries.Count)$(if ($linked.Count -and $linked.Count -le 8) { ": $($linked.Name -join ', ')" }) |"
        $timings.GetEnumerator() | ForEach-Object { "| $($_.Key) | $($_.Value)s |" }
    )
    $summary
    $summary >> $env:GITHUB_STEP_SUMMARY
} catch {
    Write-Output $_
    Write-Output $_.ScriptStackTrace
    Write-Output 'BUILD FAILED'
    exit 1
}
exit 0

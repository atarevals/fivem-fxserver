# The stages of code/tools/ci/build_server_windows.ps1 without its symbol upload,
# with system resources built alongside MSBuild.
using module ..\code\tools\ci\psm1\cfxBuildContext.psm1
using module ..\code\tools\ci\psm1\cfxBuildTools.psm1
using module ..\code\tools\ci\psm1\cfxGitlabSections.psm1
using module ..\code\tools\ci\psm1\cfxPackServer.psm1
using module ..\code\tools\ci\psm1\cfxRunMSBuild.psm1
using module ..\code\tools\ci\psm1\cfxRunPrebuild.psm1
using module ..\code\tools\ci\psm1\cfxRunPremake.psm1
using module ..\code\tools\ci\psm1\cfxUpdateVersionFiles.psm1
using module ..\code\tools\ci\psm1\cfxVersions.psm1

try {
    Set-Location $env:ROOT_REPO
    $env:CI_COMMIT_REF_NAME = if ($env:CIRCLE_BRANCH) { $env:CIRCLE_BRANCH } else { 'master' }
    $env:CI_COMMIT_SHA = $env:CIRCLE_SHA1
    $env:PATH = "C:\b\node-v22.24.0-win-x64;$env:PATH"
    $env:NODE_GYP_FORCE_PYTHON = py -3 -c 'import sys; print(sys.executable)'

    $ctx = Get-CfxBuildContext -RequireProductName
    $tools = Get-CfxBuildTools -Context $ctx
    $versions = Get-CfxVersions -Context $ctx
    $ctx.startBuild()

    # The image also has Visual Studio 2026, which the official setup step would pick
    $vs = & $tools.vswhere -version '[17.0,18.0)' -products Microsoft.VisualStudio.Product.Community -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (!$vs) { throw 'Visual Studio 2022 with C++ tools not found' }
    cmd /c "`"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul && set" | ForEach-Object {
        if ($_ -match '^(.*?)=(.*)$') { Set-Content "env:\$($matches[1])" $matches[2] }
    }
    $ctx.VSDir = $vs
    $ctx.PremakeVSVersion = 'vs2022'
    "Visual Studio: $vs, MSVC $env:VCToolsVersion, Node $(node --version), CPUs $env:NUMBER_OF_PROCESSORS"

    Invoke-LogSection 'Running prebuild' { Invoke-RunPrebuild -Context $ctx }.GetNewClosure()
    Invoke-LogSection 'Running premake' { Invoke-RunPremake -Context $ctx -Tools $tools }.GetNewClosure()
    Invoke-LogSection 'Updating version files' { Invoke-UpdateVersionFiles -Context $ctx -Versions $versions }.GetNewClosure()

    $resourcesLog = 'C:\b\system-resources.log'
    $resources = Start-Process cmd '/c build.cmd' -WorkingDirectory "$env:ROOT_REPO\ext\system-resources" -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput $resourcesLog -RedirectStandardError "$resourcesLog.err"
    $null = $resources.Handle

    Invoke-LogSection 'Running MSBuild' { Invoke-RunMSBuild -Context $ctx -Tools $tools }.GetNewClosure()

    $resources.WaitForExit()
    if ($resources.ExitCode) {
        Get-Content $resourcesLog, "$resourcesLog.err" -Tail 40
        throw 'Failed to build system resources'
    }

    Invoke-LogSection 'Packing server' { Invoke-PackServer -Context $ctx -Tools $tools }.GetNewClosure()
    $ctx.finishBuild()
} catch {
    Write-Output $_
    Write-Output 'BUILD FAILED'
    exit 1
}
exit 0

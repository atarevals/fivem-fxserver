# Carries MSBuild's incremental state between machines, like the persistent untracked files of upstream's GitLab runners.
#
# MSBuild decides what to rebuild from file times, but on a fresh runner every source is newer than the restored
# outputs. So the changes are found by content instead: git blobs and submodule commits against those of the restored
# build, and hashes for files the build itself generates. Then the outputs are moved past all sources (T), and what
# changed is moved past the outputs (T + 1s). Nobody edits files on a runner, so file times end up saying exactly
# what the contents say.

Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Threading.Tasks;

public static class SourceTree
{
    // Relative paths with forward slashes, without following links
    public static List<string> List(string root, string start)
    {
        var files = new List<string>();
        var pending = new Stack<string>();
        if (!string.IsNullOrEmpty(start) && Directory.Exists(Path.Combine(root, start))) pending.Push(start.TrimEnd('/'));
        while (pending.Count > 0)
        {
            var dir = pending.Pop();
            foreach (var entry in new DirectoryInfo(Path.Combine(root, dir)).EnumerateFileSystemInfos())
            {
                if ((entry.Attributes & FileAttributes.ReparsePoint) != 0 || entry.Name == ".git" || entry.Name == "node_modules") continue;
                var path = dir + "/" + entry.Name;
                if ((entry.Attributes & FileAttributes.Directory) == 0) files.Add(path); else pending.Push(path);
            }
        }
        return files;
    }

    public static ConcurrentDictionary<string, string> Hash(string root, IEnumerable<string> files)
    {
        var ids = new ConcurrentDictionary<string, string>();
        Parallel.ForEach(files, path =>
        {
            using (var stream = new FileStream(Path.Combine(root, path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            using (var sha = SHA256.Create())
                ids[path] = Convert.ToHexString(sha.ComputeHash(stream));
        });
        return ids;
    }

    public static void SetTime(string root, IEnumerable<string> files, DateTime time)
    {
        Parallel.ForEach(files, path =>
        {
            var full = Path.Combine(root, path);
            var attributes = File.GetAttributes(full);
            if ((attributes & FileAttributes.ReadOnly) != 0) File.SetAttributes(full, attributes & ~FileAttributes.ReadOnly);
            File.SetLastWriteTimeUtc(full, time);
        });
    }
}
'@

$SchemaVersion = 2
$HeaderPattern = '\.(h|hh|hpp|hxx|inl|inc|ipp|tcc|idl)$'
$Excluded = ':!.build-cache', ':!out', ':!ext/system-resources/data', ':!:**/node_modules/**'

$Root = $env:ROOT_REPO
$StateDir = "$Root\.build-cache\state"
$script:outputTime = $null

function Read-Table([string] $Name) {
    $table = [Collections.Generic.Dictionary[string, string]]::new()
    foreach ($line in [IO.File]::ReadAllLines("$StateDir\$Name")) {
        $key, $value = $line -split "`t", 2
        $table[$key] = $value
    }
    $table
}

function Write-Table([string] $Name, $Table) {
    [IO.File]::WriteAllLines("$StateDir\$Name", [string[]]@($Table.GetEnumerator() | ForEach-Object { "$($_.Key)`t$($_.Value)" }))
}

# Every path of the commit with its blob, or "commit <sha>" for a submodule
function Get-CommittedFiles {
    $table = [Collections.Generic.Dictionary[string, string]]::new()
    foreach ($line in git -C $Root -c core.quotepath=off ls-files -s) {
        $entry, $path = $line -split "`t", 2
        $mode, $sha, $null = $entry -split ' '
        $table[$path] = if ($mode -eq '160000') { "commit $sha" } else { $sha }
    }
    $table
}

function Get-SubmodulePaths([switch] $Missing) {
    (Get-CommittedFiles).GetEnumerator() | Where-Object { $_.Value.StartsWith('commit ') -and (Test-Path "$Root\$($_.Key)\.git") -ne $Missing } | ForEach-Object Key
}

# The generated files of the restored build, without those in submodules that this run did not check out
function Read-GeneratedFiles {
    $table = Read-Table 'generated.tsv'
    $missing = @(Get-SubmodulePaths -Missing | ForEach-Object { "$_/" })
    foreach ($path in @($table.Keys)) { foreach ($prefix in $missing) { if ($path.StartsWith($prefix)) { [void]$table.Remove($path); break } } }
    $table
}

# Files whose content is not the committed one: generated next to the sources, or rewritten by the build
function Get-GeneratedFiles {
    $files = [Collections.Generic.List[string]]::new()
    foreach ($path in git -C $Root -c core.quotepath=off ls-files --others -- $Excluded) { $files.Add($path) }
    foreach ($path in git -C $Root -c core.quotepath=off diff --name-only --ignore-submodules=all --diff-filter=d) { $files.Add($path) }
    $inSubmodules = Get-SubmodulePaths | ForEach-Object -ThrottleLimit 8 -Parallel {
        $sub = $_
        git -C "$using:Root\$sub" -c core.quotepath=off status --porcelain --ignored -uall --no-renames |
            Where-Object { $_ -notmatch '^.D|^D' } | ForEach-Object { "$sub/" + $_.Substring(3).Trim('"') }
    }
    foreach ($path in $inSubmodules) {
        if ($path -match '/node_modules/') { continue }
        if ($path.EndsWith('/')) { $files.AddRange([SourceTree]::List($Root, $path)) } else { $files.Add($path) }
    }
    [SourceTree]::Hash($Root, [string[]]@($files | Where-Object { Test-Path -LiteralPath "$Root\$_" -PathType Leaf } | Select-Object -Unique))
}

# Metadata of the restored state, or nothing if there is none this compiler can continue from
function Read-BuildState([string] $Toolchain) {
    if (!(Test-Path "$StateDir\meta.json")) { return }
    $meta = Get-Content -Raw "$StateDir\meta.json" | ConvertFrom-Json
    if ($meta.schema -eq $SchemaVersion -and $meta.toolchain -eq $Toolchain) { $meta }
}

# What the commit changed since the restored build. Needs no submodule checkout.
function Get-SourceChanges {
    $old = Read-Table 'committed.tsv'
    $new = Get-CommittedFiles
    $changes = [pscustomobject]@{ Changed = @(); Added = @(); Removed = @(); Submodules = @() }
    foreach ($entry in $new.GetEnumerator()) {
        $previous = $null
        if ($old.TryGetValue($entry.Key, [ref]$previous) -and $previous -eq $entry.Value) { continue }
        if ($entry.Value.StartsWith('commit ')) { $changes.Submodules += $entry.Key }
        elseif ($null -eq $previous) { $changes.Added += $entry.Key }
        else { $changes.Changed += $entry.Key }
    }
    $changes.Removed = @($old.Keys | Where-Object { !$new.ContainsKey($_) })
    $changes
}

# MSBuild shortens the folder name of long projects, only the lastbuildstate file carries all of it
function Get-LogProject([IO.DirectoryInfo] $Folder) {
    $state = $Folder.GetFiles('*.lastbuildstate')
    if (!$state) { throw "No project name in $Folder" }
    $state[0].BaseName
}

# Projects whose recorded compiles read one of these files. MSBuild uses the same logs to decide what to rebuild.
function Get-ProjectsReading([string[]] $Files) {
    if (!$Files) { return }
    $wanted = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($path in $Files) { [void]$wanted.Add([IO.Path]::GetFullPath("$Root\$path")) }
    # MultiToolTask names them Microsoft.Build.CPPTasks.CL.read.1.tlog
    $logs = @(Get-ChildItem "$Root\.build-cache\build" -Recurse -Filter '*CL.read*.tlog')
    if (!$logs) { throw 'The restored build has no compile logs, so affected projects cannot be determined' }
    # read as a whole, a file left open could not be updated by MSBuild
    $logs | Where-Object {
        $wanted.Overlaps([IO.File]::ReadAllLines($_.FullName))
    } | ForEach-Object { Get-LogProject $_.Directory } | Sort-Object -Unique
}

function Get-SubmodulesReadBy([string] $Project) {
    $paths = (Get-CommittedFiles).GetEnumerator() | Where-Object { $_.Value.StartsWith('commit ') } | ForEach-Object Key
    $prefixes = @{}
    foreach ($path in $paths) { $prefixes[$path] = [IO.Path]::GetFullPath("$Root\$path") + '\' }
    $read = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $folder = Get-ChildItem "$Root\.build-cache\build" -Recurse -Filter "$Project.lastbuildstate" | Select-Object -First 1 -ExpandProperty Directory
    if (!$folder) { throw "$Project was never built" }
    foreach ($log in $folder.GetFiles('*.read*.tlog')) {
        foreach ($line in [IO.File]::ReadAllLines($log.FullName)) { if ($line.StartsWith($Root, 'OrdinalIgnoreCase')) { [void]$read.Add($line) } }
    }
    $paths | Where-Object { $prefix = $prefixes[$_]; [Linq.Enumerable]::Any($read, [Func[string, bool]] { param($line) $line.StartsWith($prefix, 'OrdinalIgnoreCase') }) }
}

# Whether only the OneSync project reads what changed, leaving out projects this build never ships, and no project definition changed.
# Then its own submodules are enough, everything else comes from the restored build.
function Test-OneSyncOnly($Changes, [string] $Project, [string[]] $Ignored) {
    if ($Changes.Added -or $Changes.Removed -or $Changes.Submodules) { return $false }
    if ($Changes.Changed -match '(\.lua|component\.json|\.rc|\.idl)$') { return $false }
    !(Get-ProjectsReading $Changes.Changed | Where-Object { $_ -ne $Project -and $_ -notin $Ignored })
}

# Makes the restored outputs newer than every unchanged source and older than every changed one.
# Call when all sources are checked out and before anything generates files.
function Set-BaselineTimes($Changes) {
    $generated = Read-GeneratedFiles
    foreach ($path in $generated.Keys) {
        # A committed file is already there, and must not be replaced by what an older build made of it.
        $target = "$Root\$path"
        if ((Test-Path -LiteralPath $target) -or !(Test-Path -LiteralPath "$StateDir\generated\$path")) { continue }
        New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
        Copy-Item -LiteralPath "$StateDir\generated\$path" $target
    }
    $script:outputTime = [datetime]::UtcNow
    $outputs = @('.build-cache/build', '.build-cache/bin', '.build-cache/cargo' | ForEach-Object { [SourceTree]::List($Root, $_) })
    $outputs += @($generated.Keys | Where-Object { Test-Path -LiteralPath "$Root\$_" -PathType Leaf })
    [SourceTree]::SetTime($Root, [string[]]$outputs, $script:outputTime)

    $new = @($Changes.Changed) + @($Changes.Added) + @($Changes.Submodules | ForEach-Object { [SourceTree]::List($Root, $_) })
    $new = @($new | Where-Object { $_ -and (Test-Path -LiteralPath "$Root\$_" -PathType Leaf) })
    if ($new) { [SourceTree]::SetTime($Root, [string[]]$new, $script:outputTime.AddSeconds(1)) }
    Start-Sleep -Milliseconds 1500
}

# Generators rewrite files even if the result is the same. Call after the last of them, returns what really changed.
function Update-GeneratedTimes {
    $old = Read-GeneratedFiles
    $new = Get-GeneratedFiles
    $same = [Collections.Generic.List[string]]::new()
    $changed = [Collections.Generic.List[string]]::new()
    foreach ($entry in $new.GetEnumerator()) {
        $previous = $null
        if ($old.TryGetValue($entry.Key, [ref]$previous) -and $previous -eq $entry.Value) { $same.Add($entry.Key) } else { $changed.Add($entry.Key) }
    }
    # generated before, back to the committed content now
    foreach ($path in $old.Keys) { if (!$new.ContainsKey($path) -and (Test-Path -LiteralPath "$Root\$path" -PathType Leaf)) { $changed.Add($path) } }
    [SourceTree]::SetTime($Root, $same, $script:outputTime)
    [SourceTree]::SetTime($Root, $changed, [datetime]::UtcNow)
    $changed
}

# A new header can hide an older one of the same name, and no dependency log mentions a file that did not exist.
function Get-ShadowingHeaders([string[]] $Added, [string[]] $Submodules) {
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $known = [Collections.Generic.HashSet[string]]::new([IO.File]::ReadAllLines("$StateDir\headers.txt"))
    foreach ($path in $known) { [void]$names.Add([IO.Path]::GetFileName($path)) }
    $candidates = @($Added) + @($Submodules | ForEach-Object { [SourceTree]::List($Root, $_) })
    $candidates | Where-Object { $_ -match $HeaderPattern -and !$known.Contains($_) -and $names.Contains([IO.Path]::GetFileName($_)) }
}

function Save-BuildState([string] $Toolchain, [string] $BuildId) {
    $oldCommitted = if (Test-Path "$StateDir\committed.tsv") { Read-Table 'committed.tsv' } else { @{} }
    $oldHeaders = if (Test-Path "$StateDir\headers.txt") { [IO.File]::ReadAllLines("$StateDir\headers.txt") } else { @() }
    $committed = Get-CommittedFiles
    $generated = Get-GeneratedFiles

    # listing all submodules is slow, so keep the lists of those that did not move
    $headers = [Collections.Generic.List[string]]::new()
    foreach ($entry in $committed.GetEnumerator()) {
        if (!$entry.Value.StartsWith('commit ')) { if ($entry.Key -match $HeaderPattern) { $headers.Add($entry.Key) }; continue }
        $sub = "$($entry.Key)/"
        if ($oldHeaders -and $oldCommitted[$entry.Key] -eq $entry.Value) { continue }
        foreach ($path in [SourceTree]::List($Root, $sub)) { if ($path -match $HeaderPattern) { $headers.Add($path) } }
    }
    $kept = @($committed.GetEnumerator() | Where-Object { $oldHeaders -and $_.Value.StartsWith('commit ') -and $oldCommitted[$_.Key] -eq $_.Value } | ForEach-Object { "$($_.Key)/" })
    if ($kept) {
        $keptSet = [Collections.Generic.HashSet[string]]::new([string[]]$kept)
        foreach ($path in $oldHeaders) {
            for ($i = $path.IndexOf('/'); $i -ge 0; $i = $path.IndexOf('/', $i + 1)) {
                if ($keptSet.Contains($path.Substring(0, $i + 1))) { $headers.Add($path); break }
            }
        }
    }
    foreach ($path in $generated.Keys) { if ($path -match $HeaderPattern) { $headers.Add($path) } }

    Remove-Item -Recurse -Force $StateDir -ErrorAction Ignore
    New-Item -ItemType Directory -Force $StateDir | Out-Null
    Write-Table 'committed.tsv' $committed
    Write-Table 'generated.tsv' $generated
    [IO.File]::WriteAllLines("$StateDir\headers.txt", [string[]]@($headers | Select-Object -Unique))
    foreach ($path in $generated.Keys) {
        if ($committed.ContainsKey($path)) { continue }
        New-Item -ItemType Directory -Force (Split-Path "$StateDir\generated\$path") | Out-Null
        Copy-Item -LiteralPath "$Root\$path" "$StateDir\generated\$path"
    }
    [ordered]@{
        schema = $SchemaVersion; toolchain = $Toolchain; buildId = $BuildId
        commit = $env:GITHUB_SHA; runId = $env:GITHUB_RUN_ID
    } | ConvertTo-Json | Set-Content "$StateDir\meta.json"
}

Export-ModuleMember -Function Read-BuildState, Get-SourceChanges, Get-ProjectsReading, Get-SubmodulesReadBy, Test-OneSyncOnly, Set-BaselineTimes, Update-GeneratedTimes, Get-ShadowingHeaders, Save-BuildState

# Publish or roll back a committed doc-dev release. No project data or trust writes.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Revision,
    [string]$FromRevision,
    [string]$CodexHome = $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }),
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repository = (Resolve-Path -LiteralPath "$PSScriptRoot/..").ProviderPath
$dest = (Resolve-Path -LiteralPath $CodexHome).ProviderPath
$target = Join-Path $dest 'skills/doc-dev'
$configPath = Join-Path $dest 'hooks.json'

function Get-Release([string]$Ref) {
    if ($Ref -notmatch '^(HEAD|v[0-9]+(\.[0-9]+){1,2}|[a-f0-9]{7,64})$') { throw 'Use HEAD, a version tag or commit hash.' }
    $commit = git -C $repository rev-parse --verify "$Ref^{commit}"
    if ($LASTEXITCODE) { throw "Unknown revision $Ref" }
    $listing = git -C $repository ls-tree -r $commit -- skills/doc-dev/
    if ($LASTEXITCODE) { throw 'Cannot read release tree.' }
    $files = @{}
    foreach ($line in $listing) {
        if ($line -cnotmatch '^100644 blob ([a-f0-9]+)\tskills/doc-dev/([A-Za-z0-9_./-]+)$') { throw "Unexpected release entry $line" }
        $files[$Matches[2]] = $Matches[1]
    }
    if (!$files.ContainsKey('SKILL.md')) { throw 'Incomplete release.' }
    $example = git -C $repository show "$($commit):config/hooks.example.json"
    if ($LASTEXITCODE) { throw 'Missing hook template.' }
    $rules = (($example -join [Environment]::NewLine).Replace('YOUR_CODEX_HOME',$dest.Replace('\','/')) | ConvertFrom-Json -AsHashtable).hooks
    return @{ commit=$commit; files=$files; rules=$rules }
}
function Assert-PlainPath([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Refusing linked path $Path" }
}
function Get-LocalHash([string]$Path) {
    if (!(Test-Path -LiteralPath $Path)) { return }
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Expected a regular file at $Path" }
    $hash = git -C $repository hash-object --no-filters -- $Path
    if ($LASTEXITCODE) { throw "Cannot hash $Path" }
    return $hash
}
function Remove-InstallTemp([string]$Path) {
    if (!$Path) { return }
    try {
        if ([IO.File]::Exists($Path)) { Remove-Item -LiteralPath $Path -ErrorAction Stop }
    } catch { [Console]::Error.WriteLine("doc-dev: could not delete temporary install file $Path. $($_.Exception.Message)") }
}
function Close-InstallStream($Stream, [string]$Path) {
    if (!$Stream) { return }
    try { $Stream.Dispose() }
    catch { [Console]::Error.WriteLine("doc-dev: could not release temporary install file $Path. $($_.Exception.Message)") }
}
function Close-InstallExport($Process) {
    try {
        if (!$Process.HasExited) {
            $Process.Kill($true)
            if (!$Process.WaitForExit(1500)) { throw 'Git export process did not stop.' }
        }
    } catch { [Console]::Error.WriteLine("doc-dev: could not stop git export. $($_.Exception.Message)") }
    try { $Process.Dispose() }
    catch { [Console]::Error.WriteLine("doc-dev: could not release git export. $($_.Exception.Message)") }
}
function Write-ReleaseFile([string]$Path,[string]$Blob,[string]$OldHash) {
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    $tmp = "$Path.$([guid]::NewGuid()).tmp"
    $stream = [IO.File]::Open($tmp,'CreateNew','Write','None')
    try {
        $p = [Diagnostics.ProcessStartInfo]::new()
        $p.FileName = 'git'
        $p.WorkingDirectory = $repository
        $p.Arguments = "cat-file blob $Blob"
        $p.UseShellExecute = $false
        $p.CreateNoWindow = $true
        $p.RedirectStandardOutput = $true
        $gitProcess = [Diagnostics.Process]::Start($p)
        try {
            $gitProcess.StandardOutput.BaseStream.CopyTo($stream)
            $gitProcess.WaitForExit()
            if ($gitProcess.ExitCode) { throw "Cannot extract $Blob" }
        } finally { Close-InstallExport $gitProcess }
        $stream.Dispose()
        $stream = $null
        $actual = Get-LocalHash $tmp
        if ($actual -ne $Blob) { throw "Bad export of $Path ($actual vs $Blob)" }
        $current = Get-LocalHash $Path
        if ("$current" -ne "$OldHash") { throw "Content changed at $Path ($current vs $OldHash)" }
        [IO.File]::Move($tmp,$Path,$true)
        $tmp = $null
    } finally {
        Close-InstallStream $stream $tmp
        Remove-InstallTemp $tmp
    }
}

$release = Get-Release $Revision
$prior = if ($FromRevision) { Get-Release $FromRevision } else { @{ commit=$null; files=@{}; rules=@{} } }
Assert-PlainPath $dest
Assert-PlainPath $configPath
$changes = @()
$names = @($release.files.Keys) + @($prior.files.Keys) | Sort-Object -Unique
foreach ($name in $names) {
    $path = $dest
    foreach ($piece in ("skills/doc-dev/$name" -split '/')) {
        if ($piece -in '', '.', '..') { throw 'Unsafe release path.' }
        $path = Join-Path $path $piece
        Assert-PlainPath $path
    }
    $before = Get-LocalHash $path
    if ($before -eq $release.files[$name]) { continue }
    if ($before -and $before -ne $prior.files[$name]) { throw "Local edit or unknown file at $path. Reconcile it first." }
    $changes += @{path=$path; old=$before; blob=$release.files[$name]}
}

# Preserve unrelated groups, handlers and user settings. Only identical known rules are replaceable.
$oldConfig = if (Test-Path -LiteralPath $configPath) { [IO.File]::ReadAllText($configPath) } else { '{}' }
$config = $oldConfig | ConvertFrom-Json -AsHashtable -DateKind String
if ($config -isnot [Collections.IDictionary]) { throw 'Invalid hooks.json' }
if (!$config.Contains('hooks')) { $config.hooks = [ordered]@{} }
if ($config.hooks -isnot [Collections.IDictionary]) { throw 'Invalid hooks configuration' }
foreach ($hookEventName in 'SessionStart','PreCompact') {
    $groups = @()
    if ($config.hooks.Contains($hookEventName)) {
        foreach ($group in $config.hooks[$hookEventName]) {
            $keep = @()
            foreach ($handler in $group.hooks) {
                if ($handler['command'] -notmatch '[/\\]doc-dev[/\\]') { $keep += $handler; continue }
                $known = $false
                foreach ($version in $prior,$release) {
                    if (!$version.rules.Contains($hookEventName)) { continue }
                    $rule = $version.rules[$hookEventName][0]
                    $expected = $rule.hooks[0]
                    if ($group['matcher'] -cne $rule.matcher -or $group.Count -ne 2 -or $handler.Count -ne $expected.Count) { continue }
                    $different = @($expected.Keys | Where-Object { $handler[$_] -cne $expected[$_] })
                    if (!$different.Count) { $known = $true }
                }
                if (!$known) { throw "Unrecognized doc-dev handler in $hookEventName. Review before changing it." }
            }
            if ($keep.Count) { $group.hooks = $keep; $groups += $group }
        }
    }
    if ($release.rules.Contains($hookEventName)) { $groups += $release.rules[$hookEventName] }
    if ($groups.Count) { $config.hooks[$hookEventName]=$groups } else { $config.hooks.Remove($hookEventName) }
}
$newConfig = ($config | ConvertTo-Json -Depth 100) + [Environment]::NewLine
$hooksChanged = $oldConfig -cne $newConfig
if (!$CheckOnly) {
    try {
        foreach ($file in $changes) {
            if ($file.blob) { Write-ReleaseFile -Path $file.path -Blob $file.blob -OldHash $file.old }
        }
        $tmp = "$configPath.$([guid]::NewGuid()).tmp"
        $bytes = [Text.Encoding]::UTF8.GetBytes($newConfig)
        $stream = [IO.File]::Open($tmp,'CreateNew','Write','None')
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Dispose()
            $stream = $null
            $now = if (Test-Path -LiteralPath $configPath) { [IO.File]::ReadAllText($configPath) } else { '{}' }
            if ($now -cne $oldConfig) { throw 'hooks.json changed during deployment.' }
            if ($hooksChanged) {
                [IO.File]::Move($tmp,$configPath,$true)
                $tmp = $null
            }
        } finally {
            Close-InstallStream $stream $tmp
            Remove-InstallTemp $tmp
        }
        foreach ($file in $changes) {
            if (!$file.blob) {
                if ((Get-LocalHash $file.path) -ne $file.old) { throw "Changed file $($file.path)" }
                Remove-Item -LiteralPath $file.path
            }
        }
        foreach ($name in $release.files.Keys) {
            if ((Get-LocalHash (Join-Path $target $name)) -ne $release.files[$name]) { throw "Installation mismatch $name" }
        }
    } catch {
        $fromOption = if ($prior.commit) { " -FromRevision $($prior.commit)" } else { '' }
        try {
            [Console]::Error.WriteLine(
                "doc-dev: installation under '$dest' may be partially updated. Pause use of this installation. " +
                "Resolve the failure, then rerun this installer with the same -CodexHome and fixed revisions " +
                "-Revision $($release.commit)$fromOption. Run with -CheckOnly first, then apply and verify the files and Hooks.")
        } catch {
            # Preserve the installation error if the diagnostic stream is unavailable.
        }
        throw
    }
}
[ordered]@{commit=$release.commit;directory=$target;checkOnly=[bool]$CheckOnly;files=$release.files.Count
    changes=$changes.Count;hooksChanged=$hooksChanged;events=@($release.rules.Keys)} | ConvertTo-Json -Compress

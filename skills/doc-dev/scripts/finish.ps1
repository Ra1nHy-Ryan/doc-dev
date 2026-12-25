# Finalize a verified completed checkpoint. Never infer delivery from a missing file.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TaskId,
    [Parameter(Mandatory)][long]$ExpectedRevision,
    [Parameter(Mandatory)][string]$ExpectedContentHash
)
. "$PSScriptRoot/hook-common.ps1"
. "$PSScriptRoot/snapshot-common.ps1"

function Assert-Completion($Root, $TaskId, $ExpectedRevision, $ExpectedContentHash) {
    $current = Get-DocState $root $TaskId
    if ($current.status -cne 'completed' -or $current.revision -ne $ExpectedRevision -or
        $current.contentHash -cne $ExpectedContentHash) { throw 'Expected completed STATE changed. Reconcile before finish.' }
}

function Assert-NoOtherUser($Root, $TaskId, $Thread) {
    $sessions = Get-DocPath $root '.doc-dev/sessions'
    if (!(Test-Path -LiteralPath $sessions)) { return }
    foreach ($file in Get-ChildItem -LiteralPath $sessions -Filter '*.json' -Force) {
        try { $owner = Get-DocBinding $root $file.BaseName }
        catch {
            throw "Cannot verify .doc-dev/sessions/$($file.Name) (possibly legacy or damaged). $($_.Exception.Message) Cleanup stopped. Check session ownership and retained files, then retry finish only."
        }
        if ($owner -and $owner.taskId -eq $TaskId -and $file.BaseName -cne $thread) {
            throw "Another session still uses this task: $($file.Name)"
        }
    }
}

function Remove-CompletionRuntime($Root, $TaskId, $Thread, $ExpectedRevision, $Removed) {
    $directory = Get-DocPath $root '.doc-dev/runtime'
    if (!(Test-Path -LiteralPath $directory)) { return }
    foreach ($entry in Get-ChildItem -LiteralPath $directory -Force) {
        if ($entry.Name -cnotmatch '\A([A-Za-z0-9_-]+)\.json(?:\.[0-9a-f-]{36}\.claimed)?\z') { continue }
        $id = $Matches[1]
        $relative = ".doc-dev/runtime/$($entry.Name)"
        $path = Get-DocPath $root $relative
        # A prior thread may have switched tasks. Never touch its new binding or record.
        if ($id -cne $thread) {
            try { $candidate = (Read-DocFile $path 8192).text | ConvertFrom-Json -AsHashtable -Depth 5 }
            catch { continue }
            if ($candidate['task'] -cne $TaskId) { continue }
        }
        $token = if ($id -cne $thread) { Enter-DocBindingPublication $root $id }
        try {
            if (Get-DocBinding $root $id) { throw "Thread rebound. Retained $relative" }
            if (!(Test-Path -LiteralPath $path)) { continue }
            # Unbind may already have succeeded on an earlier attempt. Validate
            # ownership from the record itself, independent of binding age.
            $record = Read-DocRuntimeRecord $path $root $id $TaskId
            if ($record.revision -gt $ExpectedRevision) { throw "Newer runtime: $relative" }
            Remove-Item -LiteralPath $path -ErrorAction Stop
            $removed.Add($relative)
        } catch { throw "Retained $relative. $($_.Exception.Message)" }
        finally { Close-DocResource $token }
    }
}

$root = (Get-Location).ProviderPath
$thread = $env:CODEX_THREAD_ID
$relativeTask = ".doc-dev/tasks/$TaskId"
$removed = [Collections.Generic.List[string]]::new()
$retained = [Collections.Generic.List[object]]::new()
Assert-Completion -Root $root -TaskId $TaskId -ExpectedRevision $ExpectedRevision -ExpectedContentHash $ExpectedContentHash
$publication = $null
$guard = Enter-DocTaskLock $root $TaskId -ExistingOnly -Retire
try {
    Assert-Completion -Root $root -TaskId $TaskId -ExpectedRevision $ExpectedRevision -ExpectedContentHash $ExpectedContentHash
    $step = '.doc-dev'
    try {
        Assert-DocUntrackedDirectory -GitRoot (Get-DocGitRoot $root) -Directory (Get-DocPath $root $step)
        $step = '.doc-dev/sessions'
        Assert-NoOtherUser -Root $root -TaskId $TaskId -Thread $thread
        if ($thread) {
            $step = ".doc-dev/sessions/$thread.json"
            $publication = Enter-DocBindingPublication $root $thread
            $binding = Get-DocBinding $root $thread
            if ($binding) {
                if ($binding.taskId -cne $TaskId) { throw 'Thread bound to another task.' }
                Remove-DocBinding $root $binding
                $removed.Add($step)
            }
        }
        $step = '.doc-dev/runtime'
        Remove-CompletionRuntime -Root $root -TaskId $TaskId -Thread $thread -ExpectedRevision $ExpectedRevision -Removed $removed
        $step = ".doc-dev/snapshots/$TaskId"
        $snapshots = Remove-DocCompletedSnapshots $root $TaskId
        foreach ($path in $snapshots.removed) { $removed.Add($path) }
        foreach ($keep in $snapshots.retained) { $retained.Add($keep) }
        $step = $relativeTask
        $directory = Get-DocPath $root $relativeTask
        foreach ($entry in Get-ChildItem -LiteralPath $directory -Force) {
            if ($entry.Name -cnotin 'STATE.md','state.lock') {
                $retained.Add(@{path="$relativeTask/$($entry.Name)";reason='Unrecognized task file'})
            }
        }
        if (!$retained.Count) {
            Assert-NoOtherUser -Root $root -TaskId $TaskId -Thread $thread
            if ($thread -and (Get-DocBinding $root $thread)) { throw 'Session changed during finish.' }
            Assert-Completion -Root $root -TaskId $TaskId -ExpectedRevision $ExpectedRevision -ExpectedContentHash $ExpectedContentHash
            if ($guard.Length) { throw 'Unexpected nonempty state.lock.' }
            $lockPath = Get-DocPath $root "$relativeTask/state.lock"
            Remove-Item -LiteralPath (Get-DocPath $root "$relativeTask/STATE.md") -ErrorAction Stop
            $removed.Add("$relativeTask/STATE.md")
            # Unlink while this handle still excludes other readers/writers.
            [IO.File]::Delete($lockPath)
            $removed.Add("$relativeTask/state.lock")
        }
    } catch { $retained.Add(@{path=$step;reason=$_.Exception.Message}) }
} finally {
    Close-DocResource $guard
    Close-DocResource $publication
}

if (!$retained.Count) {
    try {
        # Non-recursive by construction, including when a new task just appeared.
        [IO.Directory]::Delete((Get-DocPath $root $relativeTask), $false)
        $removed.Add($relativeTask)
    } catch { $retained.Add(@{path=$relativeTask;reason=$_.Exception.Message}) }
}
[ordered]@{ task=$TaskId; status='completed'; revision=$ExpectedRevision
    removed=$removed; retained=$retained } | ConvertTo-Json -Depth 5 -Compress

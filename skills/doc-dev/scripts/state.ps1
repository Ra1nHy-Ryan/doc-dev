[CmdletBinding()]
param(
    [Parameter(Mandatory, Position=0)][ValidateSet('read','list','save')][string]$Action,
    [string]$TaskId,
    [AllowEmptyString()][string]$Body,
    [ValidateSet('active','paused','blocked','completed', IgnoreCase=$false)][string]$Status,
    [ValidateSet('explore','plan','develop', IgnoreCase=$false)][string]$Phase,
    [string]$Title,
    [ValidateRange(0, 9223372036854775806)][long]$ExpectedRevision,
    [ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedContentHash,
    [switch]$Reopen
)
. "$PSScriptRoot/common.ps1"

function Get-DocTaskList([string]$Root) {
    $directory = Get-DocPath $Root '.doc-dev/tasks'
    $issues = [Collections.Generic.List[object]]::new()
    $tasks = @(
        if (Test-Path -LiteralPath $directory) {
            if (!(Test-Path -LiteralPath $directory -PathType Container)) { throw 'Expected a local tasks directory.' }
            foreach ($entry in Get-ChildItem -LiteralPath $directory -Directory -Force) {
                try {
                    $state = Get-DocState $Root $entry.Name
                    [ordered]@{
                        task = $state.task; title = $state.title; status = $state.status
                        phase = $state.phase; updated = $state.updated
                    }
                } catch {
                    $issues.Add([ordered]@{ task = $entry.Name; message = $_.Exception.Message })
                }
            }
        }
    )
    [ordered]@{
        tasks = @($tasks | Sort-Object { $_.status -ceq 'completed' }, { $_.task })
        issues = $issues
    }
}

function Assert-DocSaveBinding([string]$Root, [string]$Task) {
    if (!$env:CODEX_THREAD_ID) { return }
    $binding = Get-DocBinding $Root $env:CODEX_THREAD_ID
    if ($binding -and $binding.taskId -cne $Task) { throw 'Another task is bound. Verify the target before saving.' }
}

function Write-DocSaveResult($State, [string]$Result) {
    [ordered]@{
        result = $Result; task = $State.task; status = $State.status; phase = $State.phase
        revision = $State.revision; updated = $State.updated; contentHash = $State.contentHash
    } | ConvertTo-Json -Compress
}

function New-DocStateBytes([string]$Task, [string]$Heading, [string]$Text,
                           [string]$Lifecycle, [string]$Stage, [long]$Revision) {
    $metadata = [ordered]@{
        task = $Task; status = $Lifecycle; phase = $Stage; revision = $Revision
        updated = [DateTimeOffset]::Now.ToString('o')
    } | ConvertTo-Json -Compress
    $content = @("# $Heading", '', '```json', $metadata, '```', '', $Text) -join "`n"
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    if ($utf8.GetByteCount($content) -gt 16384) { throw 'Oversized STATE (limit 16384 bytes)' }
    return ,$utf8.GetBytes($content)
}

$root = (Get-Location).ProviderPath
if ($Action -ne 'save') {
    foreach ($key in 'Body','Status','Phase','Title','ExpectedRevision','ExpectedContentHash','Reopen') {
        if ($PSBoundParameters.ContainsKey($key)) { throw "Use $key only with save." }
    }
    if ($Action -eq 'list') {
        if ($PSBoundParameters.ContainsKey('TaskId')) { throw 'List operates on the current project.' }
        Get-DocTaskList $root | ConvertTo-Json -Depth 4 -Compress
    } else {
        Get-DocState $root $TaskId | ConvertTo-Json -Compress
    }
    return
}

Assert-DocId $TaskId
if (!$PSBoundParameters.ContainsKey('Body') -or !$PSBoundParameters.ContainsKey('ExpectedRevision')) {
    throw 'Save requires Body and ExpectedRevision.'
}
$creating = $ExpectedRevision -eq 0
if ($creating) {
    if (!$Status -or !$Phase -or $ExpectedContentHash -or $Reopen) {
        throw 'New tasks require Status, Phase and revision zero without a prior hash or Reopen.'
    }
    if (!$PSBoundParameters.ContainsKey('Title')) { $Title = $TaskId }
    if ([string]::IsNullOrWhiteSpace($Title) -or $Title -match '[\r\n]') { throw 'Expected a single-line title.' }
    $Title = $Title.Trim()
    # Reject an invalid first checkpoint before creating a visible task directory.
    $bytes = New-DocStateBytes $TaskId $Title $Body $Status $Phase 1
} elseif (!$ExpectedContentHash -or $PSBoundParameters.ContainsKey('Title')) {
    throw 'Updates require ExpectedContentHash and inherit the original title.'
}

Assert-DocSaveBinding $root $TaskId
$relative = ".doc-dev/tasks/$TaskId"
$target = Get-DocPath $root "$relative/STATE.md"
if (!$creating -and !(Test-Path -LiteralPath $target -PathType Leaf)) { throw 'Missing STATE for update.' }
$directory = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
if ((Get-Item -LiteralPath $directory.FullName -Force).Name -cne $TaskId) { throw 'STATE task directory case mismatch' }
$lockPath = Get-DocPath $root "$relative/state.lock"
try { $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
catch [IO.IOException] { throw 'Cannot acquire the task STATE lock. Check other writers and retry.' }
try {
    Assert-DocSaveBinding $root $TaskId
    $target = Get-DocPath $root "$relative/STATE.md"
    if ($creating) {
        if (Test-Path -LiteralPath $target) { throw 'Task already has a STATE. Read and reconcile.' }
    } else {
        $current = Get-DocState $root $TaskId
        if ($current.revision -ne $ExpectedRevision) { throw 'STATE revision conflict. Read and reconcile.' }
        if ($current.contentHash -ne $ExpectedContentHash) { throw 'STATE content conflict. Read and reconcile.' }
        $Title = $current.title
        if (!$Status) { $Status = $current.status }
        if (!$Phase) { $Phase = $current.phase }
        if ($Reopen -and ($current.status -ne 'completed' -or $Status -ne 'active')) {
            throw 'Reopen requires a completed task and active target status.'
        }
        if ($current.status -eq 'completed' -and $Status -ne 'completed' -and !$Reopen) {
            throw 'Reopen only on explicit user instruction.'
        }
        if ($Status -ceq $current.status -and $Phase -ceq $current.phase -and
            [string]::Equals($Body, $current.body, [StringComparison]::Ordinal)) {
            Write-DocSaveResult $current 'no-changes'
            return
        }
        $bytes = New-DocStateBytes $TaskId $Title $Body $Status $Phase ($ExpectedRevision + 1)
    }

    $temporary = Get-DocPath $root "$relative/.STATE.$([guid]::NewGuid()).tmp"
    $owned = $false
    try {
        $stream = [IO.File]::Open($temporary, 'CreateNew', 'Write', 'None')
        $owned = $true
        try {
            $stream.Write($bytes, 0, $bytes.Length)
        } finally { $stream.Dispose() }
        $validated = Read-DocState $temporary $TaskId
        $target = Get-DocPath $root "$relative/STATE.md"
        if (!$creating -and (Read-DocFile $target 16384).contentHash -ne $ExpectedContentHash) {
            throw 'STATE changed during save. Read and reconcile.'
        }
        [IO.File]::Move($temporary, $target, !$creating)
        $owned = $false
        $saved = Get-DocState $root $TaskId
        if ($saved.contentHash -ne $validated.contentHash) { throw 'STATE changed before save verification' }
        Write-DocSaveResult $saved 'saved'
    } finally {
        if ($owned) { Remove-Item -LiteralPath $temporary -ErrorAction Continue }
    }
} finally { $lock.Dispose() }

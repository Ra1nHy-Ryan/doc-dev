[CmdletBinding(DefaultParameterSetName = 'Read')]
param(
    [Parameter(Mandatory, Position = 0, ParameterSetName = 'Read')][ValidateSet('read')][string]$Read,
    [Parameter(Mandatory, Position = 0, ParameterSetName = 'Save')][ValidateSet('save')][string]$Save,
    [Parameter(Mandatory)][string]$TaskId,
    [Parameter(Mandatory, ParameterSetName = 'Save')][string]$CandidatePath,
    [Parameter(Mandatory, ParameterSetName = 'Save')][ValidateRange(0, 9223372036854775806)][long]$ExpectedRevision,
    [Parameter(ParameterSetName = 'Save')][string]$ExpectedContentHash,
    [Parameter(ParameterSetName = 'Save')][switch]$UpgradeLegacy,
    [Parameter(ParameterSetName = 'Save')][switch]$Reopen
)
. "$PSScriptRoot/common.ps1"

$root = (Get-Location).ProviderPath
Assert-DocId $TaskId
if ($PSCmdlet.ParameterSetName -eq 'Read') {
    Get-DocState $root $TaskId | ConvertTo-Json -Compress
    return
}

$candidateSource = (Resolve-Path -LiteralPath $CandidatePath).ProviderPath
$candidate = Read-DocState $candidateSource $TaskId
if ($candidate.legacy -or $candidate.revision -ne ($ExpectedRevision + 1)) {
    throw 'Candidate must use schema 2 with revision equal to ExpectedRevision plus one'
}

# Keep the lock file so all callers lock the same file even if one is waiting.
$lockPath = Get-DocPath $root ".doc-dev/locks/$TaskId.lock"
$null = [IO.Directory]::CreateDirectory((Split-Path -Parent $lockPath))
try { $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
catch [IO.IOException] { throw 'Cannot acquire the task STATE lock. Check other writers and retry.' }
try {
    $target = Get-DocPath $root "docs/tasks/$TaskId/STATE.md"
    $current = $null
    if (Test-Path -LiteralPath $target) { $current = Get-DocState $root $TaskId }
    $currentRevision = if ($null -eq $current) { 0 } else { $current.revision }
    if ($currentRevision -ne $ExpectedRevision) { throw 'STATE revision conflict. Read the latest state and reconcile.' }
    if ($ExpectedContentHash -and ($null -eq $current -or $current.contentHash -ne $ExpectedContentHash)) {
        throw 'STATE content conflict. Read the latest state and reconcile.'
    }
    if ($null -ne $current -and $current.legacy) {
        if (!$UpgradeLegacy -or !$ExpectedContentHash) {
            throw 'Legacy STATE upgrade requires UpgradeLegacy and the ExpectedContentHash from a fresh read'
        }
    } elseif ($UpgradeLegacy) {
        throw 'UpgradeLegacy requires an existing legacy STATE'
    }
    if ($null -ne $current -and $current.status -ceq 'completed' -and $candidate.status -cne 'completed' -and !$Reopen) {
        throw 'A completed task can be reopened only on explicit user instruction'
    }
    if ($Reopen -and ($null -eq $current -or $current.status -cne 'completed')) {
        throw 'Reopen requires a completed task'
    }

    Assert-DocStateDocs $root $candidate
    $taskDirectory = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
    if ((Get-Item -LiteralPath $taskDirectory.FullName).Name -cne $TaskId) { throw 'STATE task directory case mismatch' }
    $temporary = Get-DocPath $root "docs/tasks/$TaskId/.STATE.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($temporary, $candidate.text, [Text.UTF8Encoding]::new($false, $true))
        $validated = Read-DocState $temporary $TaskId
        $target = Get-DocPath $root "docs/tasks/$TaskId/STATE.md"
        if ($null -eq $current) {
            [IO.File]::Move($temporary, $target)
        } else {
            if ((Read-DocFile $target 16384).contentHash -ne $current.contentHash) {
                throw 'STATE changed during save. Read the latest state and reconcile.'
            }
            [IO.File]::Move($temporary, $target, $true)
        }
        $saved = Get-DocState $root $TaskId
        if ($saved.contentHash -ne $validated.contentHash) { throw 'STATE changed before save verification' }
        $saved | ConvertTo-Json -Compress
    } finally {
        if ([IO.File]::Exists($temporary)) { Remove-Item -LiteralPath $temporary }
    }
} finally { $lock.Dispose() }

# Exercise the documented Agent decisions with real helpers in disposable projects.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$scripts = (Resolve-Path -LiteralPath "$PSScriptRoot/../skills/doc-dev/scripts").ProviderPath
. "$scripts/git-common.ps1"
$state = Join-Path $scripts 'state.ps1'
$session = Join-Path $scripts 'session.ps1'
$repo = Join-Path $scripts 'git.ps1'
$snapshot = Join-Path $scripts 'snapshot.ps1'

function Assert-Workflow($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Assert-Refused([scriptblock]$Action, [string]$Reason) {
    try { $null = & $Action } catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        return
    }
    throw "Expected refusal matching $Reason"
}

function Read-Checkpoint([string]$Id) {
    & $state read -TaskId $Id | ConvertFrom-Json
}

function Save-Checkpoint($Before, [string]$Body, [hashtable]$Changes = @{}) {
    $saved = & $state save -TaskId $Before.task -ExpectedRevision $Before.revision -ExpectedContentHash $Before.contentHash -Body $Body @Changes | ConvertFrom-Json
    $verified = Read-Checkpoint $Before.task
    Assert-Workflow ($saved.contentHash -ceq $verified.contentHash -and $verified.body -ceq $Body) 'Save verification failed'
    return $verified
}

function Invoke-WorkflowGit([string[]]$Arguments) {
    (Invoke-DocGit (Get-Location).ProviderPath $Arguments).stdout.Trim()
}

$oldThread = $env:CODEX_THREAD_ID
$fixture = [IO.Directory]::CreateTempSubdirectory('doc-dev-workflow-')
$plain = $fixture.CreateSubdirectory('plain').FullName
$work = $fixture.CreateSubdirectory('work').FullName
Push-Location -LiteralPath $plain
try {
    $env:CODEX_THREAD_ID = 'workflow-a'
    # A cheap edit, a report and a documentation-only request do not start a task.
    Set-Content -LiteralPath draft.txt -Value 'fixed'
    $original = (Get-FileHash -LiteralPath draft.txt).Hash
    $null = & $repo probe
    $null = & $state list
    Set-Content -LiteralPath notes.md -Value 'Review the import with the user.'
    Assert-Workflow (!(Test-Path -LiteralPath .doc-dev) -and (Get-FileHash -LiteralPath draft.txt).Hash -eq $original) 'Created an unrequested task or changed the source'

    # Investigation becomes costly. The user requests a checkpoint, then a trial.
    $gate = 'Wait for user trial before export.'
    $null = & $repo prepare
    $null = & $state save -TaskId import -ExpectedRevision 0 -Status active -Phase explore -Body "Reproduced once in draft.txt. $gate"
    $null = & $session bind -TaskId import
    $a = Read-Checkpoint import
    $a = Save-Checkpoint $a "$($a.body) Tests passed." @{Phase='develop'}
    $a = Save-Checkpoint $a "$($a.body) Review notes.md."
    $null = & $session status
    $null = & $state list
    $before = @{cwd=$plain;session_id=$env:CODEX_THREAD_ID;hook_event_name='PreCompact';trigger='manual'} | ConvertTo-Json -Compress
    $before | pwsh -NoProfile -NonInteractive -File "$scripts/pre-compact.ps1"
    Assert-Workflow (!$LASTEXITCODE -and (Test-Path -LiteralPath '.doc-dev/runtime/workflow-a.json')) 'PreCompact missed active trial'
    $event = @{cwd=$plain;session_id=$env:CODEX_THREAD_ID;hook_event_name='SessionStart';source='compact'} | ConvertTo-Json -Compress
    $response = $event | pwsh -NoProfile -NonInteractive -File "$scripts/restore-context.ps1"
    if ($LASTEXITCODE) { throw 'Recovery hook failed' }
    $hint = ($response | ConvertFrom-Json).hookSpecificOutput.additionalContext
    Assert-Workflow ($hint.Contains($gate) -and $hint.Contains('do not grant approval')) 'Review gate or guidance missing after compression'
    $bound = & $session status | ConvertFrom-Json
    Assert-Workflow ($bound.taskId -eq 'import' -and $bound.status -eq 'active' -and
        (Read-Checkpoint import).contentHash -ceq $a.contentHash) 'Read-only query or compression changed the task'
    'PASS scoped work, explicit checkpoint, repeated saves and approval reminder'

    Assert-Refused { & $snapshot save -TaskId import -Path draft.txt } 'require.*Git'
    $a = Save-Checkpoint $a "$($a.body) Paused. No file backup. Recheck draft.txt." @{Status='paused'}
    $null = & $session unbind -TaskId import
    Assert-Workflow ($a.phase -eq 'develop' -and $a.status -eq 'paused' -and (& $session status) -eq 'unbound' -and
        !(Test-Path -LiteralPath .git) -and !(Test-Path -LiteralPath .doc-dev/snapshots)) 'Non-Git pause changed phase, created a backup or stayed bound'

    # Resume by original root and task ID without a thread or any Hook.
    $env:CODEX_THREAD_ID = $null
    Set-Location -LiteralPath $fixture.FullName
    $context = & $repo prepare -ProjectRoot $plain -TaskId import | ConvertFrom-Json
    Set-Location -LiteralPath $context.projectRoot
    $a = Read-Checkpoint import
    Assert-Workflow ($a.body.Contains('No file backup') -and (Get-FileHash -LiteralPath draft.txt).Hash -eq $original) 'Missing recovery evidence'
    $a = Save-Checkpoint $a "$($a.body) Rechecked draft.txt." @{Status='active'}
    Assert-Workflow ($a.body.Contains($gate) -and $a.phase -eq 'develop' -and $a.status -eq 'active') 'Resume changed the trial requirement'
    Assert-Workflow (@(Get-ChildItem -LiteralPath .doc-dev/sessions -File).Count -eq 0) 'Manual recovery invented a binding'
    # Only now does the fixture user explicitly approve.
    $a = Save-Checkpoint $a 'Trial approved. Export can begin.'
    Assert-Workflow (!$a.body.Contains($gate)) 'Explicit confirmation did not update the checkpoint'
    'PASS checkpoint-only pause and explicit recovery without a thread or Hook'

    Set-Location -LiteralPath $work
    $env:CODEX_THREAD_ID = 'workflow-b'
    $null = & $repo ensure -ProjectRoot $work
    $null = & $repo prepare
    $emptyHooks = $fixture.CreateSubdirectory('empty-hooks').FullName
    foreach ($pair in @(@('user.name','Fixture'),@('user.email','test@example.invalid'),
                        @('commit.gpgsign','false'),@('core.hooksPath',$emptyHooks))) {
        $null = Invoke-WorkflowGit (@('config','--local') + $pair)
    }
    $null = Invoke-WorkflowGit @('commit','--allow-empty','-m','empty baseline')
    $null = Invoke-WorkflowGit @('branch','before-import')
    Set-Content -LiteralPath import.txt -Value 'import ready'
    $null = Invoke-WorkflowGit @('add','--','import.txt')
    $null = Invoke-WorkflowGit @('commit','-m','import baseline')
    $head = Get-DocGitHead $work
    $null = & $state save -TaskId a -ExpectedRevision 0 -Status active -Phase develop -Body "Verify import.txt at $head"
    $null = & $state save -TaskId b -ExpectedRevision 0 -Status active -Phase plan -Body 'Do not overwrite import.txt'
    $null = & $session bind -TaskId a
    Add-Content -LiteralPath import.txt -Value 'uncommitted user change'
    $diff = Invoke-WorkflowGit @('diff','--','import.txt')
    $a = Read-Checkpoint a
    $previous = $a
    $a = Save-Checkpoint $a "$($a.body). Protect user edits in import.txt."
    Assert-Refused { Save-Checkpoint $previous 'stale' } 'conflict'
    Assert-Refused { & $session unbind -TaskId b } 'another task'
    Assert-Refused { & $session bind -TaskId b } 'another task'
    Assert-Refused { & $snapshot save -TaskId b -Path import.txt } 'another task'
    Assert-Workflow ((& $session status | ConvertFrom-Json).taskId -eq 'a') 'Failed switch lost the binding'
    $null = & $session unbind -TaskId a
    $null = & $session bind -TaskId b
    Assert-Workflow ((Read-Checkpoint a).status -eq 'active') 'Switch paused task A'
    $b = Save-Checkpoint (Read-Checkpoint b) 'Blocked on access. Resume after access is granted.' @{Status='blocked'}
    $null = & $session unbind -TaskId b
    $null = & $session bind -TaskId a
    Assert-Workflow ((Read-Checkpoint b).status -eq 'blocked' -and (Get-DocGitHead $work) -ceq $head -and
        $diff -and (Invoke-WorkflowGit @('diff','--','import.txt')) -ceq $diff -and
        !(Test-Path -LiteralPath .doc-dev/snapshots)) 'Switch changed the blocker, workspace, history or snapshots'
    'PASS failed, active and blocked switches preserve bindings and overlapping edits'

    $copy = & $snapshot save -TaskId a -Path import.txt | ConvertFrom-Json
    $check = & $snapshot check -TaskId a -SnapshotId $copy.snapshotId | ConvertFrom-Json
    Assert-Workflow ($check.baselineMatches -and $check.files[0].status -eq 'match') 'Pause protection incomplete'
    $a = Save-Checkpoint $a "$($a.body) Snapshot $($copy.snapshotId)" @{Status='paused'}
    $null = & $session unbind -TaskId a
    # Explicit external changes in the isolated fixture, never performed by recovery.
    $null = Invoke-WorkflowGit @('switch','-c','same-import')
    $context = & $repo prepare -TaskId a | ConvertFrom-Json
    $check = & $snapshot check -TaskId a -SnapshotId $copy.snapshotId | ConvertFrom-Json
    Assert-Workflow ($check.baselineMatches -and $check.files[0].status -eq 'match' -and
        $context.head -ceq $head -and (Read-Checkpoint a).contentHash -ceq $a.contentHash) 'Equivalent branch lost evidence'
    $null = Invoke-WorkflowGit @('commit','-m','preserve fixture change','--','import.txt')
    $null = Invoke-WorkflowGit @('switch','before-import')
    $null = & $repo prepare -TaskId a
    $check = & $snapshot check -TaskId a -SnapshotId $copy.snapshotId | ConvertFrom-Json
    Assert-Workflow (!$check.baselineMatches -and $check.files[0].status -eq 'missing' -and
        !(Test-Path -LiteralPath import.txt) -and (Read-Checkpoint a).contentHash -ceq $a.contentHash -and
        (Invoke-WorkflowGit @('branch','--show-current')) -ceq 'before-import') 'Recovery overwrote the new branch or lost the missing-file warning'
    'PASS pause snapshot and read-only comparison on equivalent and missing-work branches'
} finally {
    Pop-Location
    $env:CODEX_THREAD_ID = $oldThread
    $actual = Get-Item -LiteralPath $fixture.FullName -Force
    if ($actual.FullName -ne $fixture.FullName -or $actual.Name -notlike 'doc-dev-workflow-*' -or
        $actual.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected workflow fixture location' }
    Remove-Item -LiteralPath $actual.FullName -Recurse -Force
}

param([string]$Skill = "$PSScriptRoot/../skills/doc-dev", [switch]$CheckJunction)
$ErrorActionPreference = 'Stop'
$stateTool = (Resolve-Path -LiteralPath "$Skill/scripts/state.ps1").Path
$sessionTool = (Resolve-Path -LiteralPath "$Skill/scripts/session.ps1").Path
$gitTool = (Resolve-Path -LiteralPath "$Skill/scripts/git.ps1").Path
$root = [IO.Directory]::CreateTempSubdirectory('doc-dev-state-').FullName
$originalThread = $env:CODEX_THREAD_ID
Push-Location -LiteralPath $root

function Assert-True($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Assert-Rejected([scriptblock]$Operation, [string]$Message) {
    $failed = $false
    try { $null = & $Operation } catch { $failed = $true }
    Assert-True $failed $Message
}

function Write-Candidate([string]$Task, [long]$Revision, [string]$Status = 'active', [string]$Phase = 'explore') {
    $metadata = [ordered]@{schema=2; task=$Task; status=$Status; phase=$Phase; execution='undecided';
        revision=$Revision; updated='2026-12-22T18:06:00+08:00'}
    Set-Content -LiteralPath candidate.md -Value @('# 任务', '', '```json',
        ($metadata | ConvertTo-Json -Compress), '```', '', '下一步继续核对正文。', '', '```json', '{"example":true}', '```')
}

try {
    $env:CODEX_THREAD_ID = 'state-test-thread'
    Write-Candidate 'demo' 1
    $saved = & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 0 | ConvertFrom-Json
    $path = 'docs/tasks/demo/STATE.md'
    Assert-True ($saved.revision -eq 1 -and $saved.phase -ceq 'explore' -and $saved.text.Contains('下一步')) 'Failed to create an explore STATE'
    Assert-True (@(Get-ChildItem -LiteralPath docs/tasks/demo -Force).Count -eq 1) 'Explore task should only need STATE'
    $null = & $sessionTool bind -TaskId demo
    $session = & $sessionTool status | ConvertFrom-Json
    Assert-True ($session.phase -ceq 'explore' -and $session.status -ceq 'active' -and $session.revision -eq 1) 'Session status did not reflect STATE'
    Assert-Rejected { & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 0 } 'Accepted a stale initial revision'

    Write-Candidate 'demo' 2 'paused'
    $null = & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 1
    Write-Candidate 'demo' 3 'paused' 'plan'
    Assert-Rejected { & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 2 } 'Plan was accepted without SPEC and PLAN'
    Assert-True ((& $stateTool read -TaskId demo | ConvertFrom-Json).revision -eq 2) 'Failed save changed the checkpoint'
    Set-Content -LiteralPath docs/tasks/demo/SPEC.md -Value 'Requirements'
    Set-Content -LiteralPath docs/tasks/demo/PLAN.md -Value 'Plan'
    $lockPath = Join-Path $root '.doc-dev/locks/demo.lock'
    $busyLock = [IO.File]::Open($lockPath, 'Open', 'ReadWrite', 'None')
    try {
        Assert-Rejected { & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 2 } 'Competing writer bypassed the lock'
    } finally { $busyLock.Dispose() }
    $saved = & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 2 | ConvertFrom-Json
    Assert-True ($saved.phase -ceq 'plan' -and $saved.status -ceq 'paused') 'Phase change reactivated a paused task'
    Assert-Rejected { & $sessionTool bind -TaskId demo } 'Bound a paused task'
    $null = & $sessionTool unbind -TaskId demo
    Write-Candidate 'demo' 4 'blocked' 'plan'
    $saved = & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 3 | ConvertFrom-Json
    Assert-True ($saved.phase -ceq 'plan' -and $saved.status -ceq 'blocked') 'Failed to save a blocker'
    Write-Candidate 'demo' 5 'completed' 'plan'
    $null = & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 4
    Write-Candidate 'demo' 6 'active' 'develop'
    Assert-Rejected { & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 5 } 'Silently reopened a completed task'
    $saved = & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 5 -Reopen | ConvertFrom-Json
    Assert-True ($saved.phase -ceq 'develop' -and $saved.status -ceq 'active') 'Failed to reopen an explicitly requested task'
    'PASS state creation, revision checks, writer lock, phase independence and lifecycle'

    Write-Candidate 'demo' 7 'active' 'develop'
    $candidateText = Get-Content -Raw -LiteralPath candidate.md
    $before = (Get-FileHash -LiteralPath $path).Hash
    $invalidCandidates = @(
        $candidateText.Replace('"schema":2', '"schema":"2"')
        $candidateText.Replace('"schema":2', '"schema":3') + "`nStatus: active"
        $candidateText.Replace('"phase":', '"phase":"explore","phase":')
        $candidateText.Replace('"phase":', '"Phase":')
        $candidateText.Replace('"phase":', '"extra":1,"phase":')
        $candidateText.Replace('"status":"active",', '')
        $candidateText.Replace('"task":"demo"', '"task":"other"')
        $candidateText.Replace('"revision":7', '"revision":7.0')
        $candidateText.Replace('+08:00', '')
        $candidateText.Replace('12-22', '02-30')
        $candidateText + ('x' * 16384)
    )
    foreach ($invalid in $invalidCandidates) {
        Set-Content -LiteralPath candidate.md -Value $invalid
        Assert-Rejected { & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 6 } 'Accepted invalid candidate content'
    }
    Assert-True ((Get-FileHash -LiteralPath $path).Hash -eq $before) 'Malformed writes changed existing STATE'
    Assert-Rejected { & $stateTool read -TaskId '../demo' } 'Accepted a relative task traversal'
    if ($IsWindows -and $CheckJunction) {
        $null = New-Item -ItemType Junction -Path docs/tasks/linked -Target (Join-Path $root 'docs/tasks/demo')
        Assert-Rejected { & $stateTool read -TaskId linked } 'Followed a task junction'
        Remove-Item -LiteralPath docs/tasks/linked
        'PASS linked task directory rejected'
    }
    'PASS strict JSON, UTF-8 body, size limit, failed-write preservation and task paths'

    # Rehearse the finish protocol with an actual Git failure, then a lost save.
    $repo = & $gitTool ensure | ConvertFrom-Json
    Assert-True ($repo.root -eq $root) 'Expected an isolated worktree'
    git config --local user.name Fixture
    git config --local user.email fixture@example.invalid
    git config --local commit.gpgsign false
    $null = & $sessionTool bind -TaskId demo
    $delivery = @('docs/tasks/demo/SPEC.md','docs/tasks/demo/PLAN.md',$path)
    $indexLock = New-Item -ItemType File -Path .git/index.lock
    try {
        $null = & $gitTool commit -Message 'Deliver demo' -Path $delivery
        throw 'Expected the delivery to fail'
    } catch {
        if ($_.Exception.Message -notmatch 'index\.lock') { throw }
    } finally { Remove-Item -LiteralPath $indexLock.FullName }
    Write-Candidate 'demo' 7 'blocked' 'develop'
    Add-Content -LiteralPath candidate.md -Value 'Delivery failed. Check history and retry after the lock is released.'
    $null = & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 6
    $pending = & $sessionTool status | ConvertFrom-Json
    Assert-True ($pending.taskId -eq 'demo' -and $pending.status -eq 'blocked') 'Lost pending delivery'
    Assert-True (!(& $gitTool probe | ConvertFrom-Json).head) 'Unexpected delivery before retry'
    $commit = & $gitTool commit -Message 'Deliver demo' -Path $delivery | ConvertFrom-Json
    Assert-True ($commit.result -eq 'committed' -and $commit.head -eq (git rev-parse HEAD)) 'Unverified delivery'
    Write-Candidate 'demo' 8 'completed' 'develop'
    Add-Content -LiteralPath candidate.md -Value "Delivered $($commit.head)"
    Assert-Rejected { & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 7 -ExpectedContentHash 'stale' } 'Accepted stale completion'
    Assert-True ((& $sessionTool status | ConvertFrom-Json).status -eq 'blocked') 'Lost binding during completion'
    $retry = & $gitTool commit -Message 'Deliver demo' -Path $delivery | ConvertFrom-Json
    Assert-True ($retry.result -eq 'no-changes' -and $retry.head -eq $commit.head) 'Repeated delivery'
    $saved = & $stateTool save -TaskId demo -CandidatePath candidate.md -ExpectedRevision 7 | ConvertFrom-Json
    Assert-True ($saved.status -eq 'completed' -and (git rev-list --count HEAD) -eq 1) 'Completion failed'
    $null = & $sessionTool unbind -TaskId demo
    Assert-True ((& $sessionTool status) -eq 'unbound') 'Completed task still bound'
    'PASS failed delivery, retry, completion conflict and unbind'

    $null = New-Item -ItemType Directory -Path docs/tasks/legacy
    Set-Content -LiteralPath docs/tasks/legacy/SPEC.md -Value 'Requirements'
    Set-Content -LiteralPath docs/tasks/legacy/PLAN.md -Value 'Plan'
    $legacyPath = 'docs/tasks/legacy/STATE.md'
    Set-Content -LiteralPath $legacyPath -Value @('# Legacy', 'Status: active', 'Revision: 8', 'Pending check')
    $legacyBefore = (Get-FileHash -LiteralPath $legacyPath).Hash
    $legacy = & $stateTool read -TaskId legacy | ConvertFrom-Json
    Assert-True ($legacy.legacy -and $null -eq $legacy.phase -and $legacy.revision -eq 8) 'Legacy read guessed a phase or lost history'
    $null = & $sessionTool bind -TaskId legacy
    Assert-True ((Get-FileHash -LiteralPath $legacyPath).Hash -eq $legacyBefore) 'Legacy read or bind wrote STATE'
    Write-Candidate 'legacy' 9 'active' 'plan'
    Assert-Rejected { & $stateTool save -TaskId legacy -CandidatePath candidate.md -ExpectedRevision 8 } 'Implicitly upgraded legacy STATE'
    Assert-Rejected { & $stateTool save -TaskId legacy -CandidatePath candidate.md -ExpectedRevision 8 -UpgradeLegacy } 'Upgraded without legacy content hash'
    Add-Content -LiteralPath $legacyPath -Value 'Same revision, newer update'
    Assert-Rejected {
        & $stateTool save -TaskId legacy -CandidatePath candidate.md -ExpectedRevision 8 -UpgradeLegacy -ExpectedContentHash $legacy.contentHash
    } 'Allowed upgrade against outdated legacy content'
    $legacy = & $stateTool read -TaskId legacy | ConvertFrom-Json
    $upgraded = & $stateTool save -TaskId legacy -CandidatePath candidate.md -ExpectedRevision 8 -UpgradeLegacy -ExpectedContentHash $legacy.contentHash | ConvertFrom-Json
    Assert-True (!$upgraded.legacy -and $upgraded.revision -eq 9 -and $upgraded.phase -ceq 'plan') 'Legacy upgrade failed'
    Set-Content -LiteralPath .doc-dev/sessions/state-test-thread.json -Value '{"schemaVersion":"1"}'
    Assert-Rejected { & $sessionTool status } 'Accepted a malformed session binding'
    'PASS legacy read, bind, explicit upgrade and strict session binding'
} finally {
    $env:CODEX_THREAD_ID = $originalThread
    Pop-Location
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ($resolved -eq $root -and (Split-Path -Leaf $root) -like 'doc-dev-state-*' -and
        (Split-Path -Parent $root) -eq [IO.Path]::GetTempPath().TrimEnd('\','/')) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

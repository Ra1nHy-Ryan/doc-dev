# Replay a scripted user decision sequence with the V0.3 helpers in isolated repositories.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$scripts = (Resolve-Path -LiteralPath "$PSScriptRoot/../skills/doc-dev/scripts").ProviderPath
. "$scripts/git-common.ps1"
$stateTool = Join-Path $scripts 'state.ps1'
$sessionTool = Join-Path $scripts 'session.ps1'
$gitTool = Join-Path $scripts 'git.ps1'
$snapshotTool = Join-Path $scripts 'snapshot.ps1'
$finishTool = Join-Path $scripts 'finish.ps1'
$taskId = 'export-summary'
$gate = 'Wait for user acceptance of the summary before committing.'
$deliveryPaths = @('summary.txt', 'verification.txt', 'PLAN.md')

function Assert-Acceptance($Condition, [string]$Reason) {
    if (!$Condition) { throw $Reason }
}

function Get-FixtureGit([string[]]$Arguments) {
    (Invoke-DocGit (Get-Location).ProviderPath $Arguments).stdout.TrimEnd([char]10, [char]13)
}

function Read-Checkpoint {
    & $stateTool read -TaskId $taskId | ConvertFrom-Json
}

function Update-Checkpoint($Current, [string]$Body, [string]$Status) {
    $saved = & $stateTool save -TaskId $taskId -Body $Body -Status $Status -ExpectedRevision $Current.revision -ExpectedContentHash $Current.contentHash | ConvertFrom-Json
    $verified = Read-Checkpoint
    Assert-Acceptance ($saved.revision -eq $verified.revision -and $saved.contentHash -ceq $verified.contentHash -and
        $verified.status -ceq $Status -and $verified.phase -ceq 'develop' -and $verified.body -ceq $Body) 'Checkpoint readback differs'
    return $verified
}

function Get-UserChanges {
    [ordered]@{
        staged = Get-FixtureGit @('diff','--cached','--binary','--','user-notes.txt')
        unstaged = Get-FixtureGit @('diff','--binary','--','user-notes.txt')
        draft = (Get-FileHash -LiteralPath user-draft.txt).Hash
    } | ConvertTo-Json -Compress
}

function Assert-Waiting($Checkpoint, [string]$Baseline, [string]$UserChanges) {
    Assert-Acceptance ($Checkpoint.status -ceq 'active' -and $Checkpoint.body.Contains($gate) -and
        (Get-Content -LiteralPath PLAN.md -Raw).Contains($gate)) 'Acceptance gate changed'
    Assert-Acceptance ((Get-FixtureGit @('rev-parse','HEAD')) -ceq $Baseline -and
        (Get-UserChanges) -ceq $UserChanges) 'History or user changes differ while waiting for acceptance'
}

function Get-ProjectFiles([string]$Root) {
    $entries = Get-ChildItem -LiteralPath $Root -Force | Where-Object Name -cnotin '.git','.doc-dev'
    @(
        foreach ($entry in $entries) {
            if ($entry.PSIsContainer) {
                Get-ChildItem -LiteralPath $entry.FullName -File -Force -Recurse
            } else {
                $entry
            }
        }
    ) | Sort-Object FullName | ForEach-Object {
        [ordered]@{
            path = [IO.Path]::GetRelativePath($Root, $_.FullName).Replace('\','/')
            sha256 = (Get-FileHash -LiteralPath $_.FullName).Hash
        }
    }
}

function Invoke-Scenario([string]$Root, [string]$Route, [string]$HooksPath) {
    Push-Location -LiteralPath $Root
    try {
        $env:CODEX_THREAD_ID = 'initial-thread'
        $null = & $gitTool ensure -ProjectRoot $Root
        $null = & $gitTool prepare -ProjectRoot $Root
        foreach ($setting in @(
            @('user.name','Fixture'), @('user.email','fixture@example.invalid'),
            @('commit.gpgsign','false'), @('core.autocrlf','false'),
            @('core.hooksPath',$HooksPath)
        )) {
            $null = Get-FixtureGit (@('config','--local') + $setting)
        }
        Set-Content -LiteralPath summary.txt -Value 'Old format'
        Set-Content -LiteralPath user-notes.txt -Value 'Tracked notes'
        Set-Content -LiteralPath PLAN.md -Value 'Export a summary for review.'
        $null = Get-FixtureGit @('add','--','summary.txt','user-notes.txt','PLAN.md')
        $null = Get-FixtureGit @('commit','-m','Baseline')
        $baseline = Get-FixtureGit @('rev-parse','HEAD')
        $excludePath = Get-FixtureGit @('rev-parse','--path-format=absolute','--git-path','info/exclude')
        $excludeHash = (Get-FileHash -LiteralPath $excludePath).Hash

        Add-Content -LiteralPath user-notes.txt -Value 'User staged paragraph'
        $null = Get-FixtureGit @('add','--','user-notes.txt')
        Add-Content -LiteralPath user-notes.txt -Value 'User unstaged paragraph'
        Set-Content -LiteralPath user-draft.txt -Value 'User untracked draft'
        $indexBefore = Get-FixtureGit @('ls-files','--stage','--','user-notes.txt')
        $userChanges = Get-UserChanges

        $null = & $stateTool save -TaskId $taskId -Status active -Phase develop -ExpectedRevision 0 -Body 'Build the summary and verify its output.'
        $null = & $sessionTool bind -TaskId $taskId
        Set-Content -LiteralPath summary.txt -Value 'Summary of three records'
        Set-Content -LiteralPath verification.txt -Value 'PASS three records counted'
        Add-Content -LiteralPath PLAN.md -Value $gate
        $waiting = "Automated verification passed. $gate" + [Environment]::NewLine + '- Watch: verification.txt'
        $checkpoint = Update-Checkpoint (Read-Checkpoint) $waiting active
        Assert-Waiting $checkpoint $baseline $userChanges

        # Pause in every scenario so every outcome includes the same protection duty.
        $snapshot = & $snapshotTool save -TaskId $taskId -Path @('summary.txt','verification.txt') | ConvertFrom-Json
        $checkpoint = Update-Checkpoint $checkpoint "Paused at snapshot $($snapshot.snapshotId). $waiting" paused
        Assert-Acceptance ($checkpoint.body.Contains($gate) -and (Test-Path -LiteralPath $snapshot.path)) 'Pause lost the gate or snapshot'
        $null = & $sessionTool unbind -TaskId $taskId
        Assert-Acceptance ((& $sessionTool status) -ceq 'unbound') 'Pause left a binding'

        if ($Route -ceq 'takeover') {
            $env:CODEX_THREAD_ID = 'new-thread'
            Assert-Acceptance ((& $sessionTool status) -ceq 'unbound') 'New thread inherited the old binding'
        }
        # Simulate an explicit resume by the original project and task ID.
        $context = & $gitTool prepare -ProjectRoot $Root -TaskId $taskId | ConvertFrom-Json
        $readback = Read-Checkpoint
        $protection = & $snapshotTool check -TaskId $taskId -SnapshotId $snapshot.snapshotId | ConvertFrom-Json
        Assert-Acceptance ($context.head -ceq $baseline -and $readback.status -ceq 'paused' -and
            $readback.contentHash -ceq $checkpoint.contentHash -and $protection.baselineMatches -and
            $protection.files.Count -eq 2 -and @($protection.files | Where-Object status -cne 'match').Count -eq 0) 'Resume failed to reconcile the pause evidence'
        $checkpoint = Update-Checkpoint $readback $waiting active
        $null = & $sessionTool bind -TaskId $taskId

        if ($Route -ceq 'compact') {
            $thread = $env:CODEX_THREAD_ID
            $runtime = ".doc-dev/runtime/$thread.json"
            $pre = @{cwd=$Root; session_id=$thread; hook_event_name='PreCompact'; trigger='manual'} | ConvertTo-Json -Compress
            $pre | pwsh -NoProfile -NonInteractive -File "$scripts/pre-compact.ps1"
            Assert-Acceptance (!$LASTEXITCODE -and (Test-Path -LiteralPath $runtime)) 'PreCompact did not write runtime'
            Set-Content -LiteralPath $runtime -Value '{ incomplete runtime'
            $start = @{cwd=$Root; session_id=$thread; hook_event_name='SessionStart'; source='compact'} | ConvertTo-Json -Compress
            $response = $start | pwsh -NoProfile -NonInteractive -File "$scripts/restore-context.ps1"
            if ($LASTEXITCODE) { throw 'Recovery hook failed' }
            $hint = ($response | ConvertFrom-Json).hookSpecificOutput.additionalContext
            Assert-Acceptance ($hint.Contains($gate) -and $hint.Contains('Verify the workspace directly') -and
                !$hint.Contains('differs from the saved checkpoint') -and !$hint.Contains('differ from saved checkpoint') -and
                !(Test-Path -LiteralPath $runtime)) 'Invalid runtime failed to fall back safely'
        }

        $checkpointAfterRecovery = Read-Checkpoint
        $binding = & $sessionTool status | ConvertFrom-Json
        Assert-Acceptance ($binding.taskId -ceq $taskId -and $binding.sessionId -ceq $env:CODEX_THREAD_ID -and
            $checkpointAfterRecovery.contentHash -ceq $checkpoint.contentHash) 'Recovery changed the binding or checkpoint'
        Assert-Waiting $checkpointAfterRecovery $baseline $userChanges

        # The simulated user now explicitly accepts the verified summary and authorizes the commit.
        Assert-Acceptance ((Get-Content -LiteralPath summary.txt) -ceq 'Summary of three records' -and
            (Get-Content -LiteralPath verification.txt) -ceq 'PASS three records counted') 'Acceptance evidence differs after recovery'
        Set-Content -LiteralPath PLAN.md -Value 'Accepted after reviewing the summary of three records.'
        $checkpoint = Update-Checkpoint $checkpointAfterRecovery 'User accepted the verified summary and authorized delivery of summary.txt, verification.txt and PLAN.md.' active
        $delivery = & $gitTool commit -Message 'Deliver summary' -Path $deliveryPaths | ConvertFrom-Json
        $head = Get-FixtureGit @('rev-parse','HEAD')
        $delivered = @((Get-FixtureGit @('diff-tree','--no-commit-id','--name-only','-r','HEAD')) -split '\r?\n')
        Assert-Acceptance ($delivery.result -ceq 'committed' -and $delivery.head -ceq $head -and
            (Get-FixtureGit @('rev-parse','HEAD^')) -ceq $baseline -and $delivered.Count -eq $deliveryPaths.Count -and
            @($deliveryPaths | Where-Object { $_ -cnotin $delivered }).Count -eq 0) 'Delivery included an unexpected commit or file'
        $completed = Update-Checkpoint $checkpoint "Acceptance verified in PLAN.md and verification.txt. Commit $head" completed
        $finish = & $finishTool -TaskId $taskId -ExpectedRevision $completed.revision -ExpectedContentHash $completed.contentHash | ConvertFrom-Json
        $list = & $stateTool list | ConvertFrom-Json
        $localFiles = @(Get-ChildItem -LiteralPath .doc-dev -File -Force -Recurse)
        Assert-Acceptance ($finish.status -ceq 'completed' -and $finish.retained.Count -eq 0 -and
            ($finish.removed -ccontains $snapshot.path) -and $list.tasks.Count -eq 0 -and $list.issues.Count -eq 0 -and
            $localFiles.Count -eq 0 -and (& $sessionTool status) -ceq 'unbound') 'Finish left task resources or binding'
        Assert-Acceptance ((Get-FixtureGit @('rev-parse','HEAD')) -ceq $head -and
            (Get-FixtureGit @('ls-files','--stage','--','user-notes.txt')) -ceq $indexBefore -and
            (Get-UserChanges) -ceq $userChanges -and (Get-FileHash -LiteralPath $excludePath).Hash -ceq $excludeHash) 'Finish changed history, user data, index or Git exclude'

        return [ordered]@{
            history = Get-FixtureGit @('log','--format=%H %s')
            index = Get-FixtureGit @('ls-files','--stage')
            worktreeStatus = Get-FixtureGit @('status','--porcelain=v1','--untracked-files=all')
            files = @(Get-ProjectFiles $Root)
            acceptance = Get-Content -LiteralPath PLAN.md
            finishStatus = $finish.status
        }
    } finally { Pop-Location }
}

$oldThread = $env:CODEX_THREAD_ID
$oldAuthorDate = $env:GIT_AUTHOR_DATE
$oldCommitterDate = $env:GIT_COMMITTER_DATE
$fixture = [IO.Directory]::CreateTempSubdirectory('doc-dev-acceptance-')
try {
    # Fix Git metadata independently of local checkpoint timestamps.
    $env:GIT_AUTHOR_DATE = '2026-01-01T00:00:00+00:00'
    $env:GIT_COMMITTER_DATE = $env:GIT_AUTHOR_DATE
    $emptyHooks = $fixture.CreateSubdirectory('empty-hooks').FullName
    $expected = $null
    foreach ($route in 'uninterrupted','compact','takeover') {
        $root = $fixture.CreateSubdirectory($route).FullName
        $result = Invoke-Scenario $root $route $emptyHooks
        $serialized = $result | ConvertTo-Json -Depth 5 -Compress
        if ($null -eq $expected) { $expected = $serialized }
        Assert-Acceptance ($serialized -ceq $expected) "Final result differed for $route"
        "PASS $route with reviewed delivery, preserved index and clean task assets"
    }
    'PASS all three routes have identical commit history, index entries, worktree status, file hashes and acceptance result'
} finally {
    $env:CODEX_THREAD_ID = $oldThread
    $env:GIT_AUTHOR_DATE = $oldAuthorDate
    $env:GIT_COMMITTER_DATE = $oldCommitterDate
    $actual = Get-Item -LiteralPath $fixture.FullName -Force
    if ($actual.FullName -ne $fixture.FullName -or $actual.Name -notlike 'doc-dev-acceptance-*' -or
        $actual.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected acceptance fixture location' }
    Remove-Item -LiteralPath $actual.FullName -Recurse -Force
}

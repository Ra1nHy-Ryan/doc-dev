param([string]$Revision='HEAD')
$ErrorActionPreference = 'Stop'
$install = "$PSScriptRoot/../tools/install.ps1"
$fixture = [IO.Directory]::CreateTempSubdirectory('doc-dev-deploy-')
$testHome = $fixture.CreateSubdirectory('codex-home').FullName
$project = $fixture.CreateSubdirectory('project').FullName
$live = Join-Path $testHome 'skills/doc-dev'
$hooks = Join-Path $testHome 'hooks.json'
$trust = Join-Path $testHome 'config.toml'
$other = '{"hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"type":"command","command":"echo unrelated"}]}],"PostToolUse":[{"matcher":"shell","hooks":[{"type":"command","command":"echo another unrelated hook"}]}]}}'
$originalHome = $env:CODEX_HOME
$originalThread = $env:CODEX_THREAD_ID

function Assert-TwoHookInstall {
    $registered = (Get-Content -LiteralPath $hooks -Raw | ConvertFrom-Json).hooks
    if ($registered.PreCompact.Count -ne 1 -or $registered.PreCompact[0].hooks.Count -ne 1 -or
        $registered.SessionStart.Count -ne 2 -or $registered.SessionStart[0].hooks.Count -ne 1 -or
        $registered.SessionStart[0].hooks[0].command -ne 'echo unrelated' -or
        $registered.SessionStart[1].hooks.Count -ne 1 -or
        $registered.SessionStart[1].hooks[0].command -notmatch '/doc-dev/scripts/restore-context\.ps1"' -or
        $registered.PreCompact[0].hooks[0].command -notmatch '/doc-dev/scripts/pre-compact\.ps1"' -or
        !(Test-Path -LiteralPath "$live/README.md")) {
        throw 'Incomplete or duplicated installation'
    }
}

function Assert-Doctor {
    Push-Location -LiteralPath $project
    try {
        $report = pwsh -NoProfile -File "$live/scripts/doctor.ps1" | ConvertFrom-Json
        $exitCode = $LASTEXITCODE
    } finally { Pop-Location }
    if ($exitCode -ne 1 -or $report.hooks.Count -ne 2 -or $report.issues.Count -ne 2 -or
        @($report.issues | Where-Object { $_ -notmatch 'requires user review' }).Count) {
        throw "Unexpected isolated diagnosis $($report | ConvertTo-Json -Depth 4)"
    }
}

function Get-FileInventory([string]$Root) {
    Get-ChildItem -LiteralPath $Root -Recurse -File -Force |
        Sort-Object -Property FullName |
        ForEach-Object {
            $relativePath = [IO.Path]::GetRelativePath($Root, $_.FullName)
            "$relativePath $((Get-FileHash -LiteralPath $_.FullName).Hash)"
        }
}

function Assert-FileInventory([string]$Root, [string[]]$Expected, [string]$Operation) {
    if (Compare-Object -ReferenceObject $Expected -DifferenceObject @(Get-FileInventory $Root) -CaseSensitive) {
        throw "$Operation changed the inventory under $Root"
    }
}

function Assert-ProtectedFiles([string]$Operation) {
    Assert-FileInventory $project $projectFiles $Operation
    if ((Get-FileHash -LiteralPath $trust).Hash -cne $trustHash) { throw "$Operation changed trust settings" }
    $registered = (Get-Content -LiteralPath $hooks -Raw | ConvertFrom-Json -AsHashtable).hooks
    foreach ($event in 'SessionStart','PostToolUse') {
        $unrelated = $registered[$event][0] | ConvertTo-Json -Depth 8 -Compress
        if ($unrelated -cne $unrelatedRules[$event]) { throw "$Operation changed the unrelated $event rule" }
    }
    if ($registered.PostToolUse.Count -ne 1) { throw "$Operation duplicated an unrelated rule" }
}

try {
    $env:CODEX_HOME = $testHome
    $env:CODEX_THREAD_ID = $null
    [IO.File]::WriteAllText($trust, @'
[hooks.state."unrelated-fixture"]
trusted_hash = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
'@)
    $trustHash = (Get-FileHash -LiteralPath $trust).Hash
    [IO.File]::WriteAllText($hooks,$other)
    $unrelatedRules = @{}
    $rules = ($other | ConvertFrom-Json -AsHashtable).hooks
    foreach ($event in 'SessionStart','PostToolUse') {
        $unrelatedRules[$event] = $rules[$event][0] | ConvertTo-Json -Depth 8 -Compress
    }
    $oldTask = [IO.Directory]::CreateDirectory((Join-Path $project 'docs/tasks/old-task')).FullName
    $newTask = [IO.Directory]::CreateDirectory((Join-Path $project '.doc-dev/tasks/new-task')).FullName
    $sessions = [IO.Directory]::CreateDirectory((Join-Path $project '.doc-dev/sessions')).FullName
    [IO.File]::WriteAllText((Join-Path $project 'draft.txt'), 'Uncommitted user draft')
    $fence = [string]([char]96) * 3
    [IO.File]::WriteAllText((Join-Path $oldTask 'STATE.md'), @"
# Old task

$($fence)json
{"schema":2,"task":"old-task","status":"completed","phase":"develop","execution":"continuous","revision":3,"updated":"2026-12-22T10:00:00+08:00"}
$fence

Keep the archived task.
"@)
    [IO.File]::WriteAllText((Join-Path $newTask 'STATE.md'), @"
# New task

$($fence)json
{"task":"new-task","status":"active","phase":"develop","revision":1,"updated":"2026-12-25T10:00:00+08:00"}
$fence

Keep the current task checkpoint.
"@)
    [IO.File]::WriteAllText((Join-Path $sessions 'old-thread.json'),
        '{"schemaVersion":1,"sessionId":"old-thread","taskId":"old-task","status":"active","taskDir":"docs/tasks/old-task","createdAt":"2026-12-22T10:00:00+08:00"}')
    $projectFiles = @(Get-FileInventory $project)

    $base = & $install -CodexHome $testHome -Revision v0.1 | ConvertFrom-Json
    if ($base.files -ne 14) { throw 'Unexpected baseline' }
    $null = & $install -CodexHome $testHome -FromRevision v0.1 -Revision $Revision -CheckOnly
    if (Test-Path -LiteralPath "$live/README.md") { throw 'Dry run wrote files' }
    [IO.File]::WriteAllText("$live/local.txt",'unmanaged')
    $candidate = & $install -CodexHome $testHome -FromRevision v0.1 -Revision $Revision | ConvertFrom-Json
    Assert-TwoHookInstall
    Assert-Doctor
    $readme = Join-Path $live 'README.md'
    $original = [IO.File]::ReadAllBytes($readme)
    [IO.File]::AppendAllText($readme,'local edit')
    $editedFiles = @(Get-FileInventory $testHome)
    $caught = $false
    try { $null = & $install -CodexHome $testHome -FromRevision $Revision -Revision v0.1 }
    catch { if ($_.Exception.Message -notmatch 'Local edit') { throw }; $caught=$true }
    if (!$caught) { throw 'Lost user changes' }
    Assert-FileInventory $testHome $editedFiles 'Rollback rejected for local edit'
    [IO.File]::WriteAllBytes($readme,$original)
    $null = & $install -CodexHome $testHome -FromRevision $Revision -Revision v0.1
    $registered = (Get-Content -LiteralPath $hooks -Raw | ConvertFrom-Json).hooks
    if ($registered.PreCompact -or $registered.SessionStart.Count -ne 2 -or
        $registered.SessionStart[0].hooks[0].command -ne 'echo unrelated' -or
        (Test-Path -LiteralPath "$live/scripts/pre-compact.ps1") -or
        (Get-Content -LiteralPath "$live/local.txt" -Raw) -cne 'unmanaged' -or
        @(Get-ChildItem -LiteralPath $live -Recurse -File).Count -ne 15) { throw 'Rollback failed' }
    Assert-ProtectedFiles 'v0.1 rollback'
    "PASS v0.1 -> $($candidate.commit) -> v0.1, unrelated rules and local edits protected, fresh trust detected"

    $from = 'v0.1'
    foreach ($baseline in 'v0.2','v0.2.2') {
        $null = & $install -CodexHome $testHome -FromRevision $from -Revision $baseline
        Assert-TwoHookInstall
        Assert-ProtectedFiles "$baseline baseline"
        if ($baseline -eq 'v0.2.2') {
            $originalHooks = [IO.File]::ReadAllBytes($hooks)
            $modifiedHooks = Get-Content -LiteralPath $hooks -Raw | ConvertFrom-Json -AsHashtable
            $modifiedHooks.hooks.PreCompact[0].hooks[0].timeout += 1
            [IO.File]::WriteAllText($hooks, ($modifiedHooks | ConvertTo-Json -Depth 8))
            $editedFiles = @(Get-FileInventory $testHome)
            $caught = $false
            try { $null = & $install -CodexHome $testHome -FromRevision $baseline -Revision $Revision }
            catch { if ($_.Exception.Message -notmatch 'Unrecognized doc-dev handler') { throw }; $caught = $true }
            if (!$caught) { throw 'Upgrade overwrote the locally modified Hook' }
            Assert-FileInventory $testHome $editedFiles 'Upgrade rejected for local Hook edit'
            Assert-ProtectedFiles 'Upgrade rejected for local Hook edit'
            [IO.File]::WriteAllBytes($hooks, $originalHooks)
        }
        $baselineHomeFiles = @(Get-FileInventory $testHome)
        $baselineSkillFiles = @(Get-FileInventory $live)
        $baselineHooksHash = (Get-FileHash -LiteralPath $hooks).Hash

        $plan = & $install -CodexHome $testHome -FromRevision $baseline -Revision $Revision -CheckOnly | ConvertFrom-Json
        if (!$plan.checkOnly) { throw "$baseline upgrade check did not report check-only mode" }
        Assert-FileInventory $testHome $baselineHomeFiles "$baseline upgrade check"
        Assert-ProtectedFiles "$baseline upgrade check"

        $installed = & $install -CodexHome $testHome -FromRevision $baseline -Revision $Revision | ConvertFrom-Json
        if ($installed.commit -cne $plan.commit -or $installed.changes -ne $plan.changes) {
            throw "$baseline upgrade differed from the check"
        }
        Assert-TwoHookInstall
        Assert-ProtectedFiles "$baseline upgrade"
        $candidateFiles = @(Get-FileInventory $testHome)
        $check = & $install -CodexHome $testHome -Revision $Revision -CheckOnly | ConvertFrom-Json
        if ($check.changes -ne 0) { throw "$baseline upgrade did not install all candidate files" }
        Assert-FileInventory $testHome $candidateFiles 'Candidate installation check'
        Assert-Doctor
        Assert-ProtectedFiles 'Candidate doctor'

        $candidateFiles = @(Get-FileInventory $testHome)
        $null = & $install -CodexHome $testHome -FromRevision $Revision -Revision $baseline -CheckOnly
        Assert-FileInventory $testHome $candidateFiles "$baseline rollback check"
        Assert-ProtectedFiles "$baseline rollback check"
        $null = & $install -CodexHome $testHome -FromRevision $Revision -Revision $baseline
        Assert-TwoHookInstall
        Assert-FileInventory $live $baselineSkillFiles "$baseline rollback"
        if ((Get-FileHash -LiteralPath $hooks).Hash -cne $baselineHooksHash) {
            throw "$baseline rollback changed the baseline Hook configuration"
        }
        Assert-ProtectedFiles "$baseline rollback"
        Assert-Doctor
        Assert-ProtectedFiles 'Baseline doctor'
        $from = $baseline
        "PASS $baseline -> $($installed.commit) -> $baseline, check-only and rollback hashes, trust, unrelated hooks and project data verified"
    }
} finally {
    $env:CODEX_HOME = $originalHome
    $env:CODEX_THREAD_ID = $originalThread
    $rootInfo = Get-Item -LiteralPath $fixture.FullName -Force
    if ($rootInfo.FullName -ne $fixture.FullName -or $rootInfo.Name -notlike 'doc-dev-deploy-*' -or
        $rootInfo.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        ($rootInfo.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected installation fixture location' }
    Remove-Item -Recurse -Force -LiteralPath $rootInfo.FullName
}

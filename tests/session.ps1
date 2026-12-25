param([string]$Skill = "$PSScriptRoot/../skills/doc-dev")
$ErrorActionPreference = 'Stop'
$helper = (Resolve-Path "$Skill/scripts/session.ps1").Path
$stateHelper = (Resolve-Path "$Skill/scripts/state.ps1").Path
$hook = (Resolve-Path "$Skill/scripts/restore-context.ps1").Path
$preHook = (Resolve-Path "$Skill/scripts/pre-compact.ps1").Path
$entry = (Resolve-Path "$Skill/SKILL.md").Path.Replace('\','/')
$orig = $env:CODEX_THREAD_ID
$dir = [IO.Directory]::CreateTempSubdirectory('doc-dev-check-').FullName
Push-Location -LiteralPath $dir
function Test-Event([string]$Source, [string]$Thread, [string]$Expected, [string[]]$Also = @(), [switch]$NoComparison) {
    $inputJson = @{cwd=$dir;session_id=$Thread;source=$Source;hook_event_name='SessionStart'} | ConvertTo-Json
    $raw = $inputJson | pwsh -NoProfile -NonInteractive -File $hook
    if ($LASTEXITCODE) {throw 'Hook process failed'}
    if ($Expected) {
        $result = ($raw | ConvertFrom-Json).hookSpecificOutput
        if ($result.hookEventName -cne 'SessionStart' -or !$result.additionalContext.Contains($Expected) -or $raw.Contains('SECRET_MARKER')) { throw "Unexpected hook result $raw" }
        $text = $result.additionalContext
        foreach ($phrase in $Also) {
            if (!$text.Contains($phrase)) { throw "Missing recovery detail '$phrase'" }
        }
        if ($text -match 'during compaction') { throw 'Recovery assigned an unproven time to a change' }
        if ($NoComparison -and $text.Contains('differs from the saved checkpoint')) {
            throw 'Unexpected comparison with a runtime record'
        }
        if ($NoComparison -and $text.Contains('Watched files differ from saved checkpoint')) {
            throw 'Unexpected comparison with saved Watch data'
        }
        if ($Expected -ne 'recovery incomplete') {
            $previous = -1
            foreach ($token in $entry,'references/recovery.md','references/documentation.md','references/checkpoint.md','scripts/state.ps1 save') {
                $index = $text.IndexOf($token, [StringComparison]::Ordinal)
                if ($index -le $previous) { throw "Recovery guide missing or out of order: $token" }
                $previous = $index
            }
            if ($text.Contains('STATE_DATA_JSON:') -and $text.IndexOf('STATE_DATA_JSON:') -lt $previous) {
                throw 'Task content preceded the recovery rules'
            }
            if ([Text.Encoding]::UTF8.GetByteCount($text) -gt 3200) {
                throw 'Recovery prompt exceeded the byte budget'
            }
        }
    } elseif ($raw) { throw "Expected silence, got $raw" }
    "PASS $Source $Thread [$Expected]"
}
function New-TestState([string]$Status, [string]$Body, [string]$Phase = 'explore', [int]$Revision = 7) {
    $metadata = [ordered]@{
        task = 'demo'; status = $Status; phase = $Phase
        revision = $Revision; updated = '2026-01-01T00:00:00Z'
    }
    return @('# Demo', '', '```json', ($metadata | ConvertTo-Json -Compress), '```', '', $Body) -join "`n"
}
function Invoke-TestPreCompact([string]$Root, [string]$Thread, [string]$Trigger = 'manual') {
    $json = @{cwd=$Root;session_id=$Thread;trigger=$Trigger;hook_event_name='PreCompact'} | ConvertTo-Json -Compress
    $raw = $json | pwsh -NoProfile -NonInteractive -File $preHook
    if ($LASTEXITCODE -ne 0 -or $raw) { throw 'Unexpected PreCompact output' }
}
try {
    $env:CODEX_THREAD_ID='thread-1'
    $state = '.doc-dev/tasks/demo/STATE.md'
    $null = New-Item -ItemType Directory -Path docs/tasks/demo
    Set-Content -LiteralPath 'docs/tasks/demo/STATE.md' -Value "Status: active`nSECRET_MARKER"
    Test-Event compact thread-1 ''
    if ((& $helper status) -cne 'unbound' -or (Test-Path -LiteralPath '.doc-dev')) {
        throw 'Unbound queries must leave the project untouched'
    }
    $null = & $stateHelper save -TaskId demo -Body 'First local checkpoint' -Status active -Phase explore -ExpectedRevision 0
    & $helper bind -TaskId demo
    $bindingPath = '.doc-dev/sessions/thread-1.json'
    $bindingText = Get-Content -LiteralPath $bindingPath -Raw
    $binding = $bindingText | ConvertFrom-Json -AsHashtable
    if ($binding.Count -ne 3 -or $binding.sessionId -cne 'thread-1' -or $binding.taskId -cne 'demo' -or !$binding.createdAt) {
        throw 'Unexpected fields in the persisted session binding'
    }
    & $helper bind -TaskId demo
    $status = & $helper status | ConvertFrom-Json -AsHashtable
    if ($status.Count -ne 6 -or $status.status -cne 'active' -or $status.phase -cne 'explore' -or $status.revision -ne 1 -or
        (Get-Content -LiteralPath $bindingPath -Raw) -cne $bindingText) {
        throw 'Session status or repeated bind did not preserve the binding'
    }
    Test-Event compact thread-1 '.doc-dev/tasks/demo'
    Test-Event resume thread-1 'Check the current request'
    Test-Event compact thread-2 ''
    Test-Event startup thread-1 ''
    Test-Event fork thread-1 ''
    foreach ($id in 'other','../bad','CON') {
        $failed=$false
        try { & $helper bind -TaskId $id } catch { $failed=$true }
        if (!$failed) {throw 'Unexpected bind'}
    }
    foreach ($mode in 'paused','completed') {
        Set-Content -LiteralPath $state (New-TestState $mode 'Stopped')
        Test-Event compact thread-1 ''
    }
    Set-Content -LiteralPath $state 'broken'
    Test-Event compact thread-1 'recovery incomplete'
    Set-Content -LiteralPath $state (New-TestState 'active' 'Restored checkpoint')
    & $helper unbind -TaskId demo
    Test-Event resume thread-1 ''
    & $helper bind -TaskId demo
    Set-Content -LiteralPath $bindingPath '{"schemaVersion":1,"sessionId":"thread-1","taskId":"demo","createdAt":"2026-01-01T00:00:00Z"}'
    Test-Event compact thread-1 'recovery incomplete'
    Set-Content -LiteralPath $bindingPath '{'
    Test-Event compact thread-1 'recovery incomplete'

    # A fresh thread avoids modifying the intentionally corrupted binding above.
    $env:CODEX_THREAD_ID = 'thread-current'
    $original = New-TestState 'active' "LOCAL_STATE_MARKER`n- Watch: verify.log`n- Watch: ../outside.txt"
    Set-Content -LiteralPath $state -Value $original -NoNewline
    Set-Content -LiteralPath 'verify.log' -Value 'SECRET_MARKER'
    $runtime = '.doc-dev/runtime/thread-current.json'
    & git init --quiet --template= .
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize temporary Git fixture' }
    $emptyHooks = Join-Path $dir 'fixture-hooks'
    $null = New-Item -ItemType Directory -Path $emptyHooks
    & git -c "core.hooksPath=$emptyHooks" -c commit.gpgsign=false -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet --allow-empty -m fixture
    if ($LASTEXITCODE -ne 0) { throw 'Could not create temporary Git baseline' }
    $head = & git rev-parse --verify HEAD
    if ($LASTEXITCODE -ne 0) { throw 'Could not read temporary Git baseline' }
    $gitRoot = & git rev-parse --show-toplevel
    if ($LASTEXITCODE -ne 0) { throw 'Could not determine the Git fixture root' }
    $resolvedRoot = (Resolve-Path -LiteralPath $gitRoot).ProviderPath
    Invoke-TestPreCompact $dir 'thread-current'
    if (Test-Path -LiteralPath $runtime) { throw 'Unbound thread produced a runtime record' }
    & $helper bind -TaskId demo
    $null = New-Item -ItemType Directory -Path 'other-workspace'
    & git -C other-workspace init --quiet --template= .
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the unrelated workspace' }
    Invoke-TestPreCompact (Join-Path $dir 'other-workspace') 'thread-current'
    Invoke-TestPreCompact $dir 'thread-current' 'unexpected'
    if (Test-Path -LiteralPath $runtime) { throw 'Wrong cwd or trigger created runtime record' }
    Invoke-TestPreCompact $dir 'thread-current'
    $runtimeRaw = Get-Content -LiteralPath $runtime -Raw
    $runtimeData = $runtimeRaw | ConvertFrom-Json -AsHashtable
    $runtimeKeys = 'cwd','thread','task','trigger','revision','stateHash','head','files'
    if ($runtimeData.Count -ne $runtimeKeys.Count -or
        @($runtimeKeys | Where-Object { $_ -cnotin $runtimeData.Keys }).Count -or
        $runtimeData.cwd -cne $resolvedRoot -or $runtimeData.thread -cne 'thread-current' -or
        $runtimeData.task -cne 'demo' -or $runtimeData.trigger -cne 'manual' -or
        $runtimeData.files.Count -ne 1 -or !$runtimeData.files.Contains('verify.log') -or
        $runtimeData.revision -ne 7 -or $runtimeData.head -cne $head -or
        $runtimeRaw -match 'SECRET_MARKER|LOCAL_STATE_MARKER') {
        throw "Invalid runtime record for test root '$dir' and HEAD '$head': $runtimeRaw"
    }
    if ((Get-Content -LiteralPath $state -Raw) -cne $original) { throw 'PreCompact modified STATE' }
    $threadBinding = '.doc-dev/sessions/thread-current.json'
    $verifyBindingHash = (Get-FileHash -LiteralPath $threadBinding).Hash
    $exclude = & git rev-parse --path-format=absolute --git-path info/exclude
    if ($LASTEXITCODE -ne 0) { throw 'Could not locate the Git exclude file' }
    $hadExclude = Test-Path -LiteralPath $exclude
    $excludeHash = if ($hadExclude) { (Get-FileHash -LiteralPath $exclude).Hash }

    # Exercise all three comparisons with a genuine record from the prior checkpoint.
    Set-Content -LiteralPath 'verify.log' -Value 'SECRET_MARKER changed'
    $updatedState = New-TestState 'active' "LOCAL_STATE_MARKER`n- Watch: verify.log" -Revision 8
    Set-Content -LiteralPath $state -Value $updatedState -NoNewline
    & git -c "core.hooksPath=$emptyHooks" -c commit.gpgsign=false -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet --allow-empty -m next
    if ($LASTEXITCODE -ne 0) { throw 'Could not advance temporary HEAD' }
    Test-Event resume 'thread-current' 'Check the current request' -NoComparison
    if ((Get-Content -LiteralPath $runtime -Raw) -cne $runtimeRaw) { throw 'Resume consumed or rewrote runtime' }
    Test-Event compact 'thread-current' 'LOCAL_STATE_MARKER' -Also @(
        'STATE differs from the saved checkpoint (revision 7).'
        'Git HEAD differs from the saved checkpoint.'
        'Watched files differ from saved checkpoint: verify.log'
    )
    if (@(Get-ChildItem -LiteralPath '.doc-dev/runtime' -File -Force).Count) {
        throw 'Compact left files after successfully consuming runtime'
    }
    Test-Event compact 'thread-current' 'LOCAL_STATE_MARKER' -NoComparison
    Invoke-TestPreCompact $dir 'thread-current' 'auto'
    $nextRecord = Get-Content -LiteralPath $runtime -Raw | ConvertFrom-Json -AsHashtable
    if ($nextRecord.revision -ne 8 -or $nextRecord.trigger -cne 'auto' -or $nextRecord.head -ceq $head) {
        throw 'Next compaction reused the old checkpoint'
    }
    Test-Event compact 'thread-current' 'LOCAL_STATE_MARKER' -NoComparison
    if (Test-Path -LiteralPath $runtime) { throw 'Next compaction record was not consumed' }
    if ((Get-Content -LiteralPath $state -Raw) -cne $updatedState -or
        (Get-FileHash -LiteralPath $threadBinding).Hash -cne $verifyBindingHash -or
        (Test-Path -LiteralPath $exclude) -ne $hadExclude -or
        ($hadExclude -and (Get-FileHash -LiteralPath $exclude).Hash -cne $excludeHash)) {
        throw 'Hook changed STATE, session binding or Git exclusion configuration'
    }
    # A workspace-local decoy must not redirect the recovery entry point.
    Set-Content -LiteralPath SKILL.md -Value 'SECRET_MARKER'
    # Both later phases can recover from STATE alone.
    foreach ($phase in 'plan','develop') {
        Set-Content -LiteralPath $state (New-TestState 'active' ('中文检查点' * 100) $phase)
        Test-Event compact 'thread-current' "Phase: $phase"
        Test-Event resume 'thread-current' '中文检查点'
    }
    Set-Content -LiteralPath $state -Value $original -NoNewline
    Set-Content -LiteralPath $runtime '{'
    Test-Event compact 'thread-current' 'Pre-compaction record unavailable or invalid. Verify the workspace directly.' -NoComparison
    if (Test-Path -LiteralPath $runtime) { throw 'Malformed runtime record was left available for reuse' }
    Set-Content -LiteralPath $state (New-TestState 'active' ('SECRET_MARKER' * 500))
    Test-Event compact 'thread-current' 'STATE exceeds the injection budget'
    foreach ($mode in 'paused','completed','blocked') {
        Set-Content -LiteralPath $state -Value $original -NoNewline
        Invoke-TestPreCompact $dir 'thread-current'
        Set-Content -LiteralPath $state (New-TestState $mode 'assert no automatic action')
        $expected = if ($mode -ceq 'blocked') { 'Check the current request' } else { '' }
        Test-Event compact 'thread-current' $expected -NoComparison
        if (!(Test-Path -LiteralPath $runtime)) { throw "Restore touched the runtime of a $mode task" }
        Invoke-TestPreCompact $dir 'thread-current'
        if (Test-Path -LiteralPath $runtime) { throw "PreCompact retained or regenerated runtime for a $mode task" }
    }
    # Simulate a lost SessionStart, followed by rebinding the same task and missing PreCompact.
    Set-Content -LiteralPath $state -Value $original -NoNewline
    Invoke-TestPreCompact $dir 'thread-current'
    $oldRuntime = Get-Content -LiteralPath $runtime -Raw
    & $helper unbind -TaskId demo
    Invoke-TestPreCompact $dir 'thread-current'
    Test-Event compact 'thread-current' ''
    if ((Get-Content -LiteralPath $runtime -Raw) -cne $oldRuntime) { throw 'Unbound hooks changed an existing runtime record' }
    & $helper bind -TaskId demo
    (Get-Item -LiteralPath $runtime).LastWriteTimeUtc = [DateTime]::UtcNow.AddMinutes(-1)
    Set-Content -LiteralPath 'verify.log' -Value 'SECRET_MARKER newer than the abandoned record'
    Test-Event compact 'thread-current' 'LOCAL_STATE_MARKER' -NoComparison
    if (Test-Path -LiteralPath $runtime) { throw 'Abandoned runtime record was left available for reuse' }
    Invoke-TestPreCompact $dir 'thread-current'
    $currentBinding = Get-Content -LiteralPath $threadBinding -Raw
    Set-Content -LiteralPath $threadBinding -Value '{'
    $runtimeHash = (Get-FileHash -LiteralPath $runtime).Hash
    Invoke-TestPreCompact $dir 'thread-current'
    Test-Event compact 'thread-current' 'recovery incomplete' -NoComparison
    if ((Get-FileHash -LiteralPath $runtime).Hash -cne $runtimeHash) {
        throw 'Hooks with a damaged binding changed an existing runtime record'
    }
    Set-Content -LiteralPath $threadBinding -Value $currentBinding -NoNewline
    Test-Event compact 'thread-current' 'LOCAL_STATE_MARKER' -NoComparison
    Invoke-TestPreCompact $dir 'thread-current'
    $previousTaskRuntime = Get-Content -LiteralPath $runtime -Raw
    & $helper unbind -TaskId demo
    $null = & $stateHelper save -TaskId replacement -Body 'Replacement checkpoint' -Status active -Phase plan -ExpectedRevision 0
    & $helper bind -TaskId replacement
    # A delayed publication after rebinding is recent, but its task ID must still match.
    Set-Content -LiteralPath $runtime -Value $previousTaskRuntime -NoNewline
    Test-Event compact 'thread-current' 'Replacement checkpoint' -NoComparison
    if (Test-Path -LiteralPath $runtime) { throw 'Runtime from the prior task was left available for reuse' }
    'PASS isolated session suite'
} finally {
    $env:CODEX_THREAD_ID=$orig
    Pop-Location
    if ((Resolve-Path -LiteralPath $dir).Path -eq $dir -and (Split-Path -Leaf $dir) -like 'doc-dev-check-*' -and (Split-Path -Parent $dir) -eq [IO.Path]::GetTempPath().TrimEnd('\','/')) {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}

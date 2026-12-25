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
function Test-Event([string]$Source,[string]$Thread,[string]$Expected) {
    $inputJson = @{cwd=$dir;session_id=$Thread;source=$Source;hook_event_name='SessionStart'} | ConvertTo-Json
    $raw = $inputJson | pwsh -NoProfile -NonInteractive -File $hook
    if ($LASTEXITCODE) {throw 'Hook process failed'}
    if ($Expected) {
        $result = ($raw | ConvertFrom-Json).hookSpecificOutput
        if ($result.hookEventName -cne 'SessionStart' -or !$result.additionalContext.Contains($Expected) -or $raw.Contains('SECRET_MARKER')) { throw "Unexpected hook result $raw" }
        $text = $result.additionalContext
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
            if ($text.Contains('STATE_DATA_JSON:') -and [Text.Encoding]::UTF8.GetByteCount($text) -gt 3200) {
                throw 'Injected STATE beyond the byte budget'
            }
        }
    } elseif ($raw) { throw "Expected silence, got $raw" }
    "PASS $Source $Thread [$Expected]"
}
function New-TestState([string]$Status, [string]$Body, [string]$Phase = 'explore') {
    $metadata = [ordered]@{
        task = 'demo'; status = $Status; phase = $Phase
        revision = 7; updated = '2026-01-01T00:00:00Z'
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
    Invoke-TestPreCompact $dir 'thread-current'
    if (Test-Path -LiteralPath $runtime) { throw 'Unbound thread produced a runtime record' }
    & $helper bind -TaskId demo
    $null = New-Item -ItemType Directory -Path 'other-workspace'
    Invoke-TestPreCompact (Join-Path $dir 'other-workspace') 'thread-current'
    Invoke-TestPreCompact $dir 'thread-current' 'unexpected'
    if (Test-Path -LiteralPath $runtime) { throw 'Wrong cwd or trigger created runtime record' }
    Invoke-TestPreCompact $dir 'thread-current'
    $runtimeRaw = Get-Content -LiteralPath $runtime -Raw
    $runtimeData = $runtimeRaw | ConvertFrom-Json -AsHashtable
    if ($runtimeData.files.Count -ne 1 -or !$runtimeData.files.Contains('verify.log') -or
        $runtimeData.revision -ne 7 -or $runtimeData.head -cne $head -or
        $runtimeRaw -match 'SECRET_MARKER|LOCAL_STATE_MARKER') {
        throw 'Invalid runtime record'
    }
    if ((Get-Content -LiteralPath $state -Raw) -cne $original) { throw 'PreCompact modified STATE' }
    Test-Event compact 'thread-current' 'LOCAL_STATE_MARKER'
    Test-Event resume 'thread-current' 'Check the current request'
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
    Test-Event compact 'thread-current' 'Pre-compaction record unavailable or invalid'
    Set-Content -LiteralPath $state (New-TestState 'active' ('SECRET_MARKER' * 500))
    Test-Event compact 'thread-current' 'STATE exceeds the injection budget'
    foreach ($mode in 'paused','completed','blocked') {
        Set-Content -LiteralPath $state (New-TestState $mode 'assert no automatic action')
        Invoke-TestPreCompact $dir 'thread-current'
        if ((Get-Content -Raw -LiteralPath $runtime).Trim() -cne '{') { throw "$mode task wrote a new runtime record" }
        $expected = if ($mode -ceq 'blocked') { 'Check the current request' } else { '' }
        Test-Event compact 'thread-current' $expected
    }
    'PASS isolated session suite'
} finally {
    $env:CODEX_THREAD_ID=$orig
    Pop-Location
    if ((Resolve-Path -LiteralPath $dir).Path -eq $dir -and (Split-Path -Leaf $dir) -like 'doc-dev-check-*' -and (Split-Path -Parent $dir) -eq [IO.Path]::GetTempPath().TrimEnd('\','/')) {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}

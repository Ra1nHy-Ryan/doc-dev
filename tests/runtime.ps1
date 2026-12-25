. "$PSScriptRoot/test-common.ps1"
# Exercise the real hooks with a controlled stdin and cleanup faults.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$scripts = (Resolve-Path -LiteralPath "$PSScriptRoot/../skills/doc-dev/scripts").ProviderPath
. "$scripts/hook-common.ps1"

function Invoke-RuntimeEvent([string]$Directory, [string]$Event, [string]$Fault = '') {
    $inputEvent = @{ cwd=$Directory; session_id='thread'; hook_event_name=$Event }
    if ($Event -eq 'PreCompact') {
        $inputEvent.trigger = 'manual'
        $hook = 'pre-compact.ps1'
    } else {
        $inputEvent.source = 'compact'
        $hook = 'restore-context.ps1'
    }
    # Limit the fault to the retirement step, in this call's scope.
    if ($Fault) {
        function Remove-Item([string]$LiteralPath, $ErrorAction) {
            if (!$LiteralPath.EndsWith('.claimed')) { throw 'Attempt to delete an unclaimed file' }
            if ($Fault -eq 'denied') { throw 'Simulated deletion failure' }
            if ($Fault -eq 'late') {
                [IO.File]::WriteAllText($runtimePath, $nextRecord)
                Microsoft.PowerShell.Management\Remove-Item -LiteralPath $LiteralPath -ErrorAction Stop
            }
        }
    }
    $reader = [IO.StringReader]::new(($inputEvent | ConvertTo-Json -Compress))
    $savedInput = [Console]::In
    $savedError = [Console]::Error
    $diagnostic = [IO.StringWriter]::new()
    try {
        [Console]::SetIn($reader)
        [Console]::SetError($diagnostic)
        $output = & "$scripts/$hook"
        if ($Fault -eq 'denied' -and !$diagnostic.ToString().Contains('could not delete')) {
            throw 'Deletion failure went unreported'
        }
        if ($Fault -ne 'denied' -and $diagnostic.ToString()) { throw $diagnostic.ToString() }
        if ($output) { return ($output | ConvertFrom-Json).hookSpecificOutput.additionalContext }
    } finally {
        [Console]::SetIn($savedInput)
        [Console]::SetError($savedError)
        $reader.Dispose()
        $diagnostic.Dispose()
    }
}

$original = $env:CODEX_THREAD_ID
$fixture = [IO.Directory]::CreateTempSubdirectory('doc-dev-runtime-')
$root = $fixture.FullName
$child = $fixture.CreateSubdirectory('src').FullName
$runtimePath = Join-Path $root '.doc-dev/runtime/thread.json'
$diff = 'Watched files differ from saved checkpoint: test.log'
Push-Location -LiteralPath $root
$testFailed = $false
try {
    $env:CODEX_THREAD_ID = 'thread'
    $null = & "$scripts/state.ps1" save -TaskId demo -Status active -Phase develop -ExpectedRevision 0 -Body "TEST_BODY`n- Watch: test.log"
    $null = & "$scripts/session.ps1" bind -TaskId demo
    Invoke-RuntimeEvent $child PreCompact
    if (!(Test-Path -LiteralPath $runtimePath) -or (Test-Path -LiteralPath 'src/.doc-dev')) { throw 'Non-Git root missed' }
    $env:CODEX_THREAD_ID = 'unrelated'
    Set-Content -LiteralPath .doc-dev/sessions/unrelated.json -Value '{'
    if (!(Invoke-RuntimeEvent $child SessionStart).Contains('TEST_BODY')) { throw 'Recovery used environment identity' }
    Invoke-RuntimeEvent $child PreCompact
    $env:CODEX_THREAD_ID = 'thread'
    $held = Enter-DocTaskLock $root demo -ExistingOnly
    try {
        $message = Invoke-RuntimeEvent $child SessionStart
        if ($message -notmatch 'recovery incomplete' -or $message.Contains('TEST_BODY') -or !(Test-Path $runtimePath)) {
            throw 'Busy recovery consumed a record or resumed stale work'
        }
    } finally { Close-DocResource $held }
    # Run the real entry point against a fixture that changes the binding just
    # before lock acquisition. Exercise both task switches and same-task rebinds.
    $shim = $fixture.CreateSubdirectory('rebind').FullName
    Copy-Item -LiteralPath "$scripts/restore-context.ps1" -Destination $shim
    Set-Content -LiteralPath "$shim/hook-common.ps1" -Value @'
. "$realScripts/hook-common.ps1"
$originalLock = ${function:Enter-DocTaskLock}
function Enter-DocTaskLock($Root, $Task, [switch]$ExistingOnly) {
    [IO.File]::WriteAllText($bindingFile, $replacementBinding)
    & $originalLock $Root $Task -ExistingOnly:$ExistingOnly
}
'@
    $bindingFile = Join-Path $root '.doc-dev/sessions/thread.json'
    $initialBinding = [IO.File]::ReadAllText($bindingFile)
    $realScripts = $scripts
    foreach ($newId in 'demo','other') {
        $replacementBinding = @{sessionId='thread'; taskId=$newId; createdAt='2020-01-01T00:00:00Z'} | ConvertTo-Json
        $beforeClaim = (Get-FileHash -LiteralPath $runtimePath).Hash
        try {
            $scripts = $shim
            $message = Invoke-RuntimeEvent $child SessionStart
            if ([IO.File]::ReadAllText($bindingFile) -cne $replacementBinding -or
                $message -notmatch 'recovery incomplete' -or $message.Contains('TEST_BODY') -or
                (Get-FileHash -LiteralPath $runtimePath).Hash -cne $beforeClaim) {
                throw "Late recovery crossed a binding change ($newId)"
            }
        } finally {
            $scripts = $realScripts
            [IO.File]::WriteAllText($bindingFile, $initialBinding)
        }
    }
    'PASS compact recovery rejects changed task or changed binding generation'
    Remove-Item -LiteralPath .doc-dev/sessions/unrelated.json
    $null = & "$scripts/git.ps1" ensure -ProjectRoot $root
    Set-Content -LiteralPath test.log -Value 'first'
    Invoke-RuntimeEvent $child PreCompact
    $prior = Get-Content -LiteralPath $runtimePath -Raw | ConvertFrom-Json -AsHashtable
    if ($prior.cwd -cne (Get-DocGitRoot $root) -or !$prior.files['test.log']) { throw 'Git root or relative Watch missed' }
    if (Invoke-RuntimeEvent $root SessionStart | Select-String -SimpleMatch $diff) { throw 'Previous cycle survived invalidation' }
    'PASS default roots, cross-directory Watch and interrupted cycle replacement'

    Invoke-RuntimeEvent $root PreCompact
    Add-Content -LiteralPath test.log -Value 'second'
    $message = Invoke-RuntimeEvent $child SessionStart denied
    if (!$message.Contains($diff) -or !$message.Contains('TEST_BODY')) { throw 'Cleanup failure masked recovery' }
    $claims = @(Get-ChildItem -LiteralPath .doc-dev/runtime -Filter '*.claimed' -File)
    if ($claims.Count -ne 1 -or (Test-Path -LiteralPath $runtimePath)) { throw 'Failed cleanup left a reusable record' }
    if ((Invoke-RuntimeEvent $child SessionStart).Contains($diff)) { throw 'Replayed a claimed record' }
    'PASS failed delete leaves isolated evidence, preserves hint and prevents replay'

    Invoke-RuntimeEvent $root PreCompact
    $next = Get-Content -LiteralPath $runtimePath -Raw | ConvertFrom-Json -AsHashtable
    $next.trigger = 'auto'
    $nextRecord = $next | ConvertTo-Json -Depth 5 -Compress
    $null = Invoke-RuntimeEvent $root SessionStart late
    if ([IO.File]::ReadAllText($runtimePath) -cne $nextRecord) { throw 'Late cleanup lost the next record' }
    Add-Content -LiteralPath test.log -Value 'third'
    if (!(Invoke-RuntimeEvent $root SessionStart).Contains($diff)) { throw 'Next record was not usable' }
    'PASS delayed cleanup preserves the next cycle'

    Invoke-RuntimeEvent $root PreCompact
    $held = Receive-DocHookSnapshot $root 'thread'
    if (!$held -or (Receive-DocHookSnapshot $root 'thread')) { throw 'Duplicate claim' }
    Add-Content -LiteralPath test.log -Value 'fourth'
    if ((Invoke-RuntimeEvent $root SessionStart).Contains($diff)) { throw 'Replayed interrupted claim' }
    Remove-DocHookClaim $held
    foreach ($invalid in @(
        $nextRecord.Replace('"thread":"thread"', '"thread":"other"')
        $nextRecord.Replace('"task":"demo"', '"task":"demo","task":"demo"')
        $nextRecord.Replace('"task":"demo"', '"task":"other"')
        $nextRecord.Replace('"revision":1', '"revision":20')
        $nextRecord.Replace('"trigger":"auto"', '"schema":1,"trigger":"auto"')
        $nextRecord.Replace('"test.log":', '"test.log":null,"test.log":')
        $nextRecord.Replace('"length":', '"length":0,"length":')
        ('x' * 8193)
    )) {
        if ($invalid -ceq $nextRecord) { throw 'Fixture did not change' }
        [IO.File]::WriteAllText($runtimePath, $invalid)
        $message = Invoke-RuntimeEvent $root SessionStart
        if (!$message.Contains('TEST_BODY') -or $message.Contains($diff) -or (Test-Path -LiteralPath $runtimePath)) {
            throw 'Invalid data caused a comparison or lost the current checkpoint'
        }
    }
    'PASS interrupted claim, duplicate consumption, wrong owner, damaged and oversized data'
} catch {
    $testFailed = $true
    throw
} finally {
    Invoke-TestCleanup -FixturePath $root -TestFailed $testFailed -Cleanup {
        Pop-Location
        $env:CODEX_THREAD_ID = $original
        $actual = Get-Item -LiteralPath $root -Force
        if ($actual.FullName -ne $root -or $actual.Name -notlike 'doc-dev-runtime-*' -or
            $actual.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
            ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected runtime fixture location' }
        Remove-Item -LiteralPath $actual.FullName -Recurse -Force
    }
}

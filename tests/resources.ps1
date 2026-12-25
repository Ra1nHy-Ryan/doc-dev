. "$PSScriptRoot/test-common.ps1"
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$installer = "$PSScriptRoot/../tools/install.ps1"
$scripts = (Resolve-Path -LiteralPath "$PSScriptRoot/../skills/doc-dev/scripts").ProviderPath
. "$scripts/hook-common.ps1"
. "$scripts/doctor-hooks.ps1"

function Invoke-WithCleanupFault([scriptblock]$Operation) {
    $log = [IO.StringWriter]::new()
    $savedError = [Console]::Error
    $result = $failure = $null
    function Remove-Item([string]$LiteralPath, $ErrorAction) {
        if (!$LiteralPath.EndsWith('.tmp') -or ![IO.File]::Exists($LiteralPath)) { throw 'Unowned temp path' }
        throw 'Simulated cleanup failure'
    }
    try {
        [Console]::SetError($log)
        try { $result = & $Operation }
        catch { $failure = $_.Exception.Message }
        [pscustomobject]@{ output=$result; diagnostic=$log.ToString(); failure=$failure }
    } finally {
        [Console]::SetError($savedError)
        $log.Dispose()
    }
}

function Invoke-DoctorFixtureReply([string]$InputText) {
    $reader = [IO.StringReader]::new($InputText)
    try { Read-DocDoctorReply $reader ([Diagnostics.Stopwatch]::StartNew()) 2 }
    finally { $reader.Dispose() }
}

# Both errors must stay visible. A cleanup-only failure still fails the suite.
foreach ($bodyFails in $false,$true) {
    foreach ($cleanupFails in $false,$true) {
        $saved = [Console]::Error
        $diagnostics = [IO.StringWriter]::new()
        $observed = $null
        try {
            [Console]::SetError($diagnostics)
            try {
                if ($bodyFails) { throw 'primary' }
            } finally {
                Invoke-TestCleanup -FixturePath 'test-path' -TestFailed $bodyFails -Cleanup {
                    if ($cleanupFails) { throw 'secondary' }
                }
            }
        } catch { $observed = $_.Exception.Message }
        finally {
            [Console]::SetError($saved)
            $text = $diagnostics.ToString()
            $diagnostics.Dispose()
        }
        $expected = if ($bodyFails) { 'primary' } elseif ($cleanupFails) { 'secondary' }
        if ($observed -cne $expected -or (($bodyFails -and $cleanupFails) -ne ($text -match 'test-path.*secondary'))) {
            throw "Wrong cleanup result for body=$bodyFails cleanup=$cleanupFails"
        }
    }
}
'PASS cleanup success, primary failure, cleanup-only failure and double failure'

$fixture = [IO.Directory]::CreateTempSubdirectory('doc-dev-resources-').FullName
$oldThread = $env:CODEX_THREAD_ID
$oldCodexHome = $env:CODEX_HOME
$testFailed = $false
try {
    $partialPath = Join-Path $fixture 'partial.tmp'
    $partial = Invoke-WithCleanupFault {
        Write-DocTempFile $partialPath { param($file) $file.WriteByte(42); throw 'Partial write' }
    }
    if ($partial.failure -cne 'Partial write' -or $partial.diagnostic -notmatch 'Simulated cleanup failure' -or
        [IO.File]::ReadAllBytes($partialPath).Length -ne 1) { throw 'Lost partial write diagnostic' }
    $collision = Invoke-WithCleanupFault {
        Write-DocTempFile $partialPath { throw 'Unexpected second writer' }
    }
    if (!$collision.failure -or $collision.diagnostic -or [IO.File]::ReadAllBytes($partialPath)[0] -ne 42) {
        throw 'Attempted to clean up a file that was never acquired'
    }
    Remove-Item -LiteralPath $partialPath
    'PASS partial STATE/binding write and failed acquisition preserve first error and ownership'

    $broken = [IO.Directory]::CreateDirectory((Join-Path $fixture 'broken-install')).FullName
    $export = Invoke-WithCleanupFault {
        function git {
            if (($args -contains 'hash-object') -and $args[-1].EndsWith('.tmp')) {
                $global:LASTEXITCODE = 9
                return
            }
            & (Get-Command git -CommandType Application -TotalCount 1).Source @args
        }
        & $installer -Revision HEAD -CodexHome $broken
    }
    if ($export.failure -notmatch '^Cannot hash .*\.tmp$' -or $export.diagnostic -notmatch 'Simulated cleanup failure') {
        throw "Incorrect install export result $($export | ConvertTo-Json -Compress)"
    }

    $working = [IO.Directory]::CreateDirectory((Join-Path $fixture 'working-install')).FullName
    $null = & $installer -Revision HEAD -CodexHome $working
    $before = Get-FileHash -LiteralPath (Join-Path $working 'hooks.json')
    $cleanup = Invoke-WithCleanupFault { & $installer -Revision HEAD -CodexHome $working }
    if ($cleanup.failure -or $cleanup.diagnostic -notmatch 'Simulated cleanup failure' -or
        ($cleanup.output | ConvertFrom-Json).changes -ne 0 -or
        (Get-FileHash -LiteralPath $before.Path).Hash -cne $before.Hash) {
        throw "Incorrect install cleanup result $($cleanup | ConvertTo-Json -Compress)"
    }
    'PASS installer preserves export failure and reports cleanup, with valid JSON on success'

    $env:CODEX_THREAD_ID = 'resource-thread'
    Push-Location -LiteralPath $fixture
    try {
        $null = & "$scripts/state.ps1" save -TaskId resources -Status active -Phase develop -ExpectedRevision 0 -Body 'Resource fixture'
        $null = & "$scripts/session.ps1" bind -TaskId resources
        $collision = Join-Path $fixture '.doc-dev/runtime/resource-thread.json'
        $null = [IO.Directory]::CreateDirectory($collision)
        $inputData = @{ cwd=$fixture; session_id='resource-thread'; trigger='manual'; hook_event_name='PreCompact' }
        $reader = [IO.StringReader]::new(($inputData | ConvertTo-Json -Compress))
        $savedInput = [Console]::In
        try {
            [Console]::SetIn($reader)
            $hook = Invoke-WithCleanupFault { & "$scripts/pre-compact.ps1" }
        } finally {
            [Console]::SetIn($savedInput)
            $reader.Dispose()
        }
        if ($hook.failure -or $hook.output -or
            $hook.diagnostic -notmatch '(?s)could not record the pre-compaction checkpoint.+could not delete.+Simulated cleanup failure' -or
            !(Test-Path -LiteralPath $collision -PathType Container)) {
            throw "Incorrect Hook result $($hook | ConvertTo-Json -Compress)"
        }
        $guardCheck = Enter-DocTaskLock $fixture resources -ExistingOnly
        try {
            $tempFiles = @(Get-ChildItem -LiteralPath (Split-Path -Parent $collision) -File -Filter '*.tmp')
            if ($tempFiles.Count -ne 1) { throw 'Expected one file after simulated cleanup failure' }
            $tempCheck = [IO.File]::Open($tempFiles[0].FullName, 'Open', 'Read', 'None')
            $tempCheck.Dispose()
        } finally { $guardCheck.Dispose() }
    } finally { Pop-Location }
    'PASS Hook preserves publication failure and reports cleanup without overwriting a pre-existing path'

    $fakeInput = [pscustomobject]@{}
    $fakeInput | Add-Member ScriptMethod Close { throw 'Simulated stdin close failure' }
    $fakeProcess = [pscustomobject]@{ HasExited=$false; StandardInput=$fakeInput; Killed=$false; Disposed=$false }
    $fakeProcess | Add-Member ScriptMethod WaitForExit { param($Milliseconds) return $this.Killed }
    $fakeProcess | Add-Member ScriptMethod Kill { $this.Killed = $true }
    $fakeProcess | Add-Member ScriptMethod Dispose { $this.Disposed = $true; throw 'Simulated handle release failure' }
    $issues = @('Simulated request failure') + @(Close-DocDoctorProcess $fakeProcess $true)
    $parsed = @{ issues=$issues } | ConvertTo-Json -Compress | ConvertFrom-Json
    if ($parsed.issues.Count -ne 3 -or $parsed.issues[0] -cne 'Simulated request failure' -or
        $parsed.issues[1] -notmatch 'stdin close failure' -or $parsed.issues[2] -notmatch 'handle release failure' -or
        !$fakeProcess.Killed -or !$fakeProcess.Disposed) { throw 'Doctor stopped cleanup early or masked its primary error' }
    $env:CODEX_HOME = $working
    $env:CODEX_THREAD_ID = $null
    $launch = Invoke-WithCleanupFault {
        function Get-Command([string]$Name, $CommandType, $ErrorAction) {
            if ($Name -eq 'codex.exe') { throw 'Simulated app-server launch failure' }
            Microsoft.PowerShell.Core\Get-Command $Name
        }
        & "$scripts/doctor.ps1"
    }
    $launchReport = $launch.output | ConvertFrom-Json
    if ($launch.failure -or $launchReport.issues.Count -ne 1 -or
        $launchReport.issues[0] -cne 'Simulated app-server launch failure') {
        throw "Malformed doctor report after launch failure $($launch | ConvertTo-Json -Compress)"
    }
    'PASS doctor attempts shutdown after stdin failure and retains ordered diagnostics in JSON'

    $response = @'
{"method":"notice","params":{}}
{"id":1,"result":{}}
{"id":2,"result":{"data":[{"skills":[]}]}}
'@
    $rows = @(Get-DocDoctorListRow (Invoke-DoctorFixtureReply $response) 'skills')
    if ($rows.Count -ne 1 -or $rows[0]['skills'].Count) { throw 'Doctor did not read the successful reply' }
    foreach ($case in @(
        @{json='{"id":2,"error":{"message":"Simulated protocol failure"}}'; expected='Simulated protocol failure'}
        @{json='{"result":{}}'; expected='missing an id'}
        @{json='{"id":2}'; expected='missing a result'}
        @{json='{"id":2,"error":{}}'; expected='missing an error message'}
    )) {
        $failure = $null
        try { $null = Invoke-DoctorFixtureReply $case.json }
        catch { $failure = $_.Exception.Message }
        if ($failure -notlike "*$($case.expected)*") { throw "Incorrect doctor reply diagnostic for $($case.json)" }
    }
    $failure = $null
    try { $null = Get-DocDoctorListRow @{data=@(@{})} 'skills' }
    catch { $failure = $_.Exception.Message }
    if ($failure -notlike '*missing the entries*') { throw 'Missing list entries were treated as an empty list' }
    'PASS doctor accepts notifications and success and rejects missing required fields under strict mode'

    $pending = [Threading.Tasks.TaskCompletionSource[string]]::new()
    if (Get-DocDoctorStderrSummary $pending.Task) { throw 'Doctor reported incomplete stderr' }
    $pending.SetException([IO.IOException]::new('Simulated stderr read failure'))
    if (Get-DocDoctorStderrSummary $pending.Task) { throw 'Doctor reported failed stderr' }
    $null = $pending.Task.Exception
    if (Get-DocDoctorStderrSummary ([Threading.Tasks.Task]::FromResult('PRIVATE_VALUE'))) {
        throw 'Doctor reported unrecognized stderr'
    }
    $summary = Get-DocDoctorStderrSummary ([Threading.Tasks.Task]::FromResult('database is locked at PRIVATE_PATH'))
    $reportWithSummary = @{issues=@('Original failure', $summary)} | ConvertTo-Json -Compress | ConvertFrom-Json
    if ($reportWithSummary.issues[0] -cne 'Original failure' -or
        $reportWithSummary.issues[1] -cne 'Codex app-server stderr indicates a database lock.') {
        throw 'Doctor lost the original failure or included raw stderr'
    }
    'PASS doctor summarizes only completed and recognized stderr without exposing process output'
} catch {
    $testFailed = $true
    throw
} finally {
    Invoke-TestCleanup -FixturePath $fixture -TestFailed $testFailed -Cleanup {
        $env:CODEX_THREAD_ID = $oldThread
        $env:CODEX_HOME = $oldCodexHome
        $actual = Get-Item -LiteralPath $fixture -Force
        if ($actual.FullName -ne $fixture -or $actual.Name -notlike 'doc-dev-resources-*' -or
            $actual.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
            ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected resource fixture location' }
        Remove-Item -LiteralPath $actual.FullName -Recurse -Force
    }
}

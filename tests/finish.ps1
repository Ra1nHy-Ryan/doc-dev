. "$PSScriptRoot/test-common.ps1"
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$scripts = (Resolve-Path "$PSScriptRoot/../skills/doc-dev/scripts").ProviderPath
$state = "$scripts/state.ps1"
$session = "$scripts/session.ps1"
$finish = "$scripts/finish.ps1"
function Assert-Finish($Value, $Reason) { if (!$Value) { throw $Reason } }
function Invoke-Completion($Record) {
    & $finish -TaskId demo -ExpectedRevision $Record.revision -ExpectedContentHash $Record.contentHash | ConvertFrom-Json
}
function Assert-FinishRejected($Record, $Pattern) {
    try { Invoke-Completion $Record }
    catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw 'Stale or busy finish succeeded'
}

$previous = $env:CODEX_THREAD_ID
foreach ($git in $false,$true) {
    $root = [IO.Directory]::CreateTempSubdirectory('doc-dev-finish-').FullName
    Push-Location -LiteralPath $root
    $testFailed = $false
    try {
        $env:CODEX_THREAD_ID = 'one'
        if ($git) {
            $null = & "$scripts/git.ps1" ensure -ProjectRoot $root
            $null = & "$scripts/git.ps1" prepare -ProjectRoot $root
            $exclude = (Get-FileHash .git/info/exclude).Hash
        }
        Set-Content -LiteralPath PLAN.md -Value 'Accepted'
        $null = & $state save -TaskId other -Body protected -Status active -Phase plan -ExpectedRevision 0
        $first = & $state save -TaskId demo -Body work -Status active -Phase develop -ExpectedRevision 0 | ConvertFrom-Json
        $null = & $session bind -TaskId demo
        Assert-FinishRejected $first 'completed'
        $eventJson = @{cwd=$root;session_id='one';hook_event_name='PreCompact';trigger='auto'} | ConvertTo-Json
        $eventJson | pwsh -NoProfile -File "$scripts/pre-compact.ps1"
        $runtime = '.doc-dev/runtime/one.json'
        Assert-Finish (Test-Path $runtime) 'Missing runtime fixture'
        $task = '.doc-dev/tasks/demo'
        $binding = '.doc-dev/sessions/one.json'
        if ($git) {
            $snapshot = & "$scripts/snapshot.ps1" save -TaskId demo -Path 'PLAN.md' | ConvertFrom-Json
            $snapshotPath = ".doc-dev/snapshots/demo/$($snapshot.snapshotId)"
            Assert-Finish (Test-Path $snapshotPath) 'Missing snapshot fixture'
        }
        $done = & $state save -TaskId demo -Body verified -Status completed -ExpectedRevision 1 -ExpectedContentHash $first.contentHash | ConvertFrom-Json
        $held = [IO.File]::Open((Join-Path $root "$task/state.lock"), 'Open', 'ReadWrite', 'None')
        try { Assert-FinishRejected $done 'lock' } finally { $held.Dispose() }
        $reopen = & $state save -TaskId demo -Body reopened -Status active -Reopen -ExpectedRevision 2 -ExpectedContentHash $done.contentHash | ConvertFrom-Json
        Assert-FinishRejected $done 'completed|changed'
        Assert-Finish ((Test-Path $binding) -and (Test-Path $runtime)) 'Lost resources before completion'
        $done = & $state save -TaskId demo -Body verified -Status completed -ExpectedRevision 3 -ExpectedContentHash $reopen.contentHash | ConvertFrom-Json
        $beforeEncoding = @([Console]::InputEncoding.CodePage, [Console]::OutputEncoding.CodePage) -join '/'
        Set-Content .doc-dev/sessions/legacy.json '{"taskDir":"old"}'
        $report = Invoke-Completion $done
        Assert-Finish ($report.retained[0].reason -match 'sessions/legacy.json' -and (Test-Path $binding)) 'Missing binding diagnostic'
        Remove-Item -LiteralPath .doc-dev/sessions/legacy.json
        if ($git) {
            git add -f -- $runtime
            $report = Invoke-Completion $done
            Assert-Finish ($report.retained[0].reason -match 'Git tracks' -and !$report.removed.Count -and (Test-Path $binding)) 'Tracked runtime was cleaned'
            git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm tracked
            git rm -q --cached -- $runtime
            $report = Invoke-Completion $done
            Assert-Finish ($report.retained[0].reason -match 'Git tracks' -and (Test-Path $runtime)) 'HEAD-only runtime was cleaned'
            git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm untracked
            if ($LASTEXITCODE) { throw 'Could not prepare tracking fixture' }
        }
        Assert-Finish ($beforeEncoding -eq (@([Console]::InputEncoding.CodePage, [Console]::OutputEncoding.CodePage) -join '/')) 'Failed finish changed encoding'
        . "$scripts/common.ps1"
        $publishing = Enter-DocBindingPublication $root 'one'
        try { $report = Invoke-Completion $done } finally { Close-DocResource $publishing }
        Assert-Finish ($report.retained.Count -and (Test-Path $binding)) 'Overlapped binding publication'
        $original = Get-Content $binding -Raw
        Set-Content $binding ($original.Replace('"demo"', '"other"'))
        $report = Invoke-Completion $done
        Assert-Finish ($report.retained.Count -and (Test-Path $runtime) -and ((& $session status | ConvertFrom-Json).taskId -eq 'other')) 'Rebound thread was changed'
        Set-Content $binding $original
        Set-Content .doc-dev/sessions/two.json ($original.Replace('"one"', '"two"'))
        $report = Invoke-Completion $done
        Assert-Finish ($report.retained.Count -and (Test-Path $binding)) 'Second user ignored'
        Remove-Item -LiteralPath .doc-dev/sessions/two.json
        if ($IsWindows) {
            $held = [IO.File]::Open((Join-Path $root $binding), 'Open', 'Read', 'Read')
            try { $report = Invoke-Completion $done } finally { $held.Dispose() }
            Assert-Finish ($report.retained.Count -and (Test-Path $binding) -and (Test-Path $runtime)) 'Failed unbind lost recovery data'
        }
        # Interrupt after unbind. A replacement record must survive.
        $raw = Get-Content -LiteralPath $runtime -Raw
        $replacement = $raw.Replace('"task":"demo"', '"task":"other"')
        Assert-Finish ($raw -cne $replacement) 'Runtime fixture not changed'
        Set-Content -LiteralPath $runtime -Value $replacement -NoNewline
        $report = Invoke-Completion $done
        Assert-Finish ($report.retained.Count -and !(Test-Path $binding) -and (Get-Content $runtime -Raw) -ceq $replacement) 'Deleted replacement runtime'
        Set-Content -LiteralPath $runtime -Value $raw -NoNewline
        Set-Content -LiteralPath "$task/unknown" -Value 'user file'
        $report = Invoke-Completion $done
        Assert-Finish ($report.retained.Count -and !(Test-Path $binding) -and !(Test-Path $runtime) -and (Test-Path "$task/unknown") -and (Test-Path "$task/STATE.md")) 'Unsafe partial cleanup'
        if ($git) { Assert-Finish (!(Test-Path $snapshotPath)) 'Verified snapshot was not retired' }
        Remove-Item -LiteralPath "$task/unknown"
        if ($IsWindows) {
            $held = [IO.File]::Open((Join-Path $root "$task/STATE.md"), 'Open', 'Read', 'Read')
            try { $report = Invoke-Completion $done } finally { $held.Dispose() }
            Assert-Finish ($report.retained.Count -and (Test-Path "$task/state.lock")) 'Interrupted STATE deletion lost lock'
        }
        $env:CODEX_THREAD_ID = $null
        $report = Invoke-Completion $done
        Assert-Finish (!$report.retained.Count -and !(Test-Path $task)) "Incomplete retry $($report | ConvertTo-Json)"
        Assert-Finish ((& $state list | ConvertFrom-Json).tasks.task -ceq 'other' -and (Get-Content PLAN.md) -ceq 'Accepted') 'Collateral damage'
        Assert-Finish ($beforeEncoding -eq (@([Console]::InputEncoding.CodePage, [Console]::OutputEncoding.CodePage) -join '/')) 'Finish changed encoding'
        Assert-FinishRejected $done 'Missing'
        if ($git) { Assert-Finish ((Get-FileHash .git/info/exclude).Hash -ceq $exclude) 'Git exclude changed' }
        "PASS Git=$git completion, contention, reopen, rebind, failed unbind, retry and isolation"
    } catch {
        $testFailed = $true
        throw
    } finally {
        Invoke-TestCleanup -FixturePath $root -TestFailed $testFailed -Cleanup {
            Pop-Location
            $env:CODEX_THREAD_ID = $previous
            $entry = Get-Item -LiteralPath $root -Force
            if ($entry.FullName -ne $root -or $entry.Name -notlike 'doc-dev-finish-*' -or
                $entry.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
                ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unsafe test directory' }
            Remove-Item -LiteralPath $entry.FullName -Recurse -Force
        }
    }
}

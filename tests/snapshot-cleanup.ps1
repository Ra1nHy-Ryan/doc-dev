. "$PSScriptRoot/test-common.ps1"
# Exercise per-snapshot retention and failure reporting in a private fixture.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$scripts = (Resolve-Path -LiteralPath "$PSScriptRoot/../skills/doc-dev/scripts").ProviderPath
. "$scripts/git-common.ps1"
. "$scripts/snapshot-common.ps1"

$fixture = [IO.Directory]::CreateTempSubdirectory('doc-dev-snapshot-cleanup-')
$root = $fixture.FullName
$originalThread = $env:CODEX_THREAD_ID
Push-Location -LiteralPath $root
$testFailed = $false
try {
    $env:CODEX_THREAD_ID = $null
    $null = & "$scripts/git.ps1" ensure -ProjectRoot $root
    $null = Invoke-DocGit $root @('config','user.name','Fixture')
    $null = Invoke-DocGit $root @('config','user.email','fixture@example.invalid')
    $null = Invoke-DocGit $root @('config','commit.gpgsign','false')
    $noHooks = $fixture.CreateSubdirectory('.git/empty-hooks').FullName
    $null = Invoke-DocGit $root @('config','core.hooksPath',$noHooks)
    [IO.File]::WriteAllText((Join-Path $root '.gitignore'), "/.doc-dev/`n")
    [IO.File]::WriteAllText((Join-Path $root 'tracked.txt'), "base`n")
    $null = Invoke-DocGit $root @('add','--','.gitignore','tracked.txt')
    $null = Invoke-DocGit $root @('commit','-m','Base')

    $null = & "$scripts/state.ps1" save -TaskId demo -Status active -Phase develop -ExpectedRevision 0 -Body 'Fixture'
    [IO.File]::WriteAllText((Join-Path $root 'tracked.txt'), "delivered`n")
    [IO.File]::WriteAllText((Join-Path $root 'current.txt'), "current`n")
    [IO.File]::WriteAllText((Join-Path $root 'unique.txt'), "only copy`n")
    $good = & "$scripts/snapshot.ps1" save -TaskId demo -Path @('tracked.txt','current.txt') | ConvertFrom-Json
    $unique = & "$scripts/snapshot.ps1" save -TaskId demo -Path 'unique.txt' | ConvertFrom-Json
    $broken = & "$scripts/snapshot.ps1" save -TaskId demo -Path 'current.txt' | ConvertFrom-Json
    $unknown = & "$scripts/snapshot.ps1" save -TaskId demo -Path 'current.txt' | ConvertFrom-Json
    $busy = if ($IsWindows) { & "$scripts/snapshot.ps1" save -TaskId demo -Path 'current.txt' | ConvertFrom-Json }
    $null = & "$scripts/state.ps1" save -TaskId other -Status active -Phase develop -ExpectedRevision 0 -Body 'Fixture'
    $other = & "$scripts/snapshot.ps1" save -TaskId other -Path 'current.txt' | ConvertFrom-Json

    Remove-Item -LiteralPath 'unique.txt'
    [IO.File]::AppendAllText((Join-Path $root "$($broken.path)/manifest.json"), 'tampered')
    [IO.File]::WriteAllText((Join-Path $root "$($unknown.path)/unknown.txt"), 'foreign file')
    [IO.File]::WriteAllText((Join-Path $root '.doc-dev/snapshots/demo/unknown.txt'), 'foreign file')
    $null = Invoke-DocGit $root @('add','--','tracked.txt')
    $null = Invoke-DocGit $root @('commit','-m','Deliver tracked file')

    $state = Get-DocState $root 'demo'
    $null = & "$scripts/state.ps1" save -TaskId demo -Status completed -Phase develop -ExpectedRevision $state.revision -ExpectedContentHash $state.contentHash -Body 'Delivery verified'
    $guard = Enter-DocTaskLock $root 'demo' -ExistingOnly
    try {
        $lockError = $null
        try { $null = & "$scripts/snapshot.ps1" save -TaskId demo -Path 'current.txt' }
        catch { $lockError = $_ }
        if (!$lockError -or $lockError.Exception.Message -notmatch 'Cannot acquire the task STATE lock') {
            throw 'Snapshot save bypassed the current task lock.'
        }
        $sharedFile = $null
        try {
            if ($busy) {
                $sharedFile = [IO.File]::Open((Join-Path $root "$($busy.path)/files/0"), 'Open', 'Read', 'Read')
            }
            $removed = Remove-DocCompletedSnapshots $root 'demo'
        } finally { Close-DocResource $sharedFile }
        $expectedRetained = if ($busy) { 5 } else { 4 }
        if ($removed.removed.Count -ne 1 -or $removed.removed[0] -cne $good.path -or
            $removed.retained.Count -ne $expectedRetained -or (Test-Path -LiteralPath $good.path) -or
            !(Test-Path -LiteralPath "$($unique.path)/files/0") -or
            !(Test-Path -LiteralPath "$($broken.path)/manifest.json") -or
            !(Test-Path -LiteralPath "$($unknown.path)/unknown.txt") -or
            !(Test-Path -LiteralPath $other.path)) {
            throw ($removed | ConvertTo-Json -Depth 5)
        }
        if ($busy -and (!(Test-Path -LiteralPath "$($busy.path)/files/0") -or
            !($removed.retained | Where-Object path -ceq $busy.path))) { throw 'In-use copy or cleanup error was lost.' }
        $retry = Remove-DocCompletedSnapshots $root 'demo'
        $expectedRemoved = if ($busy) { 1 } else { 0 }
        if ($retry.removed.Count -ne $expectedRemoved -or $retry.retained.Count -ne 4) {
            throw 'Retry did not preserve the retained snapshots or remove the newly available copy.'
        }
    } finally {
        Close-DocResource $guard
    }
    $completedError = $null
    try { $null = & "$scripts/snapshot.ps1" save -TaskId demo -Path 'current.txt' }
    catch { $completedError = $_ }
    if (!$completedError -or $completedError.Exception.Message -notmatch 'Completed tasks cannot save') {
        throw 'Snapshot save was permitted on a completed task.'
    }
    'PASS task lock, verified snapshot removal, preservation and retry'

    function Assert-SnapshotFailure {
        function Remove-Item {
            param([string]$LiteralPath, $ErrorAction)
            throw 'injected staging cleanup failure'
        }
        $oldError = [Console]::Error
        $errorText = [IO.StringWriter]::new()
        try {
            [Console]::SetError($errorText)
            $failure = $null
            try {
                $null = & "$scripts/snapshot.ps1" save -TaskId other -Path 'absent.txt'
            } catch { $failure = $_ }
            if (!$failure -or $failure.Exception.Message -notmatch 'Source file is missing' -or
                $errorText.ToString() -notmatch 'injected staging cleanup failure') {
                throw "Lost the primary error or cleanup diagnostic. Primary=$failure Diagnostic=$errorText"
            }
        } finally {
            [Console]::SetError($oldError)
            $errorText.Dispose()
        }
    }
    Assert-SnapshotFailure
    'PASS failed staging cleanup reports separately and preserves the original snapshot failure'
} catch {
    $testFailed = $true
    throw
} finally {
    Invoke-TestCleanup -FixturePath $root -TestFailed $testFailed -Cleanup {
        Pop-Location
        $env:CODEX_THREAD_ID = $originalThread
        $actual = Get-Item -LiteralPath $root -Force
        if ($actual.FullName -ne $root -or $actual.Name -notlike 'doc-dev-snapshot-cleanup-*' -or
            $actual.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
            ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected snapshot test fixture location' }
        Remove-Item -LiteralPath $actual.FullName -Recurse -Force
    }
}

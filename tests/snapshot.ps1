param([switch]$CheckJunction)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$skillScripts = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../skills/doc-dev/scripts')).ProviderPath
$gitHelper = Join-Path $skillScripts 'git.ps1'
$snapshotHelper = Join-Path $skillScripts 'snapshot.ps1'
. (Join-Path $skillScripts 'hook-common.ps1')

function Assert-Test($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Assert-Rejected([scriptblock]$Operation, [string]$ExpectedText) {
    try { $null = & $Operation } catch {
        if ($_.Exception.Message -notmatch $ExpectedText) { throw }
        return
    }
    throw "Unexpected success. Expected '$ExpectedText'."
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('doc-dev-snapshot-test-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($testRoot)
Push-Location -LiteralPath $testRoot
try {
    $found = & $gitHelper probe | ConvertFrom-Json
    Assert-Test ($null -eq $found.root) 'Probe must leave a fresh directory without a repository.'
    Assert-Test ($null -eq (Get-DocHookHead $testRoot)) 'Hook probe must omit Git evidence outside a repository.'
    Assert-Test (!(Test-Path -LiteralPath '.git')) 'Probe must be read-only.'
    $first = & $gitHelper ensure | ConvertFrom-Json
    Assert-Test ($first.root -eq $testRoot -and !$first.head) 'Ensure must initialize the intended worktree.'
    Assert-Test ((Get-DocHookHead $testRoot) -ceq 'unborn') 'Hook probe must recognize a repository before its first commit.'
    $null = Invoke-DocGit $testRoot @('config','user.name','Fixture')
    $null = Invoke-DocGit $testRoot @('config','user.email','fixture@example.invalid')
    $null = Invoke-DocGit $testRoot @('config','commit.gpgsign','false')
    $null = Invoke-DocGit $testRoot @('config','core.autocrlf','false')
    $null = [IO.Directory]::CreateDirectory((Join-Path $testRoot 'project'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $testRoot 'project/drafts'))
    [IO.File]::WriteAllText((Join-Path $testRoot '.gitignore'), "/.doc-dev/`n/project/drafts/`n")
    [IO.File]::WriteAllBytes((Join-Path $testRoot 'project/diagram.bin'), [byte[]]@(0,187,5,6))
    [IO.File]::WriteAllText((Join-Path $testRoot 'project/delete.txt'), "remove me`n")
    [IO.File]::WriteAllText((Join-Path $testRoot 'project/change.txt'), "baseline`n")
    [IO.File]::WriteAllText((Join-Path $testRoot 'unrelated.txt'), "staged elsewhere`n")
    $null = Invoke-DocGit $testRoot @('add','--','unrelated.txt')
    $rejectHooks = [IO.Directory]::CreateDirectory((Join-Path $testRoot '.git/reject-hooks')).FullName
    $rejectHook = Join-Path $rejectHooks 'pre-commit'
    [IO.File]::WriteAllText($rejectHook, "#!/bin/sh`nexit 1`n")
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($rejectHook, [IO.UnixFileMode]448) }
    $null = Invoke-DocGit $testRoot @('config','core.hooksPath',$rejectHooks)
    Assert-Rejected { & $gitHelper commit -Message 'Rejected by the fixture hook' -Path @('.gitignore') } 'git commit failed'
    Assert-Test ((Invoke-DocGit $testRoot @('ls-files')).stdout.Trim() -ceq 'unrelated.txt') 'Failed commit must remove only the newly added intents.'
    $emptyHooks = [IO.Directory]::CreateDirectory((Join-Path $testRoot '.git/empty-hooks')).FullName
    $null = Invoke-DocGit $testRoot @('config','core.hooksPath',$emptyHooks)

    $base = & $gitHelper commit -Message 'Fixture baseline' -Path @('.gitignore','project/diagram.bin','project/delete.txt','project/change.txt') | ConvertFrom-Json
    Assert-Test ($base.result -eq 'committed' -and $base.head) 'Expected an initial commit excluding the already staged file.'
    Assert-Test ((Get-DocHookHead (Join-Path $testRoot 'project')) -ceq $base.head) 'Hook probe must resolve HEAD from a worktree subdirectory.'
    $headPath = Join-Path $testRoot '.git/HEAD'
    $headContents = [IO.File]::ReadAllBytes($headPath)
    try {
        # A detached HEAD with a valid-looking ID can still reference a missing object.
        $missingCommit = '1' * $base.head.Length
        [IO.File]::WriteAllText($headPath, "$missingCommit`n")
        Assert-Test ((Get-DocGitRoot $testRoot) -eq $testRoot) 'Invalid HEAD fixture must still be recognized as a worktree.'
        Assert-Rejected { & $gitHelper probe } 'Cannot determine the Git HEAD|git rev-parse failed'
        Assert-Test ($null -eq (Get-DocHookHead $testRoot)) 'Hook probe must omit invalid HEAD rather than report an unborn branch.'
    } finally {
        [IO.File]::WriteAllBytes($headPath, $headContents)
    }
    $baselineFiles = (Invoke-DocGit $testRoot @('ls-tree','--name-only','-r','HEAD')).stdout
    Assert-Test ($baselineFiles -notmatch 'unrelated') 'The unrelated staged file entered the commit.'
    Assert-Test ((Invoke-DocGit $testRoot @('diff','--cached','--name-only')).stdout.Trim() -ceq 'unrelated.txt') 'Unrelated staged content was changed.'

    Push-Location -LiteralPath (Join-Path $testRoot 'project')
    try {
        $nested = & $gitHelper ensure | ConvertFrom-Json
        Assert-Test ($nested.root -eq $testRoot -and !(Test-Path -LiteralPath '.git')) 'A nested directory must reuse the existing worktree.'
        $fresh = & $gitHelper commit -Message 'Retry' -Path @('change.txt') | ConvertFrom-Json
        Assert-Test ($fresh.result -eq 'no-changes' -and $fresh.head -eq $base.head) 'Retrying a clean path must leave HEAD unchanged.'

        [IO.File]::WriteAllText((Join-Path $testRoot 'project/change.txt'), "staged work`n")
        $null = Invoke-DocGit $testRoot @('add','--','project/change.txt')
        $stagedBefore = (Invoke-DocGit $testRoot @('diff','--cached','--binary')).stdout
        [IO.File]::WriteAllText((Join-Path $testRoot 'project/change.txt'), "working copy`n")
        Assert-Rejected { & $gitHelper commit -Message 'Should refuse' -Path @('change.txt') } 'staged changes'
        Assert-Rejected { & $gitHelper commit -Message 'Should refuse' -Path @('drafts') } 'file rather than a directory'
        [IO.File]::WriteAllBytes((Join-Path $testRoot 'project/diagram.bin'), [byte[]]@(0,187,9,2,3))
        Remove-Item -LiteralPath 'delete.txt'
        [IO.File]::WriteAllText((Join-Path $testRoot 'project/drafts/hand written 中文.txt'), "important draft`n")
        [IO.File]::WriteAllText((Join-Path $testRoot 'project/drafts/.env'), 'fixture-secret')
        Assert-Rejected { & $snapshotHelper save -TaskId demo -Path @('drafts/.env') } 'Excluded'
        Assert-Rejected { & $snapshotHelper save -TaskId demo -Path @('../unrelated.txt') } 'project-relative'
        if ($IsWindows -and $CheckJunction) {
            $null = New-Item -ItemType Junction -Path 'linked-drafts' -Target (Join-Path $testRoot 'project/drafts')
            Assert-Rejected { & $snapshotHelper save -TaskId demo -Path @('linked-drafts/hand written 中文.txt') } 'linked|reparse'
        }

        $saved = & $snapshotHelper save -TaskId demo -Path @('change.txt','diagram.bin','delete.txt','drafts/hand written 中文.txt') | ConvertFrom-Json
        $result = & $snapshotHelper check -TaskId demo -SnapshotId $saved.snapshotId | ConvertFrom-Json
        Assert-Test ($result.baselineMatches -and @($result.files | Where-Object status -ne 'match').Count -eq 0) 'Saved snapshot must match unchanged files.'
        Assert-Test ((Invoke-DocGit $testRoot @('diff','--cached','--binary')).stdout -ceq $stagedBefore) 'Snapshot changed the real Git index.'
        Assert-Test ($saved.saved[3].source -eq 'ignored' -and $saved.saved[3].storage -eq 'copy') 'Handwritten ignored files must be copied.'

        $patch = Join-Path (Get-Location).ProviderPath "$($saved.path)/changes.patch"
        $patchText = Get-Content -LiteralPath $patch -Raw
        Assert-Test ($patchText -match 'GIT binary patch' -and $patchText -match 'deleted file mode') 'Patch must include binary changes and deletion.'
        Assert-Test ($patchText -match '\+working copy' -and $patchText -notmatch '\+staged work') 'Patch must record the actual working copy.'
        $restoreRoot = Join-Path $testRoot 'restored'
        $restoreProject = [IO.Directory]::CreateDirectory((Join-Path $restoreRoot 'project')).FullName
        $null = Invoke-DocGit $restoreRoot @('init')
        $null = Invoke-DocGit $restoreRoot @('config','core.autocrlf','false')
        [IO.File]::WriteAllBytes((Join-Path $restoreProject 'diagram.bin'), [byte[]]@(0,187,5,6))
        [IO.File]::WriteAllText((Join-Path $restoreProject 'delete.txt'), "remove me`n")
        [IO.File]::WriteAllText((Join-Path $restoreProject 'change.txt'), "baseline`n")
        $null = Invoke-DocGit $restoreRoot @('apply','--check','--',$patch)
        $null = Invoke-DocGit $restoreRoot @('apply','--',$patch)
        $restoredDiagram = Get-FileHash -LiteralPath (Join-Path $restoreRoot 'project/diagram.bin')
        Assert-Test ($restoredDiagram.Hash -ceq $saved.saved[1].sha256) 'A clean baseline must recover the binary contents.'
        Assert-Test (!(Test-Path -LiteralPath (Join-Path $restoreRoot 'project/delete.txt'))) 'The patch must recover the tracked deletion.'
        [IO.File]::WriteAllText((Join-Path $testRoot 'project/change.txt'), 'newer user work')
        Remove-Item -LiteralPath 'drafts/hand written 中文.txt'
        $result = & $snapshotHelper check -TaskId demo -SnapshotId $saved.snapshotId | ConvertFrom-Json
        Assert-Test ($result.files[0].status -eq 'changed' -and $result.files[3].status -eq 'missing') 'Check must distinguish user changes from missing files.'
        Assert-Test ((Get-Content -LiteralPath 'change.txt' -Raw) -ceq 'newer user work') 'Check overwrote user work.'
        [IO.File]::AppendAllText($patch, 'tampered')
        Assert-Rejected { & $snapshotHelper check -TaskId demo -SnapshotId $saved.snapshotId } 'patch is missing or changed'
    } finally {
        Pop-Location
    }
    'PASS isolated Git and pause snapshot suite'
} finally {
    Pop-Location
    $resolvedTestRoot = (Get-Item -LiteralPath $testRoot -Force).FullName
    if ($resolvedTestRoot -ceq $testRoot -and $resolvedTestRoot.StartsWith([IO.Path]::GetTempPath(), [StringComparison]::OrdinalIgnoreCase)) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}

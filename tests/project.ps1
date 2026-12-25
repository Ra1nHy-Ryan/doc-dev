$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$scripts = (Resolve-Path -LiteralPath "$PSScriptRoot/../skills/doc-dev/scripts").ProviderPath
$gitHelper = Join-Path $scripts 'git.ps1'
$snapshotHelper = Join-Path $scripts 'snapshot.ps1'
. (Join-Path $scripts 'git-common.ps1')

function Assert-ProjectTest($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Assert-ProjectRejected([scriptblock]$Action, [string]$ExpectedMessage) {
    try { $null = & $Action } catch {
        if ($_.Exception.Message -notmatch $ExpectedMessage) { throw }
        return
    }
    throw "Unexpected success. Expected a failure matching '$ExpectedMessage'."
}

function Test-ProjectIgnored([string]$Path) {
    return ((Invoke-DocGit (Get-Location).ProviderPath @('check-ignore', '-q', '--', $Path) @(0, 1)).code -eq 0)
}

$testRoot = [IO.Directory]::CreateTempSubdirectory('doc-dev-project-').FullName
$repo = [IO.Directory]::CreateDirectory((Join-Path $testRoot 'repo')).FullName
Push-Location -LiteralPath $repo
try {
    $result = & $gitHelper probe | ConvertFrom-Json
    Assert-ProjectTest (!$result.root -and $result.projectRoot -eq $repo) 'Probe did not identify a non-Git project.'
    $result = & $gitHelper prepare | ConvertFrom-Json
    Assert-ProjectTest (!$result.root -and !(Test-Path -LiteralPath .git)) 'Prepare initialized a repository.'
    Assert-ProjectRejected { & $gitHelper ensure -NoInit } 'init|repository|worktree'
    Assert-ProjectTest (!(Test-Path -LiteralPath .git)) 'NoInit initialized a repository.'

    $result = & $gitHelper ensure | ConvertFrom-Json
    Assert-ProjectTest ($result.root -eq $repo -and !$result.head) 'Ensure did not create an unborn repository here.'
    Assert-ProjectTest (!(Invoke-DocGit $repo @('ls-files')).stdout) 'Ensure staged files.'
    $isolatedExcludes = Join-Path $testRoot 'global-excludes'
    [IO.File]::WriteAllText($isolatedExcludes, '')
    $isolatedHooks = [IO.Directory]::CreateDirectory((Join-Path $testRoot 'hooks')).FullName
    foreach ($config in @(
        @('user.name', 'Project fixture'),
        @('user.email', 'project-fixture@example.invalid'),
        @('commit.gpgsign', 'false'),
        @('core.autocrlf', 'false'),
        @('core.excludesFile', $isolatedExcludes),
        @('core.hooksPath', $isolatedHooks)
    )) {
        $null = Invoke-DocGit $repo (@('config', '--local') + $config)
    }
    $child = [IO.Directory]::CreateDirectory((Join-Path $repo 'frontend [ui]')).FullName
    Push-Location -LiteralPath $child
    try {
        $result = & $gitHelper ensure | ConvertFrom-Json
        Assert-ProjectTest ($result.root -eq $repo -and !(Test-Path -LiteralPath .git)) 'Ensure created a nested repository.'
        Assert-ProjectTest ($result.projectRoot -eq $repo) 'Default management root did not follow the worktree.'
    } finally { Pop-Location }
    'PASS read-only probe, explicit initialization, no-init and parent worktree'

    $exclude = (Invoke-DocGit $repo @('rev-parse', '--path-format=absolute', '--git-path', 'info/exclude')).stdout.Trim()
    $oldExclude = '# Preserve this line without a final newline'
    [IO.File]::WriteAllText($exclude, $oldExclude)
    $gitIgnore = Join-Path $repo '.gitignore'
    [IO.File]::WriteAllText($gitIgnore, '/existing/.doc-dev/' + [char]10)
    $existing = [IO.Directory]::CreateDirectory((Join-Path $repo 'existing')).FullName
    $beforeIgnore = (Get-FileHash -LiteralPath $gitIgnore).Hash
    $null = & $gitHelper probe -ProjectRoot $child
    $null = & $gitHelper prepare -ProjectRoot $existing
    Assert-ProjectTest ([IO.File]::ReadAllText($exclude) -ceq $oldExclude) 'Probe or prepare changed an already protected project.'
    $result = & $gitHelper prepare -ProjectRoot $child | ConvertFrom-Json
    Assert-ProjectTest ($result.root -eq $repo -and $result.projectRoot -eq $child) 'Prepare did not distinguish the two roots.'
    $actualExclude = [IO.File]::ReadAllText($exclude)
    Assert-ProjectTest ($actualExclude.StartsWith($oldExclude + [char]10) -or $actualExclude.StartsWith($oldExclude + [Environment]::NewLine)) 'Exclude append lost the original content or line boundary.'
    Assert-ProjectTest (Test-ProjectIgnored 'frontend [ui]/.doc-dev/tasks/sample/STATE.md') 'Special characters in the project root did not match literally.'
    Assert-ProjectTest (!(Test-ProjectIgnored 'frontend u/.doc-dev/tasks/sample/STATE.md')) 'Special characters matched a different project.'
    Assert-ProjectTest (!(Test-ProjectIgnored '.doc-dev/tasks/sample/STATE.md')) 'Subproject exclude affected the worktree root.'
    $null = & $gitHelper prepare -ProjectRoot $child
    Assert-ProjectTest ([IO.File]::ReadAllText($exclude) -ceq $actualExclude) 'Prepare appended a duplicate rule.'
    Assert-ProjectTest ((Get-FileHash -LiteralPath $gitIgnore).Hash -ceq $beforeIgnore) 'Prepare changed the shared ignore file.'

    $runtime = [IO.Directory]::CreateDirectory((Join-Path $child '.doc-dev')).FullName
    $tracked = Join-Path $runtime 'tracked.txt'
    [IO.File]::WriteAllText($tracked, 'fixture')
    $null = Invoke-DocGit $repo @('add', '-f', '--', 'frontend [ui]/.doc-dev/tracked.txt')
    $beforeIndex = (Invoke-DocGit $repo @('ls-files','--stage')).stdout
    Assert-ProjectRejected { & $gitHelper prepare -ProjectRoot $child } 'track|index'
    Assert-ProjectTest ((Invoke-DocGit $repo @('ls-files','--stage')).stdout -ceq $beforeIndex) 'Prepare changed the tracked conflict.'
    $null = Invoke-DocGit $repo @('rm', '--cached', '--', 'frontend [ui]/.doc-dev/tracked.txt')
    Assert-ProjectTest ([IO.File]::ReadAllText($tracked) -ceq 'fixture') 'The existing runtime file was changed.'
    'PASS existing rules, precise literal patterns, repeated checks and tracked conflict protection'

    foreach ($name in 'rename.txt', 'delete.txt', 'mixed.txt', 'deliver.txt') {
        [IO.File]::WriteAllText((Join-Path $repo $name), 'baseline')
    }
    $null = Invoke-DocGit $repo @('add', '--', '.gitignore', 'rename.txt', 'delete.txt', 'mixed.txt', 'deliver.txt')
    $null = Invoke-DocGit $repo @('commit', '-m', 'Baseline')
    $linked = Join-Path $testRoot 'linked'
    $null = Invoke-DocGit $repo @('worktree', 'add', '--detach', $linked)
    $linkedChild = [IO.Directory]::CreateDirectory((Join-Path $linked 'frontend [ui]')).FullName
    Push-Location -LiteralPath $linked
    try {
        $linkedExclude = (Invoke-DocGit $linked @('rev-parse', '--path-format=absolute', '--git-path', 'info/exclude')).stdout.Trim()
        Assert-ProjectTest ($linkedExclude -eq $exclude) 'Related worktree did not share info/exclude.'
        $null = & $gitHelper prepare -ProjectRoot $linkedChild
        Assert-ProjectTest (Test-ProjectIgnored 'frontend [ui]/.doc-dev/tasks/sample/STATE.md') 'Related worktree did not inherit protection.'
        Assert-ProjectTest ([IO.File]::ReadAllText($exclude) -ceq $actualExclude) 'Related worktree duplicated the shared rule.'
    } finally { Pop-Location }

    $blocked = [IO.Directory]::CreateDirectory((Join-Path $repo 'blocked')).FullName
    Rename-Item -LiteralPath $exclude -NewName 'exclude.saved'
    $excludeDirectory = [IO.Directory]::CreateDirectory($exclude).FullName
    try {
        Assert-ProjectRejected { & $gitHelper prepare -ProjectRoot $blocked } 'exclude|ignor|access'
        Assert-ProjectTest (Test-Path -LiteralPath $excludeDirectory -PathType Container) 'Prepare replaced the conflicting exclude directory.'
    } finally {
        Remove-Item -LiteralPath $excludeDirectory
        Rename-Item -LiteralPath "$exclude.saved" -NewName 'exclude'
    }
    Assert-ProjectTest ([IO.File]::ReadAllText($exclude) -ceq $actualExclude) 'Failed prepare changed the original exclude data.'
    'PASS shared exclude and fail-closed exclusion write error'

    $conflicting = Join-Path $blocked '.gitignore'
    [IO.File]::WriteAllText($conflicting, "!/.doc-dev/`n")
    $excludePathPattern = [regex]::Escape([IO.Path]::GetFullPath($exclude))
    Assert-ProjectRejected { & $gitHelper prepare -ProjectRoot $blocked } "exclusion failed.*was appended to '$excludePathPattern'.*ineffective.*\.gitignore was unchanged"
    $afterConflict = [IO.File]::ReadAllText($exclude)
    Assert-ProjectRejected { & $gitHelper prepare -ProjectRoot $blocked } "existing Git exclude rule.*'$excludePathPattern'.*ineffective.*No rule was appended"
    Assert-ProjectTest ([IO.File]::ReadAllText($exclude) -ceq $afterConflict) 'Repeated a conflicting rule.'
    Assert-ProjectTest ([IO.File]::ReadAllText($conflicting) -ceq "!/.doc-dev/`n") 'Overrode a project rule.'
    'PASS ineffective rule reported without repeat appends'

    # Preserve unrelated staged work, deletion, an untracked draft, and a file
    # with both staged and unstaged changes through snapshot and delivery.
    $null = Invoke-DocGit $repo @('mv', '--', 'rename.txt', 'renamed.txt')
    Remove-Item -LiteralPath (Join-Path $repo 'delete.txt')
    [IO.File]::WriteAllText((Join-Path $repo 'mixed.txt'), 'staged change')
    $null = Invoke-DocGit $repo @('add', '--', 'mixed.txt')
    [IO.File]::WriteAllText((Join-Path $repo 'mixed.txt'), 'staged change plus user edits')
    [IO.File]::WriteAllText((Join-Path $repo 'draft.txt'), 'user draft')
    [IO.File]::WriteAllText((Join-Path $repo 'deliver.txt'), 'reviewed change')
    $userPaths = @('rename.txt','renamed.txt','delete.txt','mixed.txt','draft.txt')
    $statusBefore = (Invoke-DocGit $repo (@('--no-optional-locks','status','--porcelain=v1','--') + $userPaths)).stdout
    $stagedBefore = (Invoke-DocGit $repo @('diff','--cached','--binary')).stdout
    $unstagedBefore = (Invoke-DocGit $repo (@('diff','--binary','--') + $userPaths)).stdout
    $draftBefore = (Get-FileHash -LiteralPath draft.txt).Hash
    $baseline = Get-DocGitHead $repo
    Assert-ProjectTest (!(Test-ProjectIgnored '.doc-dev/snapshots/task/example/manifest.json')) 'Fixture unexpectedly has root-level exclusion.'
    $null = & "$scripts/state.ps1" save -TaskId task -Status active -Phase develop -ExpectedRevision 0 -Body fixture
    $snapshot = & $snapshotHelper save -TaskId task -Path @('deliver.txt') | ConvertFrom-Json
    Assert-ProjectTest ($snapshot -and (Test-ProjectIgnored '.doc-dev/snapshots/task/example/manifest.json')) 'Snapshot save did not establish root exclusion.'
    Assert-ProjectTest ((Get-DocGitHead $repo) -ceq $baseline) 'Snapshot changed HEAD.'
    Assert-ProjectRejected { & $gitHelper commit -Message 'Unsafe delivery' -Path @('mixed.txt','deliver.txt') } 'stage'
    Assert-ProjectTest ((Get-DocGitHead $repo) -ceq $baseline) 'Refused delivery changed HEAD.'
    # Simulate losing the root rule between a pause and later Git delivery.
    [IO.File]::WriteAllText($exclude, $actualExclude)
    $commit = & $gitHelper commit -Message 'Deliver reviewed change' -Path @('deliver.txt') | ConvertFrom-Json
    Assert-ProjectTest ($commit.result -ceq 'committed' -and (Test-ProjectIgnored '.doc-dev/tasks/task/STATE.md')) 'Commit did not verify exclusions before delivery.'
    Assert-ProjectTest ((Invoke-DocGit $repo @('diff-tree','--no-commit-id','--name-only','-r','HEAD')).stdout.Trim() -ceq 'deliver.txt') 'Delivery included unselected files.'
    Assert-ProjectTest ((Invoke-DocGit $repo @('diff','--cached','--binary')).stdout -ceq $stagedBefore) 'Snapshot or delivery changed existing staged edits.'
    Assert-ProjectTest ((Invoke-DocGit $repo (@('diff','--binary','--') + $userPaths)).stdout -ceq $unstagedBefore) 'Snapshot or delivery changed existing unstaged edits.'
    Assert-ProjectTest ((Invoke-DocGit $repo (@('--no-optional-locks','status','--porcelain=v1','--') + $userPaths)).stdout -ceq $statusBefore) 'Snapshot or delivery changed existing edited paths.'
    Assert-ProjectTest ((Get-FileHash -LiteralPath draft.txt).Hash -ceq $draftBefore) 'Snapshot or delivery changed the untracked draft.'
    'PASS snapshot and commit protect unrelated staged, unstaged, renamed, deleted and untracked work'
} finally {
    Pop-Location
    $resolved = (Resolve-Path -LiteralPath $testRoot).ProviderPath
    $temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).ProviderPath.TrimEnd('\','/')
    $rootItem = Get-Item -LiteralPath $resolved -Force
    if ($resolved -eq $testRoot -and $rootItem.Name -like 'doc-dev-project-*' -and
        (Split-Path -Parent $resolved) -eq $temp -and !($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}

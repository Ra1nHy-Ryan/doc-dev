$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$helper = (Resolve-Path -LiteralPath "$PSScriptRoot/../skills/doc-dev/scripts/git.ps1").ProviderPath

function Assert-RootFailure([scriptblock]$Action, [string]$Message) {
    try { $null = & $Action } catch {
        if ($_.Exception.Message -notmatch $Message) { throw }
        return
    }
    throw "Expected failure matching $Message"
}

function Write-LocalFixture([string]$Directory) {
    $task = [IO.Directory]::CreateDirectory((Join-Path $Directory '.doc-dev/tasks/sample'))
    $metadata = @{task='sample'; status='active'; phase='plan'; revision=1; updated='2026-12-25T10:00:00Z'}
    Set-Content -LiteralPath (Join-Path $task.FullName 'STATE.md') -Value @(
        '# Sample', '```json', ($metadata | ConvertTo-Json -Compress), '```', 'Waiting for confirmation.'
    )
}

$temp = [IO.Directory]::CreateTempSubdirectory('doc-dev-root-').FullName
$originalThread = $env:CODEX_THREAD_ID
$project = [IO.Directory]::CreateDirectory((Join-Path $temp 'project')).FullName
$child = [IO.Directory]::CreateDirectory((Join-Path $project 'src')).FullName
Push-Location -LiteralPath $child
try {
    $env:CODEX_THREAD_ID = 'test-thread'
    $null = [IO.Directory]::CreateDirectory((Join-Path $project '.doc-dev/tasks/empty'))
    if ((& $helper probe | ConvertFrom-Json).projectRoot -ne $child) { throw 'Empty folder selected' }
    Write-LocalFixture $project
    $state = Join-Path $project '.doc-dev/tasks/sample/STATE.md'
    $hash = (Get-FileHash -LiteralPath $state).Hash
    if ((& $helper probe | ConvertFrom-Json).projectRoot -ne $project) { throw 'Local evidence missed' }
    $bindings = [IO.Directory]::CreateDirectory((Join-Path $project '.doc-dev/sessions'))
    $binding = Join-Path $bindings.FullName 'test-thread.json'
    Set-Content -LiteralPath $binding -Value '{"sessionId":"test-thread","taskId":"sample","createdAt":"2026-12-25T10:00:00Z"}'
    if ((& $helper prepare | ConvertFrom-Json).projectRoot -ne $project) { throw 'Binding missed' }
    Assert-RootFailure { & $helper ensure } 'confirm'
    Assert-RootFailure { & $helper prepare -TaskId missing } 'not found'
    if (Test-Path -LiteralPath .doc-dev) { throw 'Unexpected new task location' }
    Write-LocalFixture $child
    Assert-RootFailure { & $helper probe -TaskId sample } 'ambiguous'
    $result = & $helper prepare -TaskId sample -ProjectRoot $project | ConvertFrom-Json
    if ($result.projectRoot -ne $project -or $result.root) { throw 'Explicit root did not win' }
    'PASS non-Git evidence, binding, ambiguity, explicit root and missing task'

    $originalPath = $env:PATH
    try {
        $env:PATH = $child
        Assert-RootFailure { & $helper ensure -ProjectRoot $child } 'Git executable unavailable'
    } finally { $env:PATH = $originalPath }
    if (Test-Path -LiteralPath .git) { throw 'Unexpected nested Git initialization' }
    $broken = [IO.Directory]::CreateDirectory((Join-Path $temp 'broken')).FullName
    $null = [IO.Directory]::CreateDirectory((Join-Path $broken '.git'))
    Assert-RootFailure { & $helper ensure -ProjectRoot $broken } 'Cannot determine'
    if (Test-Path -LiteralPath (Join-Path $broken '.git/HEAD')) { throw 'Broken repository reinitialized' }
    'PASS unavailable Git and incomplete Git metadata never trigger init'

    # Inject a diagnostic at the native Git boundary without changing real ACLs.
    & {
        . (Join-Path (Split-Path -Parent $helper) 'git-common.ps1')
        function Invoke-DocGit {
            [pscustomobject]@{ code = 128; stdout = ''; stderr = 'fatal: cannot open .git/config: Permission denied' }
        }
        Assert-RootFailure { Get-DocGitRoot $child } 'Permission denied'
    }
    'PASS Git access error remains a probe failure (simulated)'

    $null = & $helper ensure -ProjectRoot $temp
    $result = & $helper probe | ConvertFrom-Json
    if ($result.projectRoot -ne $temp -or $result.root -ne $temp) { throw 'Parent worktree missed' }
    Assert-RootFailure { & $helper prepare -TaskId sample } 'not found'
    if (Test-Path -LiteralPath (Join-Path $temp '.doc-dev')) { throw 'Recreated task at Git root' }
    $result = & $helper prepare -ProjectRoot $project -TaskId sample | ConvertFrom-Json
    if ($result.projectRoot -ne $project -or $result.root -ne $temp -or
        (Get-FileHash -LiteralPath $state).Hash -cne $hash) { throw 'Changed original task' }
    'PASS later parent worktree, explicit resume and original task preservation'
} finally {
    Pop-Location
    $env:CODEX_THREAD_ID = $originalThread
    $actual = Get-Item -LiteralPath $temp -Force
    if ($actual.FullName -ne $temp -or $actual.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        $actual.Name -notlike 'doc-dev-root-*' -or ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Unexpected test directory'
    }
    Remove-Item -LiteralPath $actual.FullName -Recurse -Force
}

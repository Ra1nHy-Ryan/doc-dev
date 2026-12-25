param([string]$Skill = "$PSScriptRoot/../skills/doc-dev", [switch]$CheckJunction)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$stateTool = (Resolve-Path -LiteralPath "$Skill/scripts/state.ps1").ProviderPath
$sessionTool = (Resolve-Path -LiteralPath "$Skill/scripts/session.ps1").ProviderPath
$gitTool = (Resolve-Path -LiteralPath "$Skill/scripts/git.ps1").ProviderPath

function Assert-True($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Assert-Rejected([scriptblock]$Operation, [string]$Message, [string]$Diagnostic = '') {
    try { $null = & $Operation } catch {
        if ($Diagnostic -and $_.Exception.Message -notmatch $Diagnostic) { throw }
        return
    }
    throw $Message
}

function Assert-Keys($Record, [string[]]$Expected) {
    $actual = @($Record.PSObject.Properties.Name)
    Assert-True ($actual.Count -eq $Expected.Count) "Unexpected fields: $($actual -join ', ')"
    foreach ($key in $Expected) { Assert-True ($key -cin $actual) "Missing field '$key'" }
}

function Read-State([string]$TaskId) {
    & $stateTool read -TaskId $TaskId | ConvertFrom-Json
}

function Invoke-FixtureGit([string[]]$Arguments) {
    $output = & git @Arguments
    if ($LASTEXITCODE) { throw "Fixture git $($Arguments[0]) failed with exit $LASTEXITCODE" }
    $output
}

$root = [IO.Directory]::CreateTempSubdirectory('doc-dev-state-').FullName
$originalThread = $env:CODEX_THREAD_ID
Push-Location -LiteralPath $root
try {
    $env:CODEX_THREAD_ID = 'state-test-thread'
    $empty = & $stateTool list | ConvertFrom-Json
    Assert-Keys $empty @('tasks','issues')
    Assert-True ($empty.tasks.Count -eq 0 -and $empty.issues.Count -eq 0) 'Expected an empty task list'
    Assert-True ((& $sessionTool status) -ceq 'unbound') 'Empty workspace is not unbound'
    Assert-Rejected { & $stateTool read -TaskId demo } 'Read invented a missing task'
    Assert-True (!(Test-Path -LiteralPath .doc-dev) -and !(Test-Path -LiteralPath .git)) 'Queries wrote directories'
    Assert-Rejected {
        & $stateTool save -TaskId oversized -Body ('界' * 5500) -Status active -Phase plan -ExpectedRevision 0
    } 'Accepted oversized UTF-8 creation' '16384'
    Assert-True (!(Test-Path -LiteralPath .doc-dev)) 'Invalid creation left an empty task or lock'

    $body = @'
等待用户试用确认。

- Watch: build/import.log

~~~json
{"example":true}
~~~
'@
    $saved = & $stateTool save -TaskId demo -Body $body -Status active -Phase explore -Title '导入任务' -ExpectedRevision 0 | ConvertFrom-Json
    $path = Join-Path $root '.doc-dev/tasks/demo/STATE.md'
    $lockPath = Join-Path $root '.doc-dev/tasks/demo/state.lock'
    Assert-Keys $saved @('result','task','status','phase','revision','updated','contentHash')
    Assert-True ($saved.result -ceq 'saved' -and $saved.revision -eq 1) 'Missing initial revision'
    $current = Read-State demo
    Assert-Keys $current @('task','title','status','phase','revision','updated','contentHash','body')
    Assert-True ($current.title -ceq '导入任务' -and $current.body -ceq $body -and $current.contentHash -ceq $saved.contentHash) 'Read lost the title, body or hash'
    $match = [regex]::Match([IO.File]::ReadAllText($path), '(?ms)^\x60{3}json\r?\n(?<json>.*?)^\x60{3}\s*$')
    Assert-True $match.Success 'Missing STATE metadata fence'
    Assert-Keys ($match.Groups['json'].Value | ConvertFrom-Json) @('task','status','phase','revision','updated')
    Assert-True (Test-Path -LiteralPath $lockPath -PathType Leaf) 'Missing local lock'
    Assert-True (!(Test-Path -LiteralPath docs) -and !(Test-Path -LiteralPath .doc-dev/sessions)) 'Save created documents or bound a session'

    $null = & $sessionTool bind -TaskId demo
    Assert-Keys (Get-Content -LiteralPath .doc-dev/sessions/state-test-thread.json -Raw | ConvertFrom-Json) @('sessionId','taskId','createdAt')
    $session = & $sessionTool status | ConvertFrom-Json
    Assert-True ($session.taskId -ceq 'demo' -and $session.phase -ceq 'explore' -and $session.status -ceq 'active') 'Status did not resolve STATE'
    Assert-Rejected { & $stateTool save -TaskId other -Body '' -Status active -Phase explore -ExpectedRevision 0 } 'Allowed a save for a different bound task' 'bound'
    Assert-True (!(Test-Path -LiteralPath .doc-dev/tasks/other)) 'Wrong-task save created files'

    $beforeWrite = (Get-Item -LiteralPath $path).LastWriteTimeUtc
    $same = & $stateTool save -TaskId demo -Body $body -ExpectedRevision 1 -ExpectedContentHash $current.contentHash | ConvertFrom-Json
    Assert-True ($same.result -ceq 'no-changes' -and $same.revision -eq 1 -and $same.updated -ceq $current.updated) 'No-changes altered metadata'
    Assert-True ((Get-Item -LiteralPath $path).LastWriteTimeUtc -eq $beforeWrite -and (Get-FileHash -LiteralPath $path).Hash -ceq $current.contentHash) 'No-changes rewrote STATE'
    Assert-Rejected { & $stateTool save -TaskId demo -Body $body -Status active -Phase explore -ExpectedRevision 0 } 'Accepted stale creation'
    Assert-Rejected { & $stateTool save -TaskId demo -Body $body -ExpectedRevision 1 } 'Accepted an update without a hash'

    [IO.File]::AppendAllText($path, [Environment]::NewLine + 'Externally edited.')
    $external = Read-State demo
    Assert-True ($external.revision -eq 1 -and $external.contentHash -cne $current.contentHash) 'Invalid external edit fixture'
    Assert-Rejected {
        & $stateTool save -TaskId demo -Body $external.body -ExpectedRevision 1 -ExpectedContentHash $current.contentHash
    } 'No-changes bypassed a same-revision hash conflict' 'content|hash'
    Assert-True ((Get-FileHash -LiteralPath $path).Hash -ceq $external.contentHash) 'Conflict overwrote the external edit'
    $busyLock = [IO.File]::Open($lockPath, 'Open', 'ReadWrite', 'None')
    try {
        Assert-Rejected {
            & $stateTool save -TaskId demo -Body $body -Status paused -ExpectedRevision 1 -ExpectedContentHash $external.contentHash
        } 'Competing writer bypassed the lock' 'lock'
    } finally { $busyLock.Dispose() }
    $saved = & $stateTool save -TaskId demo -Body $body -Status paused -ExpectedRevision 1 -ExpectedContentHash $external.contentHash | ConvertFrom-Json
    Assert-True ($saved.phase -ceq 'explore' -and $saved.status -ceq 'paused') 'Status change failed to inherit the phase'
    $null = & $sessionTool unbind -TaskId demo
    Assert-Rejected { & $sessionTool bind -TaskId demo } 'Bound a paused task'
    $saved = & $stateTool save -TaskId demo -Body $body -Phase plan -ExpectedRevision 2 -ExpectedContentHash $saved.contentHash | ConvertFrom-Json
    Assert-True ($saved.phase -ceq 'plan' -and $saved.status -ceq 'paused') 'Phase change reactivated a paused task'
    Assert-True (!(Test-Path -LiteralPath docs)) 'Planning required shared documents'

    if ($IsWindows) {
        # A reader sharing read/write but excluding deletion blocks replacement.
        $busyState = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
        try {
            Assert-Rejected {
                & $stateTool save -TaskId demo -Body $body -Phase develop -ExpectedRevision 3 -ExpectedContentHash $saved.contentHash
            } 'Replaced STATE without delete sharing' 'move|replace|another process|being used|access|denied|sharing'
            Assert-True ((Read-State demo).contentHash -ceq $saved.contentHash) 'Failed replacement changed STATE'
        } finally { $busyState.Dispose() }
        Assert-True (@(Get-ChildItem -LiteralPath (Split-Path -Parent $path) -Force -File -Filter '*.tmp').Count -eq 0) 'Failed replacement left a temporary file'
    }
    $saved = & $stateTool save -TaskId demo -Body $body -Status completed -ExpectedRevision 3 -ExpectedContentHash $saved.contentHash | ConvertFrom-Json
    Assert-Rejected {
        & $stateTool save -TaskId demo -Body $body -Status active -ExpectedRevision 4 -ExpectedContentHash $saved.contentHash
    } 'Silently reopened a completed task' 'reopen|completed'
    $saved = & $stateTool save -TaskId demo -Body $body -Status active -Phase develop -ExpectedRevision 4 -ExpectedContentHash $saved.contentHash -Reopen | ConvertFrom-Json
    Assert-True ($saved.phase -ceq 'develop' -and $saved.status -ceq 'active' -and (Read-State demo).title -ceq '导入任务') 'Reopen failed or lost title'
    Assert-Rejected { & $stateTool read -TaskId '../demo' } 'Accepted task path traversal'
    if ($IsWindows -and $CheckJunction) {
        $junction = Join-Path $root '.doc-dev/tasks/linked'
        $null = New-Item -ItemType Junction -Path $junction -Target (Split-Path -Parent $path)
        try { Assert-Rejected { & $stateTool read -TaskId linked } 'Followed a task junction' 'linked|reparse' }
        finally { Remove-Item -LiteralPath $junction }
    }
    'PASS STATE and binding shape, title and body, conflicts, locks and reopen'

    $size = & $stateTool save -TaskId size -Body 'a' -Status active -Phase develop -ExpectedRevision 0 | ConvertFrom-Json
    $sizePath = Join-Path $root '.doc-dev/tasks/size/STATE.md'
    $boundary = 'b' * (16384 - (Get-Item -LiteralPath $sizePath).Length + 1)
    $size = & $stateTool save -TaskId size -Body $boundary -ExpectedRevision 1 -ExpectedContentHash $size.contentHash | ConvertFrom-Json
    Assert-True ((Get-Item -LiteralPath $sizePath).Length -eq 16384 -and (Read-State size).body -ceq $boundary) 'Boundary record lost content'
    Assert-Rejected {
        & $stateTool save -TaskId size -Body ($boundary + 'c') -ExpectedRevision 2 -ExpectedContentHash $size.contentHash
    } 'Accepted a STATE exceeding 16 KiB' '16384|16 KiB|limit|oversiz'
    Assert-True ((Get-FileHash -LiteralPath $sizePath).Hash -ceq $size.contentHash) 'Oversize update changed STATE'

    foreach ($id in 'demo','only-plan','history','shared') {
        $null = [IO.Directory]::CreateDirectory((Join-Path $root "docs/tasks/$id"))
    }
    Set-Content -LiteralPath docs/tasks/demo/SPEC.md -Value '# CSV imports', 'Reject invalid IDs.'
    Set-Content -LiteralPath docs/tasks/only-plan/PLAN.md -Value '# Import verification', 'M1 accepted in import.test.ps1. Empty records are excluded.'
    Set-Content -LiteralPath docs/tasks/history/STATE.md -Value '# Archived state', 'Status: completed'
    Set-Content -LiteralPath docs/tasks/shared/PLAN.md -Value '# Existing project plan', 'M2 pending sample validation.'
    $null = & $stateTool save -TaskId only-plan -Title '导入任务' -Body 'See docs/tasks/shared/PLAN.md and docs/tasks/only-plan/PLAN.md.' -Status active -Phase plan -ExpectedRevision 0
    $null = & $stateTool save -TaskId missing-reference -Body 'See docs/tasks/missing/PLAN.md. Wait for user confirmation.' -Status active -Phase develop -ExpectedRevision 0
    $null = & $stateTool save -TaskId damaged -Body '' -Status active -Phase explore -ExpectedRevision 0
    $damagedPath = Join-Path $root '.doc-dev/tasks/damaged/STATE.md'
    $valid = [IO.File]::ReadAllText($damagedPath)
    foreach ($badState in @(
        $valid.Replace('"task":"damaged"','"task":"other"')
        $valid.Replace('"phase":','"phase":"plan","phase":')
        $valid.Replace('"phase":','"Phase":')
        $valid.Replace('"revision":1','"revision":1.0')
        $valid.Replace('"revision":1','"revision":0')
        $valid.Replace('"phase":','"schema":2,"phase":')
        "# Old local state$([Environment]::NewLine)Status: active"
    )) {
        Assert-True ($badState -cne $valid) 'Malformed fixture was unchanged'
        [IO.File]::WriteAllText($damagedPath, $badState)
        Assert-Rejected { & $stateTool read -TaskId damaged } 'Read accepted invalid metadata or historical format'
    }
    $filesBefore = Get-ChildItem -LiteralPath $root -Recurse -Force -File | Get-FileHash | Sort-Object Path | ConvertTo-Json -Compress
    $listing = & $stateTool list | ConvertFrom-Json
    Assert-True (@($listing.tasks | Where-Object title -CEQ '导入任务').Count -eq 2) 'List conflated identical titles'
    Assert-True (@($listing.tasks | Where-Object task -In 'damaged','history','shared').Count -eq 0) 'List treated corrupt records or shared documents as task state'
    Assert-True (@($listing.issues | Where-Object task -CEQ 'damaged').Count -eq 1) 'List did not distinguish the damaged record'
    foreach ($task in $listing.tasks) { Assert-Keys $task @('task','title','status','phase','updated') }
    Assert-True ((Read-State missing-reference).body -match 'Wait for user confirmation') 'Missing optional document erased a constraint'
    Assert-Rejected { & $stateTool read -TaskId history } 'Read used an archive as runtime data'
    Assert-True ((& $sessionTool status) -ceq 'unbound') 'Query adopted a session'
    $filesAfter = Get-ChildItem -LiteralPath $root -Recurse -Force -File | Get-FileHash | Sort-Object Path | ConvertTo-Json -Compress
    Assert-True ($filesAfter -ceq $filesBefore -and !(Test-Path -LiteralPath .git)) 'Queries wrote fixtures or configured Git'
    'PASS 16 KiB limit, strict local parsing, optional documents and read-only list'

    $repo = & $gitTool ensure | ConvertFrom-Json
    Assert-True ($repo.root -eq $root) 'Expected an isolated worktree'
    $null = Invoke-FixtureGit @('config','--local','user.name','Fixture')
    $null = Invoke-FixtureGit @('config','--local','user.email','fixture@example.invalid')
    $null = Invoke-FixtureGit @('config','--local','commit.gpgsign','false')
    $hooks = [IO.Directory]::CreateDirectory((Join-Path $root '.git/empty-hooks'))
    $null = Invoke-FixtureGit @('config','--local','core.hooksPath',$hooks.FullName)
    Set-Content -LiteralPath import.ps1 -Value "'import delivered'"
    $delivery = @('import.ps1','docs/tasks/demo/SPEC.md')
    $null = & $sessionTool bind -TaskId demo
    $indexLock = New-Item -ItemType File -Path .git/index.lock
    try {
        Assert-Rejected { & $gitTool commit -Message 'Deliver demo' -Path $delivery } 'Expected the delivery to fail' 'index\.lock'
    } finally { Remove-Item -LiteralPath $indexLock.FullName }

    $saved = & $stateTool save -TaskId demo -Status blocked -Body 'Delivery failed. Check history and retry after the lock is released.' -ExpectedRevision 5 -ExpectedContentHash $saved.contentHash | ConvertFrom-Json
    $pending = & $sessionTool status | ConvertFrom-Json
    Assert-True ($pending.taskId -ceq 'demo' -and $pending.status -ceq 'blocked') 'Lost pending delivery'
    Assert-True (!(& $gitTool probe | ConvertFrom-Json).head) 'Unexpected delivery before retry'
    $commit = & $gitTool commit -Message 'Deliver demo' -Path $delivery | ConvertFrom-Json
    Assert-True ($commit.result -ceq 'committed' -and $commit.head -ceq (Invoke-FixtureGit @('rev-parse','HEAD'))) 'Unverified delivery'
    Assert-True (@(Invoke-FixtureGit @('ls-tree','--name-only','-r','HEAD') | Where-Object { $_ -match 'STATE\.md|\.doc-dev' }).Count -eq 0) 'Delivery included local STATE'
    $completion = "Delivered $($commit.head)"
    Assert-Rejected {
        & $stateTool save -TaskId demo -Status completed -Body $completion -ExpectedRevision 5 -ExpectedContentHash $saved.contentHash
    } 'Accepted stale completion'
    Assert-True ((& $sessionTool status | ConvertFrom-Json).status -ceq 'blocked') 'Lost binding during failed completion'
    $retry = & $gitTool commit -Message 'Deliver demo' -Path $delivery | ConvertFrom-Json
    Assert-True ($retry.result -ceq 'no-changes' -and $retry.head -ceq $commit.head) 'Repeated delivery'
    $saved = & $stateTool save -TaskId demo -Status completed -Body $completion -ExpectedRevision 6 -ExpectedContentHash $saved.contentHash | ConvertFrom-Json
    Assert-True ($saved.status -ceq 'completed' -and (Invoke-FixtureGit @('rev-list','--count','HEAD')) -eq 1) 'Completion failed'
    $null = & $sessionTool unbind -TaskId demo
    Assert-True ((& $sessionTool status) -ceq 'unbound') 'Completed task still bound'
    Assert-True (!(Invoke-FixtureGit @('--no-optional-locks','status','--porcelain','--','.doc-dev'))) 'Completed STATE produced a Git status entry'
    'PASS failed delivery, retry, completion conflict and unbind with local STATE'
} finally {
    $env:CODEX_THREAD_ID = $originalThread
    Pop-Location
    $fixture = Get-Item -LiteralPath $root -Force
    if ($fixture.FullName -eq $root -and $fixture.Name -like 'doc-dev-state-*' -and
        $fixture.Parent.FullName -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        !($fixture.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $fixture.FullName -Recurse -Force
    }
}

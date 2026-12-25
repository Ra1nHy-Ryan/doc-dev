. "$PSScriptRoot/test-common.ps1"
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$scripts = (Resolve-Path -LiteralPath "$PSScriptRoot/../skills/doc-dev/scripts").ProviderPath
$gitHelper = Join-Path $scripts 'git.ps1'
. "$scripts/git-common.ps1"

function Assert-Delivery($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

function Get-DeliveryFailure([scriptblock]$Operation) {
    try { $null = & $Operation } catch { return $_.Exception.Message }
    throw 'Unexpected delivery success'
}

$fixture = [IO.Directory]::CreateTempSubdirectory('doc-dev-delivery-')
$testRoot = $fixture.FullName
$trace = $env:GIT_TRACE
$testFailed = $false
try {
    $null = & $gitHelper ensure -ProjectRoot $testRoot
    $fixtureHooks = $fixture.CreateSubdirectory('.git/delivery-hooks').FullName
    foreach ($config in @(@('user.name', 'Delivery Fixture'), @('user.email', 'fixture@example.invalid'),
        @('commit.gpgsign', 'false'), @('core.autocrlf', 'false'), @('core.hooksPath', $fixtureHooks))) {
        $null = Invoke-DocGit $testRoot (@('config', '--local') + $config)
    }
    [IO.File]::WriteAllText((Join-Path $testRoot '.gitignore'), "/.doc-dev/`n")
    $baseline = & $gitHelper commit -ProjectRoot $testRoot -Message 'Fixture baseline' -Path '.gitignore' | ConvertFrom-Json
    Assert-Delivery ($baseline.result -ceq 'committed' -and $baseline.head) 'Expected a successful JSON delivery result.'
    [IO.File]::WriteAllText((Join-Path $testRoot 'unrelated.txt'), "unrelated staged edit`n")
    $null = Invoke-DocGit $testRoot @('add', '--', 'unrelated.txt')
    $before = (Invoke-DocGit $testRoot @('diff', '--cached', '--binary')).stdout
    $selected = @('deliver.txt', 'deliver-test.txt')
    foreach ($name in $selected) { [IO.File]::WriteAllText((Join-Path $testRoot $name), "$name reviewed content`n") }
    $commit = { & $gitHelper commit -ProjectRoot $testRoot -Message 'Verified delivery' -Path $selected }

    # Hold an external index lock and trace the actual Git invocations.
    $indexLock = (Invoke-DocGit $testRoot @('rev-parse','--path-format=absolute','--git-path','index.lock')).stdout.Trim()
    $traceFile = Join-Path $fixtureHooks 'git.trace'
    $env:GIT_TRACE = $traceFile
    $externalLock = [IO.File]::Open($indexLock, 'CreateNew', 'ReadWrite', 'Read')
    try {
        $externalLock.WriteByte(42)
        $externalLock.Flush()
        $failure = Get-DeliveryFailure $commit
        Assert-Delivery ($failure -match '^git add failed.*index\.lock') "Wrong first error: $failure"
        $commands = [IO.File]::ReadAllText($traceFile)
        Assert-Delivery ($commands -match 'built-in: git add -N' -and $commands -notmatch 'built-in: git (reset|commit)\b') 'Git attempted commit or cleanup after failing to acquire the index.'
        $externalLock.Position = 0
        Assert-Delivery ((Test-Path -LiteralPath $indexLock -PathType Leaf) -and
            $externalLock.Length -eq 1 -and $externalLock.ReadByte() -eq 42) 'External index lock changed.'
    } finally {
        $externalLock.Dispose()
        [IO.File]::Delete($indexLock)
        $env:GIT_TRACE = $trace
    }
    Assert-Delivery ((Invoke-DocGit $testRoot @('diff','--cached','--binary')).stdout -ceq $before) 'Lock failure disturbed existing staged changes.'
    'PASS blocked intent registration preserves the primary error and skips cleanup'

    # A missing signing executable rejects the real commit without relying on a
    # platform-specific hooks runtime. All configuration stays in this fixture.
    $null = Invoke-DocGit $testRoot @('config','--local','gpg.format','openpgp')
    $null = Invoke-DocGit $testRoot @('config','--local','gpg.openpgp.program','./doc-dev-fixture-gpg-missing')
    $null = Invoke-DocGit $testRoot @('config','--local','commit.gpgsign','true')
    $failure = Get-DeliveryFailure $commit
    Assert-Delivery ($failure -match '^git commit failed.*doc-dev-fixture-gpg-missing') "Wrong commit error: $failure"
    Assert-Delivery (!(Invoke-DocGit $testRoot (@('ls-files','--') + $selected)).stdout) 'Failed commit left intent-to-add entries.'
    Assert-Delivery ((Invoke-DocGit $testRoot @('diff','--cached','--binary')).stdout -ceq $before) 'Restoring intent-to-add changed existing staged content.'
    'PASS real commit failure removes only the entries registered by the helper'

    # Load the production function for fault injection. The real commit still
    # runs and fails during signing in each case.
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($gitHelper, [ref]$null, [ref]$null)
    $definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -ceq 'Invoke-DocMilestoneCommit' }, $true)
    & {
        . ([scriptblock]::Create($definition.Extent.Text))
        $realGit = (Get-Command Invoke-DocGit -CommandType Function).ScriptBlock
        function Invoke-DocGit([string]$Root, [string[]]$Arguments, [int[]]$ExpectedExit = @(0), [string]$IndexFile) {
            if ($Arguments[0] -ceq 'reset') { throw 'fixture cleanup failed' }
            if ($deliveryFault -ceq 'staged' -and $Arguments[0] -ceq 'commit') {
                $null = & $realGit $Root @('add','--',$selected[0])
            }
            & $realGit $Root $Arguments $ExpectedExit $IndexFile
        }
        $consoleError = [Console]::Error
        $diagnostic = [IO.StringWriter]::new()
        try {
            [Console]::SetError($diagnostic)
            $deliveryFault = 'cleanup'
            $failure = Get-DeliveryFailure { Invoke-DocMilestoneCommit $testRoot $testRoot 'Verified delivery' $selected }
            Assert-Delivery ($failure -match '^git commit failed.*doc-dev-fixture-gpg-missing') "Cleanup masked original failure: $failure"
            Assert-Delivery ($diagnostic.ToString() -match 'fixture cleanup failed') 'Cleanup failure was not reported on stderr.'
            Assert-Delivery ((Invoke-DocGit $testRoot @('diff','--cached','--binary')).stdout -ceq $before) 'Cleanup failure disturbed staged content.'
            $registered = (Invoke-DocGit $testRoot (@('ls-files','--') + $selected)).stdout
            Assert-Delivery ($registered -match 'deliver.txt' -and $registered -match 'deliver-test.txt') 'Expected unresolved intent-to-add entries only.'
            $null = & $realGit $testRoot (@('reset','--quiet','--') + $selected)
            'PASS cleanup failure is separate and the first failure remains visible'

            $null = $diagnostic.GetStringBuilder().Clear()
            $deliveryFault = 'staged'
            $failure = Get-DeliveryFailure { Invoke-DocMilestoneCommit $testRoot $testRoot 'Verified delivery' $selected }
            Assert-Delivery ($failure -match '^git commit failed.*doc-dev-fixture-gpg-missing') "Staged changes masked original failure: $failure"
            Assert-Delivery ($diagnostic.ToString() -match 'staged selection changed' -and
                $diagnostic.ToString() -notmatch 'fixture cleanup failed') 'Cleanup attempted to remove changed staged entries.'
            Assert-Delivery ((Invoke-DocGit $testRoot (@('diff','--cached','--name-only','--') + $selected)).stdout.Trim() -ceq $selected[0]) 'Cleanup disturbed the observed staging change.'
            $null = & $realGit $testRoot (@('reset','--quiet','--') + $selected)
            'PASS cleanup stops when selected staged content changed after registration'
        } finally {
            [Console]::SetError($consoleError)
            $diagnostic.Dispose()
        }
    }
    $null = Invoke-DocGit $testRoot @('config','--local','commit.gpgsign','false')
    # Deliberately lose stdout after a successful commit and recover from Git evidence.
    $null = & $commit
    $delivered = (Invoke-DocGit $testRoot @('log','-1','--format=%H%n%s')).stdout.Trim().Split("`n")
    Assert-Delivery ($delivered[-1].Trim() -ceq 'Verified delivery') 'Cannot identify the expected delivery in Git history.'
    $paths = @((Invoke-DocGit $testRoot @('diff-tree','--no-commit-id','--name-only','-r',$delivered[0])).stdout.Trim().Split("`n") | ForEach-Object { $_.Trim() })
    Assert-Delivery ($paths.Count -eq $selected.Count -and !(@($paths | Where-Object { $_ -cnotin $selected }).Count)) 'Delivery contains unexpected paths.'
    $sameContent = (Invoke-DocGit $testRoot (@('diff','--quiet','--no-ext-diff','--no-textconv',$delivered[0],'--') + $selected) @(0,1)).code -eq 0
    Assert-Delivery $sameContent 'Committed paths do not match the verified content.'
    Assert-Delivery ((Invoke-DocGit $testRoot @('rev-list','--count',"$($baseline.head)..HEAD")).stdout.Trim() -eq 1) 'Expected one verified delivery commit.'
    $again = & $commit | ConvertFrom-Json
    Assert-Delivery ($again.result -ceq 'no-changes' -and $again.head -ceq $delivered[0]) 'Repeated delivery did not return the verified HEAD as parseable JSON.'
    Assert-Delivery ((Invoke-DocGit $testRoot @('diff','--cached','--binary')).stdout -ceq $before) 'Delivery altered unrelated staged edits.'
    'PASS lost delivery result reconciles to the verified commit without a duplicate'
} catch {
    $testFailed = $true
    throw
} finally {
    Invoke-TestCleanup -FixturePath $testRoot -TestFailed $testFailed -Cleanup {
        $env:GIT_TRACE = $trace
        $actual = Get-Item -LiteralPath $testRoot -Force
        if ($actual.FullName -ne $testRoot -or $actual.Name -notlike 'doc-dev-delivery-*' -or
            $actual.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
            ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected delivery fixture location' }
        Remove-Item -LiteralPath $actual.FullName -Recurse -Force
    }
}

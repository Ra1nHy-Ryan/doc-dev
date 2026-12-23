param(
    [Parameter(Position=0)][ValidateSet('probe','ensure','commit')][string]$GitAction,
    [Alias('Path')][string[]]$GitPath,
    [Alias('Message')][string]$GitMessage
)
. "$PSScriptRoot/git-common.ps1"

function Invoke-DocMilestoneCommit([string]$Root, [string]$GitRoot, [string]$Message, [string[]]$Paths) {
    if ([string]::IsNullOrWhiteSpace($Message)) { throw 'Provide the milestone commit message.' }
    $selected = @(Get-DocSelectedPaths $Paths)
    $head = Get-DocGitHead $Root
    foreach ($state in 'MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-merge', 'rebase-apply', 'sequencer') {
        $gitPath = (Invoke-DocGit $Root @('rev-parse', '--path-format=absolute', '--git-path', $state)).stdout.TrimEnd("`r", "`n")
        if (Test-Path -LiteralPath $gitPath) { throw 'Complete the in-progress Git operation before a milestone commit.' }
    }
    if ((Invoke-DocGit $Root (@('diff', '--cached', '--quiet', '--no-ext-diff', '--') + $selected) @(0, 1)).code) {
        throw 'A selected file already has staged changes. Reconcile those changes before the milestone commit.'
    }

    $newPaths = @(
        foreach ($relative in $selected) {
            $file = Get-DocSelectedFile $Root $relative
            if (!(Test-DocGitTracked $Root $GitRoot $relative $head)) {
                if (!$file) { throw "Selected file does not exist: '$relative'." }
                if ((Invoke-DocGit $Root @('check-ignore', '-q', '--', $relative) @(0, 1)).code -eq 0) {
                    throw "Git ignores selected file '$relative'. Review the selection."
                }
                $relative
            }
        }
    )
    if (!$newPaths.Count -and (Invoke-DocGit $Root (@('diff', '--quiet', '--no-ext-diff', '--no-textconv', '--') + $selected) @(0, 1)).code -eq 0) {
        return @{ result = 'no-changes'; head = $head }
    }

    # `commit --only` stages and commits the listed working-tree paths separately
    # from the rest of the index. New paths need intent-to-add entries first.
    try {
        if ($newPaths.Count) {
            $null = Invoke-DocGit $Root (@('add', '-N', '--') + $newPaths)
        }
        $null = Invoke-DocGit $Root (@('commit', '--only', '-m', $Message, '--') + $selected)
    } catch {
        if ($newPaths.Count -and (Get-DocGitHead $Root) -ceq $head) {
            if ((Invoke-DocGit $Root (@('diff', '--cached', '--quiet', '--no-ext-diff', '--') + $newPaths) @(0,1)).code -eq 0) {
                $null = Invoke-DocGit $Root (@('reset', '--quiet', '--') + $newPaths)
            }
        }
        throw
    }
    return @{ result = 'committed'; head = Get-DocGitHead $Root }
}

if (!$GitAction) { throw 'Provide probe, ensure, or commit.' }
$workingRoot = (Get-Location).ProviderPath
$repoRoot = Get-DocGitRoot $workingRoot
if ($GitAction -eq 'ensure' -and !$repoRoot) {
    $null = Invoke-DocGit $workingRoot @('init')
    $repoRoot = Get-DocGitRoot $workingRoot
    if (!$repoRoot) { throw 'Git did not initialize a worktree.' }
}
if ($GitAction -eq 'commit') {
    if (!$repoRoot) { throw 'No Git worktree. Use ensure for a confirmed new independent project.' }
    Invoke-DocMilestoneCommit $workingRoot $repoRoot $GitMessage $GitPath | ConvertTo-Json -Compress
} else {
    [ordered]@{ root = $repoRoot; head = if ($repoRoot) { Get-DocGitHead $workingRoot } } | ConvertTo-Json -Compress
}

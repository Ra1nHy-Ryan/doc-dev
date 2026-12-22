param(
    [Parameter(Position=0)][ValidateSet('probe','ensure','commit')][string]$GitAction,
    [Alias('Path')][string[]]$GitPath,
    [Alias('Message')][string]$GitMessage
)
. "$PSScriptRoot/common.ps1"

function Invoke-DocGit([string]$Root, [string[]]$Arguments, [int[]]$ExpectedExit = @(0), [string]$IndexFile) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = (Get-Command git -CommandType Application -TotalCount 1).Path
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.WorkingDirectory = $Root
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $start.StandardErrorEncoding = [Text.Encoding]::UTF8
    $start.Environment['LC_ALL'] = 'C'
    $start.Environment['GIT_TERMINAL_PROMPT'] = '0'
    if ($IndexFile) { $start.Environment['GIT_INDEX_FILE'] = $IndexFile }
    if ($IsWindows) {
        [void]$start.ArgumentList.Add('-c')
        [void]$start.ArgumentList.Add('core.longpaths=true')
    }
    # check-ignore accepts individual file names and rejects the literal pathspec flag.
    if ($Arguments[0] -cne 'check-ignore') { [void]$start.ArgumentList.Add('--literal-pathspecs') }
    foreach ($value in $Arguments) {
        [void]$start.ArgumentList.Add($value)
    }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $output = $stdout.GetAwaiter().GetResult()
        $diagnostic = $stderr.GetAwaiter().GetResult().Trim()
        if ($process.ExitCode -notin $ExpectedExit) {
            throw "git $($Arguments[0]) failed (exit $($process.ExitCode)). $diagnostic $($output.Trim())"
        }
        [pscustomobject]@{ code = $process.ExitCode; stdout = $output; stderr = $diagnostic }
    } finally {
        $process.Dispose()
    }
}

function Get-DocGitRoot([string]$Root) {
    foreach ($name in 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_COMMON_DIR', 'GIT_NAMESPACE') {
        if ([Environment]::GetEnvironmentVariable($name)) { throw "Clear $name before using doc-dev Git helpers." }
    }
    $result = Invoke-DocGit $Root @('rev-parse', '--show-toplevel') @(0, 128)
    if ($result.code -eq 0) {
        return (Resolve-Path -LiteralPath $result.stdout.TrimEnd("`r", "`n")).ProviderPath
    }
    if ($result.stderr -match '^fatal: not a git repository') { return }
    throw "Cannot determine the Git worktree. $($result.stderr)"
}

function Get-DocGitHead([string]$Root) {
    $head = Invoke-DocGit $Root @('rev-parse', '--verify', '--quiet', 'HEAD^{commit}') @(0, 1)
    if ($head.code -eq 0) { return $head.stdout.Trim() }
}

function Get-DocSelectedRelative([string]$Relative) {
    $normalized = $Relative.Replace('\', '/')
    foreach ($part in $normalized.Split('/')) {
        if (!$part -or $part -in '.', '..', '.git', '.doc-dev' -or
            $part -match '[\x00-\x1f:<>"|?*]|[. ]$' -or
            $part -match '^(CON|NUL|AUX|PRN|COM[0-9¹²³]|LPT[0-9¹²³])(\.|$)') {
            throw "Expected a project-relative file path. Invalid path '$Relative'."
        }
    }
    return $normalized
}

function Get-DocSelectedFile([string]$Root, [string]$Relative) {
    $path = Get-DocPath $Root $Relative
    if (Test-Path -LiteralPath $path) {
        $item = Get-Item -LiteralPath $path -Force
        if ($item -isnot [IO.FileInfo]) { throw "Select a file rather than a directory: '$Relative'." }
        return $item
    }
}

function Get-DocSelectedPaths([string[]]$Paths) {
    if (!$Paths) { throw 'Provide an explicit list of files.' }
    $unique = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($relative in $Paths) {
        $normalized = Get-DocSelectedRelative $relative
        if (!$unique.Add($normalized)) { throw "Duplicate path '$normalized'." }
        $normalized
    }
}

function Test-DocGitTracked([string]$Root, [string]$GitRoot, [string]$Relative, [string]$Head, [switch]$BaseOnly) {
    $index = (Invoke-DocGit $Root @('ls-files', '--stage', '-z', '--', $Relative)).stdout
    if ($index) {
        foreach ($line in $index.Split([char]0, [StringSplitOptions]::RemoveEmptyEntries)) {
            if ($line -cnotmatch "\A100(644|755) [a-f0-9]+ 0`t$([regex]::Escape($Relative))\z") {
                throw "Expected an ordinary Git file without unresolved changes: '$Relative'."
            }
        }
    }
    if ($Head) {
        $repoRelative = [IO.Path]::GetRelativePath($GitRoot, (Join-Path $Root $Relative)).Replace('\','/')
        $tree = (Invoke-DocGit $GitRoot @('ls-tree', '-z', $Head, '--', $repoRelative)).stdout
        if ($tree -and $tree -cnotmatch "\A100(644|755) blob [a-f0-9]+`t$([regex]::Escape($repoRelative))\x00\z") {
            throw "Expected an ordinary file at the Git baseline: '$Relative'."
        }
        if ($tree) { return $true }
    }
    return [bool]($index -and !$BaseOnly)
}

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

if ($MyInvocation.InvocationName -ne '.') {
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
}

. "$PSScriptRoot/common.ps1"

function Invoke-DocGit([string]$Root, [string[]]$Arguments, [int[]]$ExpectedExit = @(0), [string]$IndexFile) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $git = Get-Command git -CommandType Application -TotalCount 1 -ErrorAction SilentlyContinue
    if (!$git) { throw 'Git executable unavailable. Cannot determine repository status.' }
    $start.FileName = $git.Path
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
        Close-DocResource $process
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
    if ($result.stderr -cmatch '^fatal: not a git repository \(or any of the parent directories\): \.git$') {
        # Git can give the same diagnostic for an incomplete repository.
        for ($dir = [IO.DirectoryInfo]::new($Root); $dir; $dir = $dir.Parent) {
            if (Test-Path -LiteralPath (Join-Path $dir.FullName '.git') -ErrorAction Stop) {
                throw 'Cannot determine the Git worktree. An existing .git entry was not recognized.'
            }
        }
        return
    }
    throw "Cannot determine the Git worktree. $($result.stderr)"
}

function Assert-DocLocalExclusion([string]$Root, [string]$GitRoot) {
    $data = Get-DocPath $Root '.doc-dev'
    if ((Test-Path -LiteralPath $data) -and !(Test-Path -LiteralPath $data -PathType Container)) {
        throw 'Expected .doc-dev to be a directory.'
    }
    $relative = [IO.Path]::GetRelativePath($GitRoot, $data).Replace([IO.Path]::DirectorySeparatorChar, '/')
    if ([IO.Path]::IsPathRooted($relative) -or $relative -match '^\.\./|[\r\n]') {
        throw 'Invalid project location for Git exclusion.'
    }
    if ((Invoke-DocGit $GitRoot @('ls-files','-z','--',$relative)).stdout) {
        throw "Git already tracks '$relative'. Review the index before writing local data."
    }
    $check = @('check-ignore','-q','--',"$relative/")
    if ((Invoke-DocGit $GitRoot $check @(0,1)).code -eq 0) { return }

    # Linked worktrees can share this file. Append one anchored literal pattern.
    $exclude = (Invoke-DocGit $GitRoot @('rev-parse','--path-format=absolute','--git-path','info/exclude')).stdout.TrimEnd("`r","`n")
    $common = (Invoke-DocGit $GitRoot @('rev-parse','--path-format=absolute','--git-common-dir')).stdout.TrimEnd("`r","`n")
    $path = Get-DocPath ([IO.Path]::GetFullPath($common)) 'info/exclude'
    if ($path -cne [IO.Path]::GetFullPath($exclude)) { throw 'Unexpected Git exclude location.' }
    $pattern = '/' + ($relative -replace '([\\*?\[\]])', '\$1') + '/'
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $stream = [IO.File]::Open($path, 'OpenOrCreate', 'ReadWrite', 'Read')
    try {
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true, 1024, $true)
        try {
            while ($null -ne ($line = $reader.ReadLine())) {
                if ($line -ceq $pattern) {
                    throw "Existing Git exclude rule '$pattern' in '$path' is ineffective. No rule was appended on this attempt. Check conflicting Git ignore rules."
                }
            }
        } finally { Close-DocResource $reader }
        $prefix = ''
        if ($stream.Length) {
            $stream.Position = $stream.Length - 1
            if ($stream.ReadByte() -ne 10) { $prefix = "`n" }
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes("$prefix$pattern`n")
        $stream.Write($bytes, 0, $bytes.Length)
    } finally { Close-DocResource $stream }
    if ((Invoke-DocGit $GitRoot $check @(0,1)).code) {
        throw "Git exclusion failed for '$relative'. Rule '$pattern' was appended to '$path' but is ineffective. Project .gitignore was unchanged. Check conflicting Git ignore rules before continuing."
    }
}

function Get-DocGitHead([string]$Root) {
    $head = Invoke-DocGit $Root @('rev-parse', '--verify', '--quiet', 'HEAD^{commit}') @(0, 1)
    if ($head.code -eq 0) {
        $commit = $head.stdout.Trim()
        if ($commit -cmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z') { return $commit }
        throw 'Git returned an invalid HEAD commit ID.'
    }
    if ($head.stderr) { throw "Cannot determine the Git HEAD. $($head.stderr)" }

    # The quiet lookup can also fail for a detached HEAD pointing at a missing
    # object. Only a symbolic HEAD with an absent branch is still unborn.
    $symbolic = Invoke-DocGit $Root @('symbolic-ref', '--quiet', 'HEAD') @(0, 1)
    $branch = $symbolic.stdout.Trim()
    if ($symbolic.code -eq 0 -and !$symbolic.stderr -and $branch.StartsWith('refs/heads/', [StringComparison]::Ordinal)) {
        $ref = Invoke-DocGit $Root @('for-each-ref', '--format=%(refname)', '--', $branch)
        if (!$ref.stdout -and !$ref.stderr) { return }
    }
    throw 'Cannot determine the Git HEAD. HEAD does not resolve to a commit.'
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

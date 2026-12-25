param(
    [Parameter(Mandatory, Position=0)][ValidateSet('save','check')][string]$Action,
    [Parameter(Mandatory)][string]$TaskId,
    [string[]]$Path,
    [string]$SnapshotId
)
. "$PSScriptRoot/git-common.ps1"

. "$PSScriptRoot/snapshot-common.ps1"

function Save-DocSnapshot([string]$Root, [string]$Task, [string[]]$Paths) {
    $selected = @(Get-DocSelectedPaths $Paths)
    if ($selected.Count -gt $snapshotEntryLimit) { throw "Select at most $snapshotEntryLimit files per snapshot." }
    foreach ($relative in $selected) { Assert-DocSnapshotPath $relative }

    $gitRoot = Get-DocGitRoot $Root
    if (!$gitRoot) { throw 'Pause snapshots require the project Git worktree.' }
    $head = Get-DocGitHead $Root
    Assert-DocLocalExclusion $Root $gitRoot
    $id = [DateTime]::UtcNow.ToString("yyyyMMdd'T'HHmmssfffffff'Z'", [cultureinfo]::InvariantCulture) + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $relativeSnapshot = ".doc-dev/snapshots/$Task/$id"
    $destination = Get-DocPath $Root $relativeSnapshot
    $staging = Get-DocPath $Root "$relativeSnapshot.tmp"
    $temporaryFiles = [Collections.Generic.List[string]]::new()
    $published = $false
    $null = New-Item -Path $staging -ItemType Directory -ErrorAction Stop
    try {
        # A fresh index at HEAD lets Git compare the actual files with the baseline,
        # independent of staged edits or deletions in the user's real index.
        $scratchIndex = Join-Path $staging 'scratch.index'
        if ($head) {
            $temporaryFiles.Add('scratch.index')
            $temporaryFiles.Add('scratch.index.lock')
            $null = Invoke-DocGit $Root @('read-tree', $head) -IndexFile $scratchIndex
        }
        $patchPaths = [Collections.Generic.List[string]]::new()
        $payloadBytes = 0L
        $diffArgs = @('diff', '--no-relative', '--no-ext-diff', '--no-textconv', '--no-renames', '--ignore-submodules=all')
        $entries = @(
            for ($i = 0; $i -lt $selected.Count; $i++) {
                $relative = $selected[$i]
                $file = Get-DocSelectedFile $Root $relative
                $fingerprint = Get-DocFingerprint $file
                if (Test-DocGitTracked $Root $gitRoot $relative $head -BaseOnly) {
                    $source = 'tracked'
                    $changed = (Invoke-DocGit $Root ($diffArgs + @('--quiet', '--', $relative)) @(0, 1) -IndexFile $scratchIndex).code
                    $storage = if ($changed) { 'patch' } else { 'baseline' }
                    if ($changed) { $patchPaths.Add($relative) }
                } else {
                    if (!$file) { throw "Source file is missing: '$relative'." }
                    if (Test-DocGitTracked $Root $gitRoot $relative $head) { $source = 'staged-new' }
                    elseif ((Invoke-DocGit $Root @('check-ignore', '-q', '--', $relative) @(0, 1)).code -eq 0) { $source = 'ignored' }
                    else { $source = 'untracked' }
                    $storage = 'copy'
                    $payloadBytes += $fingerprint.size
                    if ($payloadBytes -gt $snapshotSizeLimit) { throw 'Snapshot payload exceeds the size limit.' }
                    $copyPath = Join-Path $staging "files/$i"
                    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $copyPath))
                    $temporaryFiles.Add("files/$i")
                    [IO.File]::Copy($file.FullName, $copyPath, $false)
                }
                [ordered]@{ path = $relative; source = $source; storage = $storage; size = $fingerprint.size; sha256 = $fingerprint.sha256 }
            }
        )
        $patch = $null
        if ($patchPaths.Count) {
            $patchFile = Join-Path $staging 'changes.patch'
            $temporaryFiles.Add('changes.patch')
            $flags = @('--binary', '--full-index', '--src-prefix=a/', '--dst-prefix=b/', "--output=$patchFile", '--')
            $null = Invoke-DocGit $Root ($diffArgs + $flags + $patchPaths.ToArray()) -IndexFile $scratchIndex
            $patchItem = Get-Item -LiteralPath $patchFile -Force
            if (!$patchItem.Length -or ($payloadBytes + $patchItem.Length) -gt $snapshotSizeLimit) { throw 'Empty or oversized snapshot patch.' }
            $patch = @{ size = $patchItem.Length; sha256 = (Get-FileHash -LiteralPath $patchFile -Algorithm SHA256).Hash }
        }
        if (Test-Path -LiteralPath $scratchIndex) { Remove-Item -LiteralPath $scratchIndex }
        if ((Get-DocGitHead $Root) -cne $head) { throw 'The Git baseline changed during snapshot. Review the workspace and retry.' }
        foreach ($entry in $entries) {
            if (!(Compare-DocFingerprint (Get-DocFingerprint (Get-DocSelectedFile $Root $entry.path)) $entry)) {
                throw "Source changed during snapshot: '$($entry.path)'."
            }
        }
        $manifest = [ordered]@{ task = $Task; snapshot = $id; head = $head; patch = $patch; entries = $entries }
        $temporaryFiles.Add('manifest.json')
        [IO.File]::WriteAllText((Join-Path $staging 'manifest.json'), ($manifest | ConvertTo-Json -Depth 5) + "`n")
        $null = Read-DocManifest $staging $Task $id
        [IO.Directory]::Move($staging, $destination)
        $published = $true
    } finally {
        if (!$published) {
            try {
                foreach ($temporary in $temporaryFiles) {
                    $filePath = Get-DocPath $Root "$relativeSnapshot.tmp/$temporary"
                    if (Test-Path -LiteralPath $filePath -PathType Leaf) {
                        Remove-Item -LiteralPath $filePath -ErrorAction Stop
                    }
                }
                $copyDirectory = Get-DocPath $Root "$relativeSnapshot.tmp/files"
                if (Test-Path -LiteralPath $copyDirectory -PathType Container) {
                    [IO.Directory]::Delete($copyDirectory)
                }
                [IO.Directory]::Delete((Get-DocPath $Root "$relativeSnapshot.tmp"))
            } catch {
                [Console]::Error.WriteLine("doc-dev: could not remove temporary snapshot '$relativeSnapshot.tmp'. $($_.Exception.Message)")
            }
        }
    }
    [ordered]@{ snapshotId = $id; path = $relativeSnapshot; saved = $entries }
}

function Compare-DocSnapshot([string]$Root, [string]$Task, [string]$Id) {
    if ($Id -cnotmatch $snapshotIdPattern) { throw 'Provide a valid snapshot ID.' }
    $relativeSnapshot = ".doc-dev/snapshots/$Task/$Id"
    $directory = Get-DocPath $Root $relativeSnapshot
    $manifest = Read-DocManifest $directory $Task $Id
    $files = @(
        for ($i = 0; $i -lt $manifest.entries.Count; $i++) {
            $entry = $manifest.entries[$i]
            $restoreSource = switch ($entry.storage) {
                'copy' { "$relativeSnapshot/files/$i" }
                'patch' { "$relativeSnapshot/changes.patch" }
                'baseline' { $manifest.head }
            }
            try {
                $file = Get-DocSelectedFile $Root $entry.path
                $status = if (!$file) {
                    if ($null -eq $entry.size) { 'match' } else { 'missing' }
                } elseif ($file.Length -gt $snapshotFileLimit) { 'changed' }
                elseif (Compare-DocFingerprint (Get-DocFingerprint $file) $entry) { 'match' }
                else { 'changed' }
            } catch {
                $status = 'conflict'
            }
            [ordered]@{ path = $entry.path; status = $status; source = $restoreSource }
        }
    )
    $gitRoot = Get-DocGitRoot $Root
    $current = if ($gitRoot) { Get-DocGitHead $Root }
    [ordered]@{ snapshotId = $Id; baseline = $manifest.head; currentHead = $current; baselineMatches = [bool]($gitRoot -and $current -ceq $manifest.head); files = $files }
}

Assert-DocId $TaskId
$workingRoot = (Get-Location).ProviderPath
if ($Action -eq 'save') {
    if ($SnapshotId) { throw 'A new snapshot ID is assigned on save.' }
    $statePath = Get-DocPath $workingRoot ".doc-dev/tasks/$TaskId/STATE.md"
    if (!(Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw 'Missing STATE. Save a checkpoint before creating a pause snapshot.'
    }
    $guard = Enter-DocTaskLock $workingRoot $TaskId -ExistingOnly
    try {
        if ($env:CODEX_THREAD_ID) {
            $binding = Get-DocBinding $workingRoot $env:CODEX_THREAD_ID
            if ($binding -and $binding.taskId -cne $TaskId) {
                throw 'Another task is bound. Verify the pause target before creating a snapshot.'
            }
        }
        if ((Get-DocState $workingRoot $TaskId).status -ceq 'completed') {
            throw 'Completed tasks cannot save a pause snapshot.'
        }
        Save-DocSnapshot -Root $workingRoot -Task $TaskId -Paths $Path | ConvertTo-Json -Depth 5 -Compress
    } finally { Close-DocResource $guard }
} else {
    if ($Path) { throw 'Check reads the paths listed in the snapshot.' }
    Compare-DocSnapshot -Root $workingRoot -Task $TaskId -Id $SnapshotId | ConvertTo-Json -Depth 5 -Compress
}

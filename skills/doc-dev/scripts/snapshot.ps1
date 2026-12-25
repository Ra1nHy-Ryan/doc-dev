param(
    [Parameter(Mandatory, Position=0)][ValidateSet('save','check')][string]$Action,
    [Parameter(Mandatory)][string]$TaskId,
    [string[]]$Path,
    [string]$SnapshotId
)
. "$PSScriptRoot/git-common.ps1"

$snapshotFileLimit = 8MB
$snapshotSizeLimit = 16MB
$snapshotEntryLimit = 128
$snapshotIdPattern = '\A[0-9]{8}T[0-9]{13}Z-[a-f0-9]{8}\z'
$snapshotHashPattern = '\A[A-F0-9]{64}\z'

function Assert-DocSnapshotPath([string]$Relative) {
    if ((Get-DocSelectedRelative $Relative) -cne $Relative) { throw 'Snapshot paths must use forward slashes.' }
    foreach ($part in $Relative.Split('/')) {
        if ($part -match '^(\.aws|\.ssh|\.gnupg|\.codex|\.venv|node_modules|\.npmrc|\.netrc|\.pypirc|credentials\.json|secrets\.json)$' -or
            $part -match '^((\.env|id_(rsa|dsa|ecdsa|ed25519))(\.|$)|.+\.(pem|key|pfx|p12|jks|keystore)$)') {
            throw "Excluded from pause snapshots: '$Relative'."
        }
    }
}

function Get-DocFingerprint([IO.FileInfo]$File) {
    if (!$File) { return @{ size = $null; sha256 = $null } }
    $bytes = $File.Length
    if ($bytes -gt $snapshotFileLimit) { throw "File exceeds the $snapshotFileLimit byte snapshot limit: '$($File.Name)'." }
    return @{ size = $bytes; sha256 = (Get-FileHash -LiteralPath $File.FullName -Algorithm SHA256).Hash }
}

function Compare-DocFingerprint($Left, $Right) {
    return ($Left.size -eq $Right.size -and $Left.sha256 -ceq $Right.sha256)
}

function Read-DocManifest([string]$Directory, [string]$Task, [string]$Id) {
    $file = Get-DocSelectedFile $Directory 'manifest.json'
    if (!$file -or $file.Length -gt 256KB) { throw 'Missing or oversized snapshot manifest.' }
    $json = [IO.File]::ReadAllText($file.FullName, [Text.UTF8Encoding]::new($false, $true))
    $doc = [Text.Json.JsonDocument]::Parse([string]$json)
    function Assert-ManifestShape($Object, [string[]]$Keys) {
        if ($Object.ValueKind -ne [Text.Json.JsonValueKind]::Object) { throw 'Expected a JSON object in the snapshot manifest.' }
        $actual = @($Object.EnumerateObject().Name)
        if ($actual.Count -ne $Keys.Count -or @($Keys | Where-Object { $_ -cnotin $actual }).Count) {
            throw 'Invalid or duplicate keys in the snapshot manifest.'
        }
    }
    try {
        $manifestRoot = $doc.RootElement
        Assert-ManifestShape $manifestRoot @('task','snapshot','head','patch','entries')
        if ($manifestRoot.GetProperty('patch').ValueKind -ne [Text.Json.JsonValueKind]::Null) {
            Assert-ManifestShape ($manifestRoot.GetProperty('patch')) @('size','sha256')
        }
        foreach ($row in $manifestRoot.GetProperty('entries').EnumerateArray()) {
            Assert-ManifestShape $row @('path','source','storage','size','sha256')
        }
    } finally {
        $doc.Dispose()
    }
    $manifest = ConvertFrom-Json -InputObject $json -AsHashtable -Depth 8
    if ($manifest.task -isnot [string] -or $manifest.task -cne $Task -or
        $manifest.snapshot -isnot [string] -or $manifest.snapshot -cne $Id -or
        ($null -ne $manifest.head -and ($manifest.head -isnot [string] -or $manifest.head -cnotmatch '\A([a-f0-9]{40}|[a-f0-9]{64})\z')) -or
        !$manifest.entries.Count -or $manifest.entries.Count -gt $snapshotEntryLimit) {
        throw 'Invalid snapshot metadata or mismatched task.'
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    function Assert-Fingerprint($Fingerprint, [int]$Maximum, [switch]$AllowMissing) {
        if ($AllowMissing -and $null -eq $Fingerprint.size -and $null -eq $Fingerprint.sha256) { return }
        if (($Fingerprint.size -isnot [long] -and $Fingerprint.size -isnot [int]) -or
            $Fingerprint.size -lt 0 -or $Fingerprint.size -gt $Maximum -or
            $Fingerprint.sha256 -isnot [string] -or $Fingerprint.sha256 -cnotmatch $snapshotHashPattern) {
            throw 'Invalid snapshot fingerprint.'
        }
    }
    $payloadBytes = 0L
    for ($i = 0; $i -lt $manifest.entries.Count; $i++) {
        $entry = $manifest.entries[$i]
        if ($entry.path -isnot [string] -or !$seen.Add($entry.path) -or
            $entry.source -isnot [string] -or $entry.source -cnotin 'tracked','staged-new','untracked','ignored' -or
            $entry.storage -isnot [string] -or $entry.storage -cnotin 'copy','patch','baseline' -or
            ($entry.source -ceq 'tracked') -ne ($entry.storage -cne 'copy') -or
            ($entry.source -ceq 'tracked' -and !$manifest.head)) {
            throw 'Invalid snapshot file entry.'
        }
        Assert-DocSnapshotPath $entry.path
        Assert-Fingerprint $entry $snapshotFileLimit -AllowMissing:($entry.storage -ceq 'patch')
        if ($entry.storage -ceq 'copy') {
            $payloadBytes += $entry.size
            if ($payloadBytes -gt $snapshotSizeLimit) { throw 'Snapshot payload exceeds the size limit.' }
            $copy = Get-DocSelectedFile $Directory "files/$i"
            if (!$copy -or !(Compare-DocFingerprint (Get-DocFingerprint $copy) $entry)) { throw 'Snapshot file copy is missing or changed.' }
        }
    }
    $hasPatch = $manifest.entries.storage -ccontains 'patch'
    if ($hasPatch -ne ($null -ne $manifest.patch) -or ($hasPatch -and !$manifest.head)) { throw 'Invalid snapshot patch metadata.' }
    if ($hasPatch) {
        Assert-Fingerprint $manifest.patch $snapshotSizeLimit
        if (($payloadBytes + $manifest.patch.size) -gt $snapshotSizeLimit) { throw 'Snapshot payload exceeds the size limit.' }
        $patch = Get-DocSelectedFile $Directory 'changes.patch'
        if (!$patch -or !$manifest.patch.size -or $patch.Length -ne $manifest.patch.size -or
            (Get-FileHash -LiteralPath $patch.FullName -Algorithm SHA256).Hash -cne $manifest.patch.sha256) {
            throw 'Snapshot patch is missing or changed.'
        }
    }
    return $manifest
}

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
    $null = [IO.Directory]::CreateDirectory($staging)
    try {
        # A fresh index at HEAD lets Git compare the actual files with the baseline,
        # independent of staged edits or deletions in the user's real index.
        $scratchIndex = Join-Path $staging 'scratch.index'
        if ($head) { $null = Invoke-DocGit $Root @('read-tree', $head) -IndexFile $scratchIndex }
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
                    [IO.File]::Copy($file.FullName, $copyPath, $false)
                }
                [ordered]@{ path = $relative; source = $source; storage = $storage; size = $fingerprint.size; sha256 = $fingerprint.sha256 }
            }
        )
        $patch = $null
        if ($patchPaths.Count) {
            $patchFile = Join-Path $staging 'changes.patch'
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
        [IO.File]::WriteAllText((Join-Path $staging 'manifest.json'), ($manifest | ConvertTo-Json -Depth 5) + "`n")
        $null = Read-DocManifest $staging $Task $id
        [IO.Directory]::Move($staging, $destination)
    } finally {
        if (Test-Path -LiteralPath $staging) {
            $resolved = (Get-Item -LiteralPath (Get-DocPath $Root "$relativeSnapshot.tmp") -Force).FullName
            if ($resolved -ceq $staging) { Remove-Item -LiteralPath $resolved -Recurse -Force }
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
    if ($env:CODEX_THREAD_ID) {
        $binding = Get-DocBinding $workingRoot $env:CODEX_THREAD_ID
        if ($binding -and $binding.taskId -cne $TaskId) {
            throw 'Another task is bound. Verify the pause target before creating a snapshot.'
        }
    }
    Save-DocSnapshot $workingRoot $TaskId $Path | ConvertTo-Json -Depth 5 -Compress
} else {
    if ($Path) { throw 'Check reads the paths listed in the snapshot.' }
    Compare-DocSnapshot $workingRoot $TaskId $SnapshotId | ConvertTo-Json -Depth 5 -Compress
}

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
        Close-DocResource $doc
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

function Assert-DocUntrackedDirectory([string]$GitRoot, [string]$Directory) {
    if (!$gitRoot) { return }
    $relative = [IO.Path]::GetRelativePath($gitRoot, $Directory).Replace('\','/')
    $head = Get-DocGitHead $gitRoot
    $tracked = (Invoke-DocGit $gitRoot @('ls-files','-z','--',$relative)).stdout
    if (!$tracked -and $head) {
        $tracked = (Invoke-DocGit $gitRoot @('ls-tree','-rz','--name-only',$head,'--',$relative)).stdout
    }
    if ($tracked) {
        $first = $tracked.Split([char]0)[0]
        throw "Git tracks '$first'. Verify the index and HEAD before retrying finish."
    }
}

function Remove-DocCompletedSnapshots([string]$Root, [string]$Task) {
    # The caller holds the task lock and has verified that this task is completed.
    Assert-DocId $Task
    $result = @{ removed = @(); retained = @() }
    $relativeRoot = ".doc-dev/snapshots/$Task"
    try {
        $taskSnapshots = Get-DocPath $Root $relativeRoot
        if (!(Test-Path -LiteralPath $taskSnapshots)) { return $result }
        $directory = Get-Item -LiteralPath $taskSnapshots -Force
        if ($directory -isnot [IO.DirectoryInfo] -or $directory.Name -cne $Task) {
            throw 'Unexpected snapshot task directory.'
        }

        $gitRoot = Get-DocGitRoot $Root
        Assert-DocUntrackedDirectory -GitRoot $gitRoot -Directory $taskSnapshots
        $snapshots = @(Get-ChildItem -LiteralPath $taskSnapshots -Force)
    } catch {
        $result.retained += @{ path = $relativeRoot; reason = $_.Exception.Message }
        return $result
    }

    foreach ($snapshot in $snapshots) {
        $relative = "$relativeRoot/$($snapshot.Name)"
        try {
            if ($snapshot.Name -cnotmatch $snapshotIdPattern -or $snapshot -isnot [IO.DirectoryInfo]) {
                throw 'Unrecognized snapshot entry.'
            }
            $path = Get-DocPath $Root $relative
            $manifest = Read-DocManifest -Directory $path -Task $Task -Id $snapshot.Name
            if ($manifest.head) {
                if (!$gitRoot -or (Invoke-DocGit $gitRoot @('cat-file','-t',$manifest.head)).stdout.Trim() -cne 'commit') {
                    throw 'Snapshot Git baseline cannot be verified.'
                }
            }

            $copies = @(
                for ($i = 0; $i -lt $manifest.entries.Count; $i++) {
                    $entry = $manifest.entries[$i]
                    if (!(Compare-DocFingerprint (Get-DocFingerprint (Get-DocSelectedFile $Root $entry.path)) $entry)) {
                        throw "Current workspace differs from saved content of '$($entry.path)'."
                    }
                    if ($entry.storage -ceq 'copy') { "$i" }
                }
            )
            $expected = @('manifest.json')
            if ($copies.Count) { $expected += 'files' }
            if ($manifest.patch) { $expected += 'changes.patch' }
            $children = @(Get-ChildItem -LiteralPath $path -Force)
            if ($children.Count -ne $expected.Count -or @($children | Where-Object Name -cnotin $expected).Count) {
                throw 'Unknown entries in snapshot.'
            }
            if ($copies.Count) {
                $copiesPath = Get-DocPath $path 'files'
                $copyItems = @(Get-ChildItem -LiteralPath $copiesPath -Force)
                if ($copyItems.Count -ne $copies.Count -or @($copyItems | Where-Object Name -cnotin $copies).Count) {
                    throw 'Unknown entries in snapshot file copies.'
                }
            }
            if ($manifest.patch) {
                $patch = Get-DocPath $path 'changes.patch'
                $check = Invoke-DocGit $gitRoot @('apply','--reverse','--check','--whitespace=nowarn','--',$patch) @(0,1,128)
                if ($check.code -or $check.stderr) { throw 'Snapshot patch does not match the current workspace.' }
            }

            # Delete only verified regular files and then empty directories.
            foreach ($copy in $copies) {
                [IO.File]::Delete((Get-DocPath $path "files/$copy"))
            }
            if ($copies.Count) { [IO.Directory]::Delete((Get-DocPath $path 'files')) }
            if ($manifest.patch) {
                [IO.File]::Delete((Get-DocPath $path 'changes.patch'))
            }
            [IO.File]::Delete((Get-DocPath $path 'manifest.json'))
            [IO.Directory]::Delete((Get-DocPath $Root $relative))
            $result.removed += $relative
        } catch {
            $result.retained += @{ path = $relative; reason = $_.Exception.Message }
        }
    }
    if (!$result.retained.Count) {
        try { [IO.Directory]::Delete((Get-DocPath $Root $relativeRoot)) }
        catch { $result.retained += @{ path = $relativeRoot; reason = $_.Exception.Message } }
    }
    return $result
}

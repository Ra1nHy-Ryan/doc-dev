. "$PSScriptRoot/common.ps1"

[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

function Read-DocHookEvent([string]$Name) {
    try {
        $data = [Console]::In.ReadToEnd() | ConvertFrom-Json -AsHashtable
        if ($data -isnot [System.Collections.IDictionary] -or
            $data.hook_event_name -cne $Name -or $data.cwd -isnot [string] -or
            ![IO.Path]::IsPathFullyQualified($data.cwd) -or $data.session_id -isnot [string]) { return }
        Assert-DocId $data.session_id
        $data.cwd = (Resolve-Path -LiteralPath $data.cwd).ProviderPath
        if (!(Test-Path -LiteralPath $data.cwd -PathType Container)) { return }
        return $data
    } catch { return }
}

function Get-DocHookHead([string]$Root) {
    try {
        $top = & git -C $Root rev-parse --show-toplevel 2>$null
        if ($LASTEXITCODE -ne 0 -or $top -isnot [string]) { return }
        $hash = & git -C $Root rev-parse --verify HEAD 2>$null
        if ($LASTEXITCODE -eq 0 -and $hash -is [string] -and $hash -cmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z') {
            return $hash
        }
        # An existing repository before its first commit is distinct from no Git evidence.
        return 'unborn'
    } catch { return }
}

function Get-DocHookWatches([string]$Root, [string]$StateText) {
    $found = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($match in [regex]::Matches($StateText, '(?m)^- Watch: ([^\r\n]{1,200})\r?$')) {
        $relative = $match.Groups[1].Value.Trim().Trim([char]96)
        if ($relative -notmatch '\A[\p{L}\p{M}\p{N}_. /-]+\z' -or
            $relative -match '(?:^|/)(?:\.{1,2}|\.git|\.doc-dev)?(?:/|$)|(?:^|/) |[ .](?:/|$)') { continue }
        if ($found.Contains($relative)) { continue }
        try {
            $path = Get-DocPath $Root $relative
            if (!(Test-Path -LiteralPath $path)) {
                $found.Add($relative, $null)
            } else {
                $item = Get-Item -LiteralPath $path -Force
                if ($item -is [IO.FileInfo]) {
                    $found.Add($relative, [ordered]@{ length = $item.Length; changed = $item.LastWriteTimeUtc.Ticks })
                }
            }
        } catch { continue }
        if ($found.Count -ge 8) { break }
    }
    return ,$found
}

function Read-DocHookSnapshot([string]$Root, [string]$Thread, [string]$Task) {
    $path = Get-DocPath $Root ".doc-dev/runtime/$Thread.json"
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $record = (Read-DocFile $path 8192).text | ConvertFrom-Json -AsHashtable
    if ($record -isnot [System.Collections.IDictionary] -or $record.Count -ne 9 -or
        $record.schema -isnot [long] -or $record.schema -ne 1 -or
        $record.cwd -isnot [string] -or $record.thread -isnot [string] -or $record.task -isnot [string] -or
        $record.cwd -cne $Root -or $record.thread -cne $Thread -or $record.task -cne $Task -or
        $record.trigger -isnot [string] -or $record.trigger -cnotin 'manual','auto' -or
        $record.revision -isnot [long] -or $record.revision -lt 1 -or
        $record.stateHash -isnot [string] -or $record.stateHash -cnotmatch '\A[0-9A-F]{64}\z' -or
        ($null -ne $record.head -and
            ($record.head -isnot [string] -or $record.head -cnotmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64}|unborn)\z')) -or
        $record.files -isnot [System.Collections.IDictionary] -or $record.files.Count -gt 8) {
        throw 'Invalid doc-dev runtime record'
    }
    foreach ($file in $record.files.Values) {
        if ($null -eq $file) { continue }
        if ($file -isnot [System.Collections.IDictionary] -or $file.Count -ne 2 -or
            $file.length -isnot [long] -or $file.length -lt 0 -or
            $file.changed -isnot [long] -or $file.changed -lt 1) { throw 'Invalid file metadata' }
    }
    return $record
}

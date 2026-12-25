. "$PSScriptRoot/git-common.ps1"

function Read-DocHookEvent([string]$Name) {
    try {
        if ([Console]::InputEncoding.CodePage -ne 65001) { [Console]::InputEncoding = [Text.UTF8Encoding]::new($false) }
        if ([Console]::OutputEncoding.CodePage -ne 65001) { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) }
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

function Get-DocHookRoot([string]$Cwd, [string]$Thread) {
    $gitRoot = Get-DocGitRoot $Cwd
    if ($gitRoot) { return $gitRoot }
    $local = Find-DocLocalRoot -Root $Cwd -Thread $Thread
    if ($local) { return $local }
    return $Cwd
}

function Get-DocHookHead([string]$Root) {
    try {
        if (!(Get-DocGitRoot $Root)) { return }
        $head = Get-DocGitHead $Root
        if ($head) { return $head }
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
        if ($found.get_Count() -ge 8) { break }
    }
    return ,$found
}

# Rename within the same directory before reading. Only the fixed name is eligible
# for consumption. A failed or late cleanup can never touch the next fixed record.
function Receive-DocHookSnapshot([string]$Root, [string]$Thread) {
    Assert-DocId $Thread
    $path = Get-DocPath $Root ".doc-dev/runtime/$Thread.json"
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $claim = "$path.$([guid]::NewGuid()).claimed"
    try { [IO.File]::Move($path, $claim) }
    catch [IO.FileNotFoundException] { return }
    return $claim
}

function Remove-DocHookClaim([string]$Claim) {
    if (!$Claim) { return }
    try { Remove-Item -LiteralPath $Claim -ErrorAction Stop }
    catch { [Console]::Error.WriteLine('doc-dev: could not delete retired runtime data.') }
}

function Read-DocHookSnapshot([string]$Path, [string]$Root, $Binding) {
    # Reject evidence predating this binding, including rebinding to the same task.
    # A newer timestamp alone cannot identify a particular compaction.
    $created = [DateTimeOffset]::Parse($Binding.createdAt, [Globalization.CultureInfo]::InvariantCulture)
    if ([IO.File]::GetLastWriteTimeUtc($Path) -lt $created.UtcDateTime) { throw 'Runtime predates binding' }
    return Read-DocRuntimeRecord -Path $Path -Root $Root -Thread $Binding.sessionId -Task $Binding.taskId
}

function Read-DocRuntimeRecord([string]$Path, [string]$Root, [string]$Thread, [string]$Task) {
    $json = (Read-DocFile $Path 8192).text
    $doc = [Text.Json.JsonDocument]::Parse($json)
    try {
        $keys = @('cwd','thread','task','trigger','revision','stateHash','head','files')
        foreach ($field in $doc.RootElement.EnumerateObject()) {
            if ($field.Name -cnotin $keys) { throw 'Unexpected or duplicate runtime key' }
            $keys = @($keys -cne $field.Name)
        }
        if ($keys.Count) { throw 'Missing runtime key' }
        # ConvertFrom-Json would silently keep the last duplicate property.
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($watch in $doc.RootElement.GetProperty('files').EnumerateObject()) {
            if (!$names.Add($watch.Name)) { throw 'Duplicate watch entry' }
            if ($watch.Value.ValueKind -eq 'Null') { continue }
            if (@($watch.Value.EnumerateObject()).Count -ne 2) { throw 'Invalid watch entry' }
        }
    } finally { Close-DocResource $doc }
    $record = $json | ConvertFrom-Json -AsHashtable -Depth 5
    if ($record -isnot [System.Collections.IDictionary] -or $record.Count -ne 8 -or
        $record.cwd -isnot [string] -or $record.thread -isnot [string] -or $record.task -isnot [string] -or
        $record.cwd -cne $Root -or $record.thread -cne $Thread -or $record.task -cne $Task -or
        $record.trigger -isnot [string] -or $record.trigger -cnotin 'manual','auto' -or
        $record.revision -isnot [long] -or $record.revision -lt 1 -or
        $record.stateHash -isnot [string] -or $record.stateHash -cnotmatch '\A[0-9A-F]{64}\z' -or
        ($null -ne $record.head -and
            ($record.head -isnot [string] -or $record.head -cnotmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64}|unborn)\z')) -or
        $record.files -isnot [System.Collections.IDictionary] -or $record.files.get_Count() -gt 8) {
        throw 'Invalid doc-dev runtime record'
    }
    foreach ($file in $record.files.get_Values()) {
        if ($null -eq $file) { continue }
        if ($file -isnot [System.Collections.IDictionary] -or $file.Count -ne 2 -or
            $file.length -isnot [long] -or $file.length -lt 0 -or
            $file.changed -isnot [long] -or $file.changed -lt 1) { throw 'Invalid file metadata' }
    }
    return $record
}

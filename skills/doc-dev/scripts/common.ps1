$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Assert-DocId([string]$Value) {
    if ($Value -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,95}\z' -or
        $Value -match '^(CON|NUL|AUX|PRN|COM\d|LPT\d)$') { throw 'Invalid doc-dev identifier' }
}

function Get-DocPath([string]$Root, [string]$Relative) {
    if (![IO.Path]::IsPathFullyQualified($Root)) { throw 'Invalid doc-dev root' }
    $path = $Root
    foreach ($segment in $Relative.Split('/')) {
        if (!$segment -or $segment.EndsWith('.') -or $segment.EndsWith(' ') -or
            $segment -match '[\\:]' -or
            $segment.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
            $segment -match '^(CON|NUL|AUX|PRN|COM[0-9¹²³]|LPT[0-9¹²³])(?:\.|$)') {
            throw 'Invalid relative doc-dev path'
        }
        $path = Join-Path $path $segment
        try { $entry = Get-Item -Force -LiteralPath $path -ErrorAction Stop }
        catch [System.Management.Automation.ItemNotFoundException] { continue }
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Linked doc-dev path'
        }
    }
    return $path
}

function Read-DocFile([string]$Path, [int]$Limit) {
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite,Delete')
    try {
        $bytes = [byte[]]::new($Limit + 1)
        $length = 0
        while ($length -lt $bytes.Length) {
            $count = $stream.Read($bytes, $length, $bytes.Length - $length)
            if (!$count) { break }
            $length += $count
        }
        if ($length -gt $Limit) { throw "Oversized doc-dev file (limit $Limit bytes)" }
        $memory = [IO.MemoryStream]::new($bytes, 0, $length, $false)
        try { $fileHash = Get-FileHash -InputStream $memory }
        finally { $memory.Dispose() }
        $textValue = [Text.UTF8Encoding]::new($false, $true).GetString($bytes, 0, $length)
        if ($textValue.StartsWith([char]0xFEFF)) { $textValue = $textValue.Substring(1) }
        return @{ text = $textValue; contentHash = $fileHash.Hash }
    } finally { $stream.Dispose() }
}

function Read-DocJsonFields([string]$Json, [string[]]$Keys) {
    $document = [System.Text.Json.JsonDocument]::Parse($Json)
    try {
        $fields = [System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        if ($document.RootElement.ValueKind -ne 'Object') { throw 'Expected a doc-dev JSON object' }
        foreach ($item in $document.RootElement.EnumerateObject()) {
            if ($item.Name -cnotin $Keys -or $fields.ContainsKey($item.Name)) {
                throw 'Unexpected or duplicate doc-dev JSON key'
            }
            $value = switch ($item.Value.ValueKind) {
                'String' { $item.Value.GetString() }
                'Number' { $item.Value.GetInt64() }
                default { throw 'Expected a doc-dev JSON string or integer' }
            }
            $fields.Add($item.Name, $value)
        }
        if ($fields.Count -ne $Keys.Count) { throw 'Missing doc-dev JSON key' }
        return $fields
    } finally { $document.Dispose() }
}

function Test-DocTimestamp($Value) {
    $parsed = [DateTimeOffset]::MinValue
    return ($Value -is [string] -and
        $Value -cmatch '\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|[+-]\d{2}:\d{2})\z' -and
        [DateTimeOffset]::TryParse($Value, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None, [ref]$parsed))
}

function Get-DocBinding([string]$Root, [string]$Thread) {
    Assert-DocId $Thread
    $path = Get-DocPath $Root ".doc-dev/sessions/$Thread.json"
    if (!(Test-Path -LiteralPath $path)) { return }
    $b = Read-DocJsonFields (Read-DocFile $path 4096).text @('schemaVersion', 'sessionId', 'taskId', 'status', 'taskDir', 'createdAt')
    if ($b.schemaVersion -isnot [long] -or $b.schemaVersion -ne 1 -or
        $b.sessionId -isnot [string] -or $b.sessionId -cne $Thread -or $b.taskId -isnot [string] -or
        $b.status -isnot [string] -or $b.status -cne 'active' -or
        $b.taskDir -isnot [string] -or $b.taskDir -cne "docs/tasks/$($b.taskId)" -or
        !(Test-DocTimestamp $b.createdAt)) { throw 'Invalid binding' }
    Assert-DocId $b.taskId
    return $b
}

function Read-DocState([string]$Path, [string]$Task) {
    Assert-DocId $Task
    $stateFile = Read-DocFile $Path 16384
    $content = $stateFile.text
    $result = [ordered]@{
        task = $Task; legacy = $false; status = $null; phase = $null; execution = $null
        revision = 0; updated = $null; contentHash = $stateFile.contentHash; text = $content
    }
    if ($content -cmatch '(?m)\A#[ \t]+[^\r\n]+\r?\n(?:[ \t]*\r?\n)*```json[ \t]*\r?\n(?<metadata>[\s\S]*?)^```[ \t]*(?:\r?\n|\z)') {
        $metadata = Read-DocJsonFields $Matches.metadata @('schema', 'task', 'status', 'phase', 'execution', 'revision', 'updated')
        if ($metadata.schema -isnot [long] -or $metadata.schema -ne 2) { throw 'Unsupported STATE schema' }
        if ($metadata.task -isnot [string] -or $metadata.task -cne $Task) { throw 'STATE task mismatch' }
        if ($metadata.status -isnot [string] -or $metadata.status -cnotin 'active','paused','blocked','completed' -or
            $metadata.phase -isnot [string] -or $metadata.phase -cnotin 'explore','plan','develop' -or
            $metadata.execution -isnot [string] -or $metadata.execution -cnotin 'undecided','continuous','staged' -or
            $metadata.revision -isnot [long] -or $metadata.revision -le 0 -or
            !(Test-DocTimestamp $metadata.updated)) { throw 'Invalid STATE metadata' }
        foreach ($key in 'status','phase','execution','revision','updated') { $result[$key] = $metadata[$key] }
    } else {
        $header = ($content -split '\r?\n', 13 | Select-Object -First 12) -join "`n"
        $statuses = [regex]::Matches($header, '(?im)^Status: (active|paused|blocked|completed)[ \t]*$')
        if ($statuses.Count -ne 1 -or $header.Substring(0, $statuses[0].Index) -match '(?m)^\s*(?:```|~~~|\{)') {
            throw 'Invalid STATE header'
        }
        $revisions = [regex]::Matches($header, '(?im)^Revision:.*$')
        [long]$legacyRevision = 0
        if ($revisions.Count -gt 1 -or ($revisions.Count -eq 1 -and
            ($revisions[0].Value -notmatch '^Revision: ([1-9][0-9]*)[ \t]*$' -or
                ![long]::TryParse($Matches[1], [ref]$legacyRevision)))) { throw 'Invalid legacy STATE revision' }
        $result.legacy = $true
        $result.status = $statuses[0].Groups[1].Value.ToLowerInvariant()
        $result.revision = $legacyRevision
    }
    return [pscustomobject]$result
}

function Assert-DocStateDocs([string]$Root, $State) {
    if (!$State.legacy -and $State.phase -ceq 'explore') { return }
    foreach ($name in 'SPEC','PLAN') {
        $path = Get-DocPath $Root "docs/tasks/$($State.task)/$name.md"
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or !(Get-Item -LiteralPath $path).Length) {
            throw "Missing or empty $name.md"
        }
    }
}

function Get-DocState([string]$Root, [string]$Task) {
    Assert-DocId $Task
    $directory = Get-DocPath $Root "docs/tasks/$Task"
    if ((Test-Path -LiteralPath $directory -PathType Container) -and
        (Get-Item -LiteralPath $directory).Name -cne $Task) { throw 'STATE task directory case mismatch' }
    $state = Read-DocState (Get-DocPath $Root "docs/tasks/$Task/STATE.md") $Task
    Assert-DocStateDocs $Root $state
    return $state
}

function Get-DocStatus([string]$Root, [string]$Task) {
    return (Get-DocState $Root $Task).status
}

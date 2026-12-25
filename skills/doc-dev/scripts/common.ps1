$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Test-DocId([string]$Value) {
    return ($Value -cmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,95}\z' -and
        $Value -notmatch '^(CON|NUL|AUX|PRN|COM\d|LPT\d)$')
}

function Assert-DocId([string]$Value) {
    if (!(Test-DocId $Value)) { throw 'Invalid doc-dev identifier' }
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

function Get-DocStateMetadataText([string]$Content) {
    $match = [regex]::Match($Content, '(?m)\A#[ \t]+[^\r\n]+\r?\n(?:[ \t]*\r?\n)*```json[ \t]*\r?\n(?<metadata>[\s\S]*?)^```[ \t]*(?:\r?\n|\z)')
    if ($match.Success) { return $match.Groups['metadata'].Value }
}

function Assert-DocStateFields($Metadata, [string]$TaskId) {
    if ($Metadata.task -isnot [string] -or $Metadata.task -cne $TaskId) { throw 'STATE task mismatch' }
    if ($Metadata.status -isnot [string] -or $Metadata.status -cnotin 'active','paused','blocked','completed' -or
        $Metadata.phase -isnot [string] -or $Metadata.phase -cnotin 'explore','plan','develop' -or
        $Metadata.revision -isnot [long] -or $Metadata.revision -le 0 -or
        !(Test-DocTimestamp $Metadata.updated)) { throw 'Invalid STATE metadata' }
}

function Test-DocLocalState([string]$Root, [string]$TaskId) {
    Assert-DocId $TaskId
    $path = Get-DocPath $Root ".doc-dev/tasks/$TaskId/STATE.md"
    if (!(Test-Path -LiteralPath $path)) { return $false }
    $file = Get-Item -LiteralPath $path -Force
    if ($file -isnot [IO.FileInfo] -or $file.Directory.Name -cne $TaskId) {
        throw "Invalid local STATE path '$path'."
    }
    $metadataText = Get-DocStateMetadataText (Read-DocFile $path 16384).text
    if ($null -eq $metadataText) { throw "Invalid STATE header in '$path'." }
    $metadata = Read-DocJsonFields $metadataText @('task', 'status', 'phase', 'revision', 'updated')
    Assert-DocStateFields $metadata $TaskId
    return $true
}

function Test-DocLocalRootEvidence([string]$Root, [string]$TaskId) {
    if ($TaskId) { return (Test-DocLocalState $Root $TaskId) }
    $tasks = Get-DocPath $Root '.doc-dev/tasks'
    if (!(Test-Path -LiteralPath $tasks)) { return $false }
    if (!(Test-Path -LiteralPath $tasks -PathType Container)) { throw "Expected a local tasks directory in '$Root'." }

    $thread = $env:CODEX_THREAD_ID
    if (Test-DocId $thread) {
        $bindingPath = Get-DocPath $Root ".doc-dev/sessions/$thread.json"
        if (Test-Path -LiteralPath $bindingPath) {
            $binding = Read-DocJsonFields (Read-DocFile $bindingPath 4096).text @('sessionId', 'taskId', 'createdAt')
            if ($binding.sessionId -isnot [string] -or $binding.sessionId -cne $thread -or
                $binding.taskId -isnot [string] -or !(Test-DocId $binding.taskId) -or
                !(Test-DocTimestamp $binding.createdAt) -or !(Test-DocLocalState $Root $binding.taskId)) {
                throw "Invalid local binding in '$Root'."
            }
            return $true
        }
    }
    $invalidRecord = $null
    foreach ($task in Get-ChildItem -LiteralPath $tasks -Directory -Force) {
        if (!(Test-DocId $task.Name)) { continue }
        try {
            if (Test-DocLocalState $Root $task.Name) { return $true }
        } catch {
            if (!$invalidRecord) { $invalidRecord = $_ }
        }
    }
    if ($invalidRecord) { throw $invalidRecord }
    return $false
}

function Find-DocLocalRoot([string]$Root, [string]$TaskId) {
    if ($TaskId) { Assert-DocId $TaskId }
    $candidate = Get-Item -LiteralPath $Root -Force
    if ($candidate -isnot [IO.DirectoryInfo]) { throw 'Expected a project directory.' }
    $found = $null
    # Keep discovery local to the starting directory and its eight nearest ancestors.
    for ($depth = 0; $candidate -and $depth -le 8; $depth++) {
        if ($candidate.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked project directory' }
        if (!$candidate.Parent -and $depth -gt 0) { break }
        if (Test-DocLocalRootEvidence $candidate.FullName $TaskId) {
            if ($found) { throw "Ambiguous local project roots '$found' and '$($candidate.FullName)'. Specify the project directory." }
            $found = $candidate.FullName
        }
        $candidate = $candidate.Parent
    }
    return $found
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
    $metadataText = Get-DocStateMetadataText $content
    if ($null -ne $metadataText) {
        $metadata = Read-DocJsonFields $metadataText @('schema', 'task', 'status', 'phase', 'execution', 'revision', 'updated')
        if ($metadata.schema -isnot [long] -or $metadata.schema -ne 2) { throw 'Unsupported STATE schema' }
        Assert-DocStateFields $metadata $Task
        if ($metadata.execution -isnot [string] -or $metadata.execution -cnotin 'undecided','continuous','staged') {
            throw 'Invalid STATE metadata'
        }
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

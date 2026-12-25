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

function Close-DocResource($Resource) {
    if ($null -eq $Resource) { return }
    try { $Resource.Dispose() }
    catch { [Console]::Error.WriteLine("doc-dev: resource release failed: $($_.Exception.Message)") }
}

function Remove-DocTempFile([string]$Path) {
    try { Remove-Item -LiteralPath $Path -ErrorAction Stop }
    catch { [Console]::Error.WriteLine("doc-dev: temporary file cleanup failed for $Path. $($_.Exception.Message)") }
}

# Return ownership only after the whole write, including flushing on close.
function Write-DocTempFile([string]$Path, [scriptblock]$Write) {
    $stream = [IO.File]::Open($Path, 'CreateNew', 'Write', 'None')
    try {
        & $Write $stream
        $stream.Dispose()
    } catch {
        Close-DocResource $stream
        Remove-DocTempFile $Path
        throw
    }
}

function Enter-DocTaskLock([string]$Root, [string]$Task, [switch]$ExistingOnly, [switch]$Retire) {
    Assert-DocId $Task
    $path = Get-DocPath $Root ".doc-dev/tasks/$Task/state.lock"
    $mode = if ($ExistingOnly) { 'Open' } else { 'OpenOrCreate' }
    # Only finish can unlink its own open lock. All opens require read/write access.
    $share = if ($Retire) { 'Delete' } else { 'None' }
    try { return [IO.File]::Open($path, $mode, 'ReadWrite', $share) }
    catch [IO.IOException] { throw "Cannot acquire the task STATE lock. Check other writers and retry. $($_.Exception.Message)" }
}

# Fence publication of a different task on the same thread during finish.
# Object lifetime alone reserves the name. No waiting, persistent file or owner thread.
function Enter-DocBindingPublication([string]$Root, [string]$Thread) {
    Assert-DocId $Thread
    $key = [Text.Encoding]::UTF8.GetBytes("$Root/$Thread".ToUpperInvariant())
    $name = 'doc-dev-bind-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($key))
    $created = $false
    $token = [Threading.Mutex]::new($false, $name, [ref]$created)
    if (!$created) {
        Close-DocResource $token
        throw 'Session publication in progress. Verify the binding and retry.'
    }
    return $token
}

function Remove-DocBinding([string]$Root, $Binding) {
    $current = Get-DocBinding $Root $Binding.sessionId
    if (!$current -or $current.taskId -cne $Binding.taskId -or $current.createdAt -cne $Binding.createdAt) {
        throw 'Session binding changed. Verify before unbinding.'
    }
    $path = Get-DocPath $Root ".doc-dev/sessions/$($Binding.sessionId).json"
    Remove-Item -LiteralPath $path -ErrorAction Stop
    if (Test-Path -LiteralPath $path) { throw 'Session was rebound during unbind.' }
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
        finally { Close-DocResource $memory }
        $textValue = [Text.UTF8Encoding]::new($false, $true).GetString($bytes, 0, $length)
        if ($textValue.StartsWith([char]0xFEFF)) { $textValue = $textValue.Substring(1) }
        return @{ text = $textValue; contentHash = $fileHash.Hash }
    } finally { Close-DocResource $stream }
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
    } finally { Close-DocResource $document }
}

function Test-DocTimestamp($Value) {
    $parsed = [DateTimeOffset]::MinValue
    return ($Value -is [string] -and
        $Value -cmatch '\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|[+-]\d{2}:\d{2})\z' -and
        [DateTimeOffset]::TryParse($Value, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None, [ref]$parsed))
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
    $null = Get-DocState $Root $TaskId
    return $true
}

function Test-DocLocalRootEvidence([string]$Root, [string]$TaskId, [string]$Thread) {
    if ($TaskId) { return (Test-DocLocalState $Root $TaskId) }
    $tasks = Get-DocPath $Root '.doc-dev/tasks'
    if (!(Test-Path -LiteralPath $tasks)) { return $false }
    if (!(Test-Path -LiteralPath $tasks -PathType Container)) { throw "Expected a local tasks directory in '$Root'." }

    if (Test-DocId $thread) {
        $binding = Get-DocBinding $Root $thread
        if ($binding) {
            if (!(Test-DocLocalState $Root $binding.taskId)) { throw "Binding target missing in '$Root'." }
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

function Find-DocLocalRoot([string]$Root, [string]$TaskId, [string]$Thread) {
    if ($TaskId) { Assert-DocId $TaskId }
    $candidate = Get-Item -LiteralPath $Root -Force
    if ($candidate -isnot [IO.DirectoryInfo]) { throw 'Expected a project directory.' }
    $found = $null
    # Keep discovery local to the starting directory and its eight nearest ancestors.
    for ($depth = 0; $candidate -and $depth -le 8; $depth++) {
        if ($candidate.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked project directory' }
        if (!$candidate.Parent -and $depth -gt 0) { break }
        if (Test-DocLocalRootEvidence -Root $candidate.FullName -TaskId $TaskId -Thread $Thread) {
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
    $b = Read-DocJsonFields (Read-DocFile $path 4096).text @('sessionId','taskId','createdAt')
    if ($b.sessionId -isnot [string] -or $b.sessionId -cne $Thread -or
        $b.taskId -isnot [string] -or !(Test-DocTimestamp $b.createdAt)) { throw 'Invalid binding' }
    Assert-DocId $b.taskId
    return $b
}

function Read-DocState([string]$Path, [string]$Task) {
    Assert-DocId $Task
    $file = Read-DocFile $Path 16384
    # Consume exactly the header and one optional separator line. Leave the body verbatim.
    $header = [regex]::Match($file.text, '(?m)\A#[ \t]+(?<title>[^\r\n]+)\r?\n(?:[ \t]*\r?\n)*```json[ \t]*\r?\n(?<metadata>[\s\S]*?)^```[ \t]*(?:\r?\n(?:\r?\n)?|\z)')
    if (!$header.Success -or !$header.Groups['title'].Value.Trim()) { throw 'Invalid STATE header' }
    $fields = Read-DocJsonFields $header.Groups['metadata'].Value @('task','status','phase','revision','updated')
    Assert-DocStateFields $fields $Task
    return [pscustomobject][ordered]@{
        task = $Task; status = $fields.status; phase = $fields.phase; revision = $fields.revision
        updated = $fields.updated; contentHash = $file.contentHash
        title = $header.Groups['title'].Value.Trim(); body = $file.text.Substring($header.Length)
    }
}

function Get-DocState([string]$Root, [string]$Task) {
    Assert-DocId $Task
    $path = Get-DocPath $Root ".doc-dev/tasks/$Task/STATE.md"
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing local STATE for '$Task'." }
    $file = Get-Item -LiteralPath $path -Force
    if ($file.Directory.Name -cne $Task) { throw 'STATE task directory case mismatch' }
    return Read-DocState $path $Task
}

function Get-DocStatus([string]$Root, [string]$Task) {
    return (Get-DocState $Root $Task).status
}

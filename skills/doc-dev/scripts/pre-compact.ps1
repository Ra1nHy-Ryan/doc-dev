. "$PSScriptRoot/hook-common.ps1"

$eventData = Read-DocHookEvent 'PreCompact'
if (!$eventData -or $eventData['trigger'] -isnot [string] -or $eventData.trigger -cnotin 'manual','auto') { return }

try {
    $root = Get-DocHookRoot $eventData.cwd
    $thread = $eventData.session_id
    $binding = Get-DocBinding $root $thread
    if (!$binding) { return }
    $state = Get-DocState $root $binding.taskId
    Remove-DocHookClaim (Take-DocHookSnapshot $root $thread)
    if ($state.status -cne 'active') { return }

    $record = [ordered]@{
        cwd = $root
        thread = $thread
        task = $binding.taskId
        trigger = $eventData.trigger
        revision = $state.revision
        stateHash = $state.contentHash
        head = Get-DocHookHead $root
        files = Get-DocHookWatches $root $state.body
    }
    $path = Get-DocPath $root ".doc-dev/runtime/$thread.json"
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    $temp = "$path.$([guid]::NewGuid()).tmp"
    $bytes = [Text.Encoding]::UTF8.GetBytes(($record | ConvertTo-Json -Depth 5 -Compress))
    if ($bytes.Length -gt 8192) { throw 'Oversized runtime record' }
    $stream = [IO.File]::Open($temp, 'CreateNew', 'Write', 'None')
    try {
        try { $stream.Write($bytes, 0, $bytes.Length) }
        finally { $stream.Dispose() }
        # A concurrent event may already have published a newer checkpoint.
        [IO.File]::Move($temp, $path)
    } finally {
        if ([IO.File]::Exists($temp)) { Remove-Item -LiteralPath $temp -ErrorAction Continue }
    }
} catch {
    [Console]::Error.WriteLine('doc-dev: could not record the pre-compaction checkpoint.')
}

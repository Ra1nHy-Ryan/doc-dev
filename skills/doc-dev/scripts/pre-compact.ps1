. "$PSScriptRoot/hook-common.ps1"

$eventData = Read-DocHookEvent 'PreCompact'
if (!$eventData -or $eventData.trigger -cnotin 'manual','auto') { return }

try {
    $root = $eventData.cwd
    $thread = $eventData.session_id
    $binding = Get-DocBinding $root $thread
    if (!$binding) { return }
    $state = Get-DocState $root $binding.taskId
    if ($state.legacy -or $state.status -cne 'active') { return }

    $record = [ordered]@{
        schema = 1
        cwd = $root
        thread = $thread
        task = $binding.taskId
        trigger = $eventData.trigger
        revision = $state.revision
        stateHash = $state.contentHash
        head = Get-DocHookHead $root
        files = Get-DocHookWatches $root $state.text
    }
    $path = Get-DocPath $root ".doc-dev/runtime/$thread.json"
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    $temp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($temp, ($record | ConvertTo-Json -Depth 5 -Compress))
        [IO.File]::Move($temp, $path, $true)
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp }
    }
} catch {
    [Console]::Error.WriteLine('doc-dev: could not record the pre-compaction checkpoint.')
}

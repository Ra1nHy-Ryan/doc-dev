. "$PSScriptRoot/hook-common.ps1"

$eventData = Read-DocHookEvent 'PreCompact'
if (!$eventData -or $eventData['trigger'] -isnot [string] -or $eventData.trigger -cnotin 'manual','auto') { return }

$guard = $stream = $null
$ownedTemp = $null
try {
    $root = Get-DocHookRoot -Cwd $eventData.cwd -Thread $eventData.session_id
    $thread = $eventData.session_id
    $binding = Get-DocBinding $root $thread
    if (!$binding) { return }
    $guard = Enter-DocTaskLock $root $binding.taskId -ExistingOnly
    $current = Get-DocBinding $root $thread
    if (!$current -or $current.taskId -cne $binding.taskId -or $current.createdAt -cne $binding.createdAt) { return }
    $state = Get-DocState $root $binding.taskId
    Remove-DocHookClaim (Receive-DocHookSnapshot $root $thread)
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
    $ownedTemp = $temp
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Dispose()
    $stream = $null
    # A concurrent event may already have published a newer checkpoint.
    [IO.File]::Move($temp, $path)
    $ownedTemp = $null
} catch {
    [Console]::Error.WriteLine("doc-dev: could not record the pre-compaction checkpoint. $($_.Exception.Message)")
} finally {
    if ($stream) { Close-DocResource $stream }
    if ($ownedTemp) {
        try { Remove-Item -LiteralPath $ownedTemp -ErrorAction Stop }
        catch { [Console]::Error.WriteLine("doc-dev: could not delete the pre-compaction temporary file. $($_.Exception.Message)") }
    }
    if ($guard) { Close-DocResource $guard }
}

param(
    [Parameter(Mandatory,Position=0)][ValidateSet('bind','status','unbind')][string]$Action,
    [string]$TaskId
)
. "$PSScriptRoot/common.ps1"
$root = (Get-Location).ProviderPath
$thread = $env:CODEX_THREAD_ID
if (!$thread) { throw 'No CODEX_THREAD_ID. Use manual recovery.' }
$b = Get-DocBinding $root $thread
$path = Get-DocPath $root ".doc-dev/sessions/$thread.json"
if ($Action -eq 'status') {
    if (!$b) { 'unbound'; return }
    $state = Get-DocState $root $b.taskId
    [ordered]@{
        sessionId = $b.sessionId
        taskId = $b.taskId
        createdAt = $b.createdAt
        status = $state.status
        phase = $state.phase
        revision = $state.revision
    } | ConvertTo-Json -Compress
    return
}
Assert-DocId $TaskId
if ($b -and $b.taskId -cne $TaskId) { throw 'Another task is bound. Checkpoint and unbind it first.' }
if ($Action -eq 'unbind' -and !$b) { 'unbound'; return }
$guard = Enter-DocTaskLock $root $TaskId -ExistingOnly
try {
    if ($Action -eq 'unbind') {
        Remove-DocBinding $root $b
        'unbound'
        return
    }
    if ((Get-DocStatus $root $TaskId) -ne 'active') { throw 'Set STATE.md to active before binding.' }
    $current = Get-DocBinding $root $thread
    if ($current -and $current.taskId -cne $TaskId) { throw 'Session was rebound.' }
    if (!$current) {
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $path))
        $data = [ordered]@{sessionId=$thread;taskId=$TaskId;createdAt=[DateTimeOffset]::Now.ToString('o')}
        $tmp = "$path.$([guid]::NewGuid()).tmp"
        $owned = $false
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes(($data | ConvertTo-Json))
            Write-DocTempFile $tmp { param($file) $file.Write($bytes, 0, $bytes.Length) }
            $owned = $true
            $publication = Enter-DocBindingPublication $root $thread
            try {
                [IO.File]::Move($tmp,$path)
                $owned = $false
            } finally { Close-DocResource $publication }
        } finally {
            if ($owned) { Remove-DocTempFile $tmp }
        }
    }
    "bound $TaskId"
} finally { Close-DocResource $guard }

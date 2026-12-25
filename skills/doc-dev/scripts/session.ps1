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
if ($Action -eq 'unbind') {
    if ($b) { Remove-Item -LiteralPath $path }
    'unbound'
    return
}
if ((Get-DocStatus $root $TaskId) -ne 'active') { throw 'Set STATE.md to active before binding.' }
if (!$b) {
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    $data = [ordered]@{sessionId=$thread;taskId=$TaskId;createdAt=[DateTimeOffset]::Now.ToString('o')}
    $tmp = "$path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($data | ConvertTo-Json))
        [IO.File]::Move($tmp,$path)
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp }
    }
}
"bound $TaskId"

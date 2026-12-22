$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Assert-DocId([string]$Value) {
    if ($Value -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,95}\z' -or
        $Value -match '^(CON|NUL|AUX|PRN|COM\d|LPT\d)$') { throw 'Invalid doc-dev identifier' }
}

function Get-DocPath([string]$Root, [string]$Relative) {
    $path = $Root
    foreach ($segment in $Relative.Split('/')) {
        $path = Join-Path $path $segment
        if ((Test-Path -LiteralPath $path) -and
            ((Get-Item -Force -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Linked doc-dev path'
        }
    }
    return $path
}

function Get-DocBinding([string]$Root, [string]$Thread) {
    Assert-DocId $Thread
    $path = Get-DocPath $Root ".doc-dev/sessions/$Thread.json"
    if (!(Test-Path -LiteralPath $path)) { return }
    if ((Get-Item -LiteralPath $path).Length -gt 4096) { throw 'Oversized binding' }
    $b = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json -AsHashtable
    if ($b -isnot [System.Collections.IDictionary] -or $b.schemaVersion -ne 1 -or
        $b.sessionId -cne $Thread -or $b.taskId -isnot [string] -or
        $b.status -cne 'active' -or $b.taskDir -cne "docs/tasks/$($b.taskId)") { throw 'Invalid binding' }
    Assert-DocId $b.taskId
    return $b
}

function Get-DocStatus([string]$Root, [string]$Task) {
    Assert-DocId $Task
    foreach ($name in 'PLAN','SPEC','STATE') {
        $file = Get-DocPath $Root "docs/tasks/$Task/$name.md"
        if (!(Test-Path -LiteralPath $file -PathType Leaf) -or !(Get-Item -LiteralPath $file).Length) {
            throw "Missing or empty $name.md"
        }
    }
    $header = (Get-Content -LiteralPath $file -TotalCount 12) -join "`n"
    if ($header -notmatch '(?m)^Status: (active|paused|completed|blocked)[ \t]*$') { throw 'Invalid STATE status' }
    return $Matches[1].ToLowerInvariant()
}

# Inspect the effective Codex configuration. Never call a trust or write API.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = (Get-Location).ProviderPath
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$dir = [IO.Path]::GetFullPath((Join-Path $codexHome 'skills/doc-dev'))
$report = [ordered]@{
    cwd=$root; pwsh=$PSVersionTable.PSVersion.ToString(); git=[bool](Get-Command git -ErrorAction SilentlyContinue)
    session='unknown'; skill='unknown'; hooks=@(); issues=@()
}
if (!$report.git) { $report.issues += 'Git is unavailable' }
if ($env:CODEX_THREAD_ID) {
    try { $report.session = & "$PSScriptRoot/session.ps1" status }
    catch { $report.issues += "Session check: $($_.Exception.Message)" }
} else { $report.session = 'manual recovery (no thread ID)' }

function Send-Request($method,$params,$id) {
    $request = @{method=$method;params=$params}
    if ($id) { $request.id=$id }
    $proc.StandardInput.WriteLine(($request | ConvertTo-Json -Compress -Depth 8))
}
function Read-Reply($id) {
    while ($true) {
        $left = 20000 - [int]$clock.ElapsedMilliseconds
        if ($left -le 0) { throw "Timeout checking Codex ($id)" }
        $line = $proc.StandardOutput.ReadLineAsync().WaitAsync([timespan]::FromMilliseconds($left)).GetAwaiter().GetResult()
        if (!$line) { throw 'Codex app-server stopped. Check access to the Codex state database.' }
        $reply = $line | ConvertFrom-Json -AsHashtable
        if ($reply.id -ne $id) { continue }
        if ($reply.error) { throw $reply.error.message }
        return $reply.result
    }
}
$proc = [Diagnostics.Process]::new()
try {
    $info = $proc.StartInfo
    $info.FileName = (Get-Command codex.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $info.Arguments = 'app-server --listen stdio://'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WorkingDirectory = $root
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $info.StandardInputEncoding = [Text.UTF8Encoding]::new($false)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $started = $proc.Start()
    $stderr = $proc.StandardError.ReadToEndAsync()
    Send-Request initialize @{clientInfo=@{name='doc_dev_check';version='0.2'}} 1
    $null = Read-Reply 1
    Send-Request initialized @{} $null
    Send-Request 'skills/list' @{cwds=@($root)} 2
    $skills = Read-Reply 2
    Send-Request 'hooks/list' @{cwds=@($root)} 3
    $hooks = Read-Reply 3
    foreach ($row in @($skills.data) + @($hooks.data)) {
        foreach ($err in $row.errors) {
            if (($err | ConvertTo-Json -Compress) -match 'doc-dev|hooks\.json') { $report.issues += 'Codex reported a skill or hook loading error' }
        }
    }
    $found = @($skills.data.skills | Where-Object name -eq 'doc-dev')
    $report.skill = @($found | Select-Object path,enabled)
    if ($found.Count -ne 1 -or !$found[0].enabled -or $found[0].path -ne (Join-Path $dir 'SKILL.md')) {
        $report.issues += 'Expected one enabled doc-dev in the user skill directory'
    }
    $registered = @($hooks.data.hooks | Where-Object { $_.command -match '[/\\]doc-dev[/\\]' })
    if ($registered.Count -ne 2) { $report.issues += "Expected two doc-dev handlers, found $($registered.Count)" }
    foreach ($spec in @(
        @('sessionStart','restore-context.ps1','^(compact|resume)$'),
        @('preCompact','pre-compact.ps1','^(auto|manual)$')
    )) {
        $event,$file,$pattern = $spec
        $path = (Join-Path $dir "scripts/$file").Replace('\','/')
        $command = 'pwsh -NoLogo -NoProfile -NonInteractive -File "' + $path + '"'
        $items = @($registered | Where-Object eventName -eq $event)
        $report.hooks += @($items | Select-Object eventName, enabled, trustStatus, matcher, command)
        if ($items.Count -ne 1) { $report.issues += "$event missing or duplicated"; continue }
        $item = $items[0]
        if (!$item.enabled -or $item.matcher -cne $pattern -or $item.command -cne $command -or
            $item.async -or $item.timeoutSec -ne 10 -or !(Test-Path -LiteralPath $path -PathType Leaf) -or
            ($event -eq 'sessionStart' -and $item.additionalContextLimit -ne 1200)) {
            $report.issues += "$event disabled or unexpected configuration"
        }
        if ($item.trustStatus -notin 'trusted','managed') { $report.issues += "$event requires user review" }
    }
} catch { $report.issues += $_.Exception.Message }
finally {
    if ($started -and !$proc.HasExited) {
        $proc.StandardInput.Close()
        if (!$proc.WaitForExit(1500)) { $proc.Kill() }
    }
    $proc.Dispose()
}
$report | ConvertTo-Json -Depth 6
if ($report.issues.Count) { exit 1 }

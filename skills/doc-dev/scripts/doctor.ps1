# Inspect the effective Codex configuration. Never call a trust or write API.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/doctor-hooks.ps1"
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
$proc = [Diagnostics.Process]::new()
$started = $false
$requestFailed = $false
$stderr = $null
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
    # Identifies this diagnostics client independently of the Skill release.
    Send-Request initialize @{clientInfo=@{name='doc_dev_check';version='0.2'}} 1
    $null = Read-DocDoctorReply $proc.StandardOutput $clock 1
    Send-Request initialized @{} $null
    Send-Request 'skills/list' @{cwds=@($root)} 2
    $skills = Read-DocDoctorReply $proc.StandardOutput $clock 2
    Send-Request 'hooks/list' @{cwds=@($root)} 3
    $hooks = Read-DocDoctorReply $proc.StandardOutput $clock 3
    $skillRows = @(Get-DocDoctorListRow $skills 'skills')
    $hookRows = @(Get-DocDoctorListRow $hooks 'hooks')
    foreach ($row in $skillRows + $hookRows) {
        foreach ($err in $row['errors']) {
            if (($err | ConvertTo-Json -Compress) -match 'doc-dev|hooks\.json') { $report.issues += 'Codex reported a skill or hook loading error' }
        }
    }
    $found = @(foreach ($row in $skillRows) { $row['skills'] | Where-Object { $_['name'] -eq 'doc-dev' } })
    $report.skill = @($found | Select-Object path,enabled)
    if ($found.Count -ne 1 -or !$found[0]['enabled'] -or $found[0]['path'] -ne (Join-Path $dir 'SKILL.md')) {
        $report.issues += 'Expected one enabled doc-dev in the user skill directory'
    }
    $registered = @(foreach ($row in $hookRows) { $row['hooks'] | Where-Object { $_['command'] -match '[/\\]doc-dev[/\\]' } })
    $specs = @(Get-DocDoctorHookRules $dir)
    if ($registered.Count -ne $specs.Count) {
        $report.issues += "Expected $($specs.Count) doc-dev handlers, found $($registered.Count)"
    }
    foreach ($spec in $specs) {
        $hookEventName = $spec.eventName
        $items = @($registered | Where-Object { $_['eventName'] -eq $hookEventName })
        $report.hooks += @($items | Select-Object eventName, enabled, trustStatus, matcher, command)
        if ($items.Count -ne 1) { $report.issues += "$hookEventName missing or duplicated"; continue }
        $item = $items[0]
        if (!$item['enabled'] -or $item['matcher'] -cne $spec.matcher -or $item['command'] -cne $spec.command -or
            [bool]$item['async'] -ne $spec.async -or $item['timeoutSec'] -ne $spec.timeoutSec -or
            !(Test-Path -LiteralPath $spec.scriptPath -PathType Leaf) -or
            ($null -ne $spec.additionalContextLimit -and $item['additionalContextLimit'] -ne $spec.additionalContextLimit)) {
            $report.issues += "$hookEventName disabled or unexpected configuration"
        }
        if ($item['trustStatus'] -notin 'trusted','managed') { $report.issues += "$hookEventName requires user review" }
    }
} catch {
    $requestFailed = $true
    $report.issues += $_.Exception.Message
} finally {
    $report.issues += @(Close-DocDoctorProcess $proc $started)
    if ($requestFailed) { $report.issues += @(Get-DocDoctorStderrSummary $stderr) }
}
$report | ConvertTo-Json -Depth 6
if ($report.issues.Count) { exit 1 }

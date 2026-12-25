function Get-DocDoctorHookRules([string]$SkillDirectory) {
    foreach ($rule in @(
        @{eventName='SessionStart'; script='restore-context.ps1'; matcher='^(compact|resume)$'; additionalContextLimit=1200},
        @{eventName='PreCompact'; script='pre-compact.ps1'; matcher='^(auto|manual)$'; additionalContextLimit=$null}
    )) {
        $path = (Join-Path $SkillDirectory "scripts/$($rule.script)").Replace('\','/')
        [pscustomobject]@{
            eventName = $rule.eventName
            scriptPath = $path
            command = 'pwsh -NoLogo -NoProfile -NonInteractive -File "' + $path + '"'
            matcher = $rule.matcher
            timeoutSec = 10
            async = $false
            additionalContextLimit = $rule.additionalContextLimit
        }
    }
}

function Read-DocDoctorReply([IO.TextReader]$Output, [Diagnostics.Stopwatch]$Clock, [int]$Id) {
    while ($true) {
        $left = 20000 - [int]$Clock.ElapsedMilliseconds
        if ($left -le 0) { throw "Timeout checking Codex ($Id)" }
        $line = $Output.ReadLineAsync().WaitAsync([timespan]::FromMilliseconds($left)).GetAwaiter().GetResult()
        if ($null -eq $line) { throw 'Codex app-server stopped. Check access to the Codex state database.' }
        try { $reply = ConvertFrom-Json -InputObject $line -AsHashtable -NoEnumerate }
        catch { throw 'Invalid JSON from Codex app-server.' }
        if ($reply -isnot [Collections.IDictionary]) { throw 'Expected a Codex app-server response object.' }
        if (!$reply.Contains('id')) {
            if ($reply['method'] -is [string] -and $reply['method']) { continue }
            throw 'Codex app-server response is missing an id.'
        }
        if ($reply['id'] -ne $Id) { continue }
        if ($null -ne $reply['error']) {
            $failure = $reply['error']
            if ($failure -isnot [Collections.IDictionary] -or $failure['message'] -isnot [string] -or !$failure['message']) {
                throw "Codex app-server response ($Id) is missing an error message."
            }
            throw $failure['message']
        }
        if (!$reply.Contains('result')) { throw "Codex app-server response ($Id) is missing a result." }
        return $reply['result']
    }
}

function Get-DocDoctorListRow($Result, [string]$Field) {
    if ($Result -isnot [Collections.IDictionary] -or $Result['data'] -isnot [array] -or !$Result['data'].Count) {
        throw "Codex $Field listing is missing project data."
    }
    foreach ($row in $Result['data']) {
        if ($row -isnot [Collections.IDictionary] -or $row[$Field] -isnot [array]) {
            throw "Codex $Field listing is missing the entries for a project."
        }
        foreach ($item in $row[$Field]) {
            if ($item -isnot [Collections.IDictionary]) { throw "Invalid entry in Codex $Field listing." }
        }
        $row
    }
}

function Get-DocDoctorStderrSummary([Threading.Tasks.Task[string]]$ReadTask) {
    if ($null -eq $ReadTask -or !$ReadTask.IsCompletedSuccessfully) { return }
    $diagnostic = $ReadTask.GetAwaiter().GetResult()
    # Only return fixed descriptions. Raw process output may contain private data.
    if ($diagnostic -match '\b(database is locked|SQLITE_BUSY|SQLITE_LOCKED)\b') {
        return 'Codex app-server stderr indicates a database lock.'
    }
    if ($diagnostic -match '\b(unable to open database file|SQLITE_CANTOPEN)\b') {
        return 'Codex app-server stderr indicates that a database could not be opened.'
    }
    if ($diagnostic -match '\b(permission denied|access is denied|access denied)\b') {
        return 'Codex app-server stderr indicates an access denial.'
    }
}

function Close-DocDoctorProcess($Process, [bool]$Started) {
    try {
        if ($Started -and !$Process.HasExited) {
            try { $Process.StandardInput.Close() }
            catch { "Codex cleanup, closing input: $($_.Exception.Message)" }
            if (!$Process.WaitForExit(1500)) {
                # HasExited can change while we move from waiting to termination.
                try { $Process.Kill($true) }
                catch { if (!$Process.HasExited) { throw } }
                if (!$Process.WaitForExit(1500)) { throw 'Codex app-server did not stop.' }
            }
        }
    } catch { "Codex cleanup, stopping app-server: $($_.Exception.Message)" }
    finally {
        try { $Process.Dispose() }
        catch { "Codex cleanup, releasing app-server: $($_.Exception.Message)" }
    }
}

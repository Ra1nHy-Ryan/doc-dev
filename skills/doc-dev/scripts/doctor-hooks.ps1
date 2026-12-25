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

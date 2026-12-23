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

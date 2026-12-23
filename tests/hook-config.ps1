param([string]$ConfigPath = "$PSScriptRoot/../config/hooks.example.json")

$ErrorActionPreference = 'Stop'
$skill = (Resolve-Path -LiteralPath "$PSScriptRoot/../skills/doc-dev").ProviderPath
. "$skill/scripts/doctor-hooks.ps1"

# The installer substitutes the Codex home before reading the template.
$fixtureHome = Join-Path ([IO.Path]::GetTempPath()) 'doc-dev hook fixture'
$expected = @(Get-DocDoctorHookRules (Join-Path $fixtureHome 'skills/doc-dev'))
$config = (Get-Content -Raw -LiteralPath $ConfigPath).Replace('YOUR_CODEX_HOME', $fixtureHome.Replace('\','/')) |
    ConvertFrom-Json -AsHashtable
$hooks = $config.hooks
if ($hooks -isnot [System.Collections.IDictionary] -or
    @(Compare-Object $expected.eventName @($hooks.Keys) -CaseSensitive).Count) {
    throw 'Published Hook events differ from doctor expectations.'
}

foreach ($spec in $expected) {
    $eventName = $spec.eventName
    $groups = $hooks[$eventName]
    if ($groups.Count -ne 1 -or $groups[0].hooks.Count -ne 1) {
        throw "Expected exactly one published handler for $eventName."
    }
    $group = $groups[0]
    $handler = $group.hooks[0]
    $fields = @{
        type = 'command'
        command = $spec.command
        matcher = $spec.matcher
        timeout = $spec.timeoutSec
        async = $spec.async
        additionalContextLimit = $spec.additionalContextLimit
    }
    $actual = @{
        type = $handler.type
        command = $handler.command
        matcher = $group.matcher
        timeout = $handler.timeout
        async = [bool]$handler.async
        additionalContextLimit = $handler.additionalContextLimit
    }
    foreach ($field in $fields.Keys) {
        if ($fields[$field] -cne $actual[$field]) {
            throw "Published $eventName $field differs from doctor expectations."
        }
    }
    $scriptName = Split-Path -Leaf $spec.scriptPath
    if (!(Test-Path -LiteralPath (Join-Path $skill "scripts/$scriptName") -PathType Leaf)) {
        throw "Published $eventName script '$scriptName' is missing from the skill."
    }
}
'PASS release Hook configuration matches doctor expectations'

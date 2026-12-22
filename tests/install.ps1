param([string]$Revision='HEAD')
$ErrorActionPreference = 'Stop'
$install = "$PSScriptRoot/../tools/install.ps1"
$testHome = [IO.Directory]::CreateTempSubdirectory('doc-dev-deploy-').FullName
$live = Join-Path $testHome 'skills/doc-dev'
$hooks = Join-Path $testHome 'hooks.json'
$other = '{"hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"type":"command","command":"echo unrelated"}]}]}}'
$originalHome = $env:CODEX_HOME
try {
    [IO.File]::WriteAllText($hooks,$other)
    $base = & $install -CodexHome $testHome -Revision v0.1 | ConvertFrom-Json
    if ($base.files -ne 14) { throw 'Unexpected baseline' }
    $null = & $install -CodexHome $testHome -FromRevision v0.1 -Revision $Revision -CheckOnly
    if (Test-Path -LiteralPath "$live/README.md") { throw 'Dry run wrote files' }
    [IO.File]::WriteAllText("$live/local.txt",'unmanaged')
    $candidate = & $install -CodexHome $testHome -FromRevision v0.1 -Revision $Revision | ConvertFrom-Json
    $registered = (Get-Content -LiteralPath $hooks -Raw | ConvertFrom-Json).hooks
    if ($registered.PreCompact.Count -ne 1 -or $registered.SessionStart.Count -ne 2 -or
        !(Test-Path -LiteralPath "$live/README.md")) { throw 'Incomplete installation' }
    $env:CODEX_HOME = $testHome
    $report = pwsh -NoProfile -File "$live/scripts/doctor.ps1" | ConvertFrom-Json
    if ($report.hooks.Count -ne 2 -or $report.issues.Count -ne 2 -or
        @($report.issues | Where-Object { $_ -notmatch 'requires user review' }).Count) {
        throw "Unexpected isolated diagnosis $($report | ConvertTo-Json -Depth 4)"
    }
    $readme = Join-Path $live 'README.md'
    $original = [IO.File]::ReadAllBytes($readme)
    [IO.File]::AppendAllText($readme,'local edit')
    $caught = $false
    try { $null = & $install -CodexHome $testHome -FromRevision $Revision -Revision v0.1 }
    catch { if ($_.Exception.Message -notmatch 'Local edit') { throw }; $caught=$true }
    if (!$caught) { throw 'Lost user changes' }
    [IO.File]::WriteAllBytes($readme,$original)
    $null = & $install -CodexHome $testHome -FromRevision $Revision -Revision v0.1
    $registered = (Get-Content -LiteralPath $hooks -Raw | ConvertFrom-Json).hooks
    if ($registered.PreCompact -or $registered.SessionStart.Count -ne 2 -or
        $registered.SessionStart[0].hooks[0].command -ne 'echo unrelated' -or
        (Test-Path -LiteralPath "$live/scripts/pre-compact.ps1") -or
        (Get-Content -LiteralPath "$live/local.txt" -Raw) -cne 'unmanaged' -or
        @(Get-ChildItem -LiteralPath $live -Recurse -File).Count -ne 15) { throw 'Rollback failed' }
    "PASS V0.1 -> $($candidate.files) files -> V0.1, unrelated rules and local edits protected, fresh trust detected"
} finally {
    $env:CODEX_HOME = $originalHome
    $resolved = (Resolve-Path -LiteralPath $testHome).ProviderPath
    if ($resolved -eq $testHome -and (Split-Path -Parent $resolved) -eq [IO.Path]::GetTempPath().TrimEnd('\','/') -and
        (Split-Path -Leaf $resolved) -like 'doc-dev-deploy-*') {
        Remove-Item -Recurse -Force -LiteralPath $resolved
    }
}

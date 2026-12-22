param([string]$Revision='HEAD')
$ErrorActionPreference = 'Stop'
$install = "$PSScriptRoot/../tools/install.ps1"
$testHome = [IO.Directory]::CreateTempSubdirectory('doc-dev-deploy-').FullName
$live = Join-Path $testHome 'skills/doc-dev'
$hooks = Join-Path $testHome 'hooks.json'
$other = '{"hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"type":"command","command":"echo unrelated"}]}]}}'
$originalHome = $env:CODEX_HOME

function Assert-TwoHookInstall {
    $registered = (Get-Content -LiteralPath $hooks -Raw | ConvertFrom-Json).hooks
    if ($registered.PreCompact.Count -ne 1 -or $registered.PreCompact[0].hooks.Count -ne 1 -or
        $registered.SessionStart.Count -ne 2 -or $registered.SessionStart[0].hooks.Count -ne 1 -or
        $registered.SessionStart[0].hooks[0].command -ne 'echo unrelated' -or
        $registered.SessionStart[1].hooks.Count -ne 1 -or
        $registered.SessionStart[1].hooks[0].command -notmatch '/doc-dev/scripts/restore-context\.ps1"' -or
        $registered.PreCompact[0].hooks[0].command -notmatch '/doc-dev/scripts/pre-compact\.ps1"' -or
        !(Test-Path -LiteralPath "$live/README.md")) {
        throw 'Incomplete or duplicated installation'
    }
}

function Assert-Doctor {
    $report = pwsh -NoProfile -File "$live/scripts/doctor.ps1" | ConvertFrom-Json
    if ($report.hooks.Count -ne 2 -or $report.issues.Count -ne 2 -or
        @($report.issues | Where-Object { $_ -notmatch 'requires user review' }).Count) {
        throw "Unexpected isolated diagnosis $($report | ConvertTo-Json -Depth 4)"
    }
}

function Get-InstalledFileHashes {
    Get-ChildItem -LiteralPath $live -Recurse -File |
        Sort-Object FullName |
        ForEach-Object {
            $relativePath = [IO.Path]::GetRelativePath($live, $_.FullName)
            "$relativePath $((Get-FileHash -LiteralPath $_.FullName).Hash)"
        }
}

try {
    [IO.File]::WriteAllText($hooks,$other)
    $base = & $install -CodexHome $testHome -Revision v0.1 | ConvertFrom-Json
    if ($base.files -ne 14) { throw 'Unexpected baseline' }
    $null = & $install -CodexHome $testHome -FromRevision v0.1 -Revision $Revision -CheckOnly
    if (Test-Path -LiteralPath "$live/README.md") { throw 'Dry run wrote files' }
    [IO.File]::WriteAllText("$live/local.txt",'unmanaged')
    $candidate = & $install -CodexHome $testHome -FromRevision v0.1 -Revision $Revision | ConvertFrom-Json
    Assert-TwoHookInstall
    $env:CODEX_HOME = $testHome
    Assert-Doctor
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

    $null = & $install -CodexHome $testHome -FromRevision v0.1 -Revision v0.2
    Assert-TwoHookInstall
    $baselineHashes = @(Get-InstalledFileHashes)
    $baselineHooksHash = (Get-FileHash -LiteralPath $hooks).Hash

    $null = & $install -CodexHome $testHome -FromRevision v0.2 -Revision $Revision -CheckOnly
    if ((Compare-Object $baselineHashes @(Get-InstalledFileHashes)) -or
        (Get-FileHash -LiteralPath $hooks).Hash -cne $baselineHooksHash) {
        throw 'V0.2 upgrade dry run changed the installed files or hook configuration'
    }

    $null = & $install -CodexHome $testHome -FromRevision v0.2 -Revision $Revision
    Assert-TwoHookInstall
    $installed = & $install -CodexHome $testHome -Revision $Revision -CheckOnly | ConvertFrom-Json
    if ($installed.changes -ne 0) { throw 'V0.2 upgrade did not install all candidate files' }

    $null = & $install -CodexHome $testHome -FromRevision $Revision -Revision v0.2
    Assert-TwoHookInstall
    if ((Compare-Object $baselineHashes @(Get-InstalledFileHashes)) -or
        (Get-FileHash -LiteralPath $hooks).Hash -cne $baselineHooksHash) {
        throw 'V0.2 rollback did not restore the original files and hook configuration'
    }
    Assert-Doctor
    "PASS V0.2 -> $Revision -> V0.2, file and hook hashes restored, diagnostics runnable"
} finally {
    $env:CODEX_HOME = $originalHome
    $resolved = (Resolve-Path -LiteralPath $testHome).ProviderPath
    if ($resolved -eq $testHome -and (Split-Path -Parent $resolved) -eq [IO.Path]::GetTempPath().TrimEnd('\','/') -and
        (Split-Path -Leaf $resolved) -like 'doc-dev-deploy-*') {
        Remove-Item -Recurse -Force -LiteralPath $resolved
    }
}

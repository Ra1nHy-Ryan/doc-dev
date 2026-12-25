# Test-only. Keep the original ErrorRecord and let cleanup-only failures fail the test.
function Invoke-TestCleanup {
    param([string]$FixturePath, [bool]$TestFailed, [scriptblock]$Cleanup)
    try { & $Cleanup }
    catch {
        if (!$TestFailed) { throw }
        try { [Console]::Error.WriteLine("Additional cleanup failure. Check '$FixturePath'. $($_.Exception.Message)") }
        catch { return } # A closed diagnostic stream must not mask the test failure.
    }
}

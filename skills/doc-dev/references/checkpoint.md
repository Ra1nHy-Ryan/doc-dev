# Saving a checkpoint

Reconcile changed requirements and evidence first. Save at significant changes and work boundaries where an interruption would cause substantial rework or lose an effective constraint. Save before yielding for review, pausing or switching tasks. Combine nearby updates within the same authorized work unit. Preserve stop points and record the intended action, any operation already started and where to verify its outcome before repeating it.

Confirm the project directory, task ID and current session binding. If the session is bound to another task, reconcile that binding before saving. Use the complete Markdown body for the intended task. The helper generates the heading, metadata and local file. For a new task, pass `-ExpectedRevision 0`, explicit status and phase, and optionally a title. For example, with `$body` prepared in the same PowerShell 7 process, run the following command.

```powershell
& "$scripts/state.ps1" save -TaskId $id -Status active -Phase explore -ExpectedRevision 0 -Title $title -Body $body
```

For an update, read and reconcile the latest checkpoint. Include still-effective constraints, review conditions and Watch lines because the body is replaced as a whole.

```powershell
$before = & "$scripts/state.ps1" read -TaskId $id | ConvertFrom-Json
# Prepare $body from $before.body and current evidence, then save.
& "$scripts/state.ps1" save -TaskId $id -Body $body -ExpectedRevision $before.revision -ExpectedContentHash $before.contentHash
```

Omit status and phase to inherit their current values. Supply changes explicitly through `-Status` and `-Phase`. The title is retained on update. Check the returned task, status, phase, revision, timestamp and content hash. A `no-changes` result preserves the revision and timestamp. After conflict or write failure, reread the target and reconcile before retrying. Keep the binding if the checkpoint cannot be verified.

## Deliberate pause

Respect a stop request immediately and limit further actions to the authorized pause work. Check the last verified commit if Git is available, current files, staged and unstaged changes, pending processes and necessary untracked or ignored hand-written drafts. Record local prerequisites and how to rebuild disposable outputs.

1. If a Git worktree exists and unfinished files need protection, select reviewed paths that belong to this task. Exclude credentials, private files, unrelated edits, runtime files and disposable outputs. Skip the snapshot if there are no paths to protect.
2. Save and check the snapshot using its returned ID. It captures the working files, so report any staged-only differences separately. Limits are 128 paths, 8 MiB per source file and 16 MiB total payload. Record the snapshot path and gaps. If Git is unavailable or a snapshot fails, preserve originals and explain the protection gap. A confirmed non-Git project uses a checkpoint alone, with a clear report that project files were left in place without a backup.
3. Save `paused` with the existing phase, remaining work, evidence, effective gates, blockers and the first step to check. Read back the checkpoint and verify status, phase, revision and content hash. When bound, confirm the binding names this task, run `& "$scripts/session.ps1" unbind -TaskId $id` and verify unbound status. If saving or verification fails, retain the binding and report the gap. If unbinding fails, report the verified checkpoint and reconcile the binding before any switch. Without a thread ID, skip session operations.
4. Report the task ID, project directory, any snapshot and remaining gaps. Give the explicit resume command.

Creating a snapshot requires a valid active, blocked or paused task. For work without a checkpoint, first establish one within the authorized scope. If that is not possible, report the gap. Checking an existing snapshot is read-only and does not require STATE.

Example snapshot commands in a verified Git worktree.

```powershell
$snapshot = & "$scripts/snapshot.ps1" save -TaskId $id -Path @('src/import.ts','drafts/error-report.md') | ConvertFrom-Json
& "$scripts/snapshot.ps1" check -TaskId $id -SnapshotId $snapshot.snapshotId
```

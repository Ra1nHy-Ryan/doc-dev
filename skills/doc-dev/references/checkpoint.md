# Saving a checkpoint

Reconcile changed requirements and evidence first. Save at significant changes and work boundaries where an interruption would cause substantial rework or lose an effective constraint. Preserve stop points and record where to verify costly operations before repeating them.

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

Respect a stop request immediately. Check the last verified commit, working tree, pending processes and any necessary untracked or ignored hand-written drafts. Include local prerequisites and how to rebuild disposable outputs. A clean Git diff can miss important work.

Select only reviewed non-sensitive files. For example:

```powershell
& "$scripts/snapshot.ps1" save -TaskId $id -Path @('src/import.ts','build/error-report-draft.ts')
& "$scripts/snapshot.ps1" check -TaskId $id -SnapshotId $snapshotId
```

Use the returned snapshot ID. The helper requires a Git worktree and accepts up to 128 paths, 8 MiB per source, 16 MiB total payload per snapshot. It captures working files, so check staged-only differences separately. Check completeness and document the location, gaps and first action. Skip an empty snapshot. Never sweep private data, keys, unrelated changes or large build artifacts into it. If protection fails, leave originals intact, disclose the gap and honor the stop. Save paused with the original phase. After successful save run `& "$scripts/session.ps1" unbind -TaskId $id` and confirm status. If saving failed, report that the handoff is incomplete.

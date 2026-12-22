# Saving a checkpoint

Reconcile changed requirements and evidence first. Keep only the latest snapshot in STATE. Include current work, constraints, open issues and a concrete first action. Mention where to check unfinished tests. Optional lines like `- Watch: build/test.log` identify project-relative files for PreCompact. Include no sensitive paths. Checkpoint after significant progress or failures without waiting for a context warning.

Use an unused candidate path in the local ignored .doc-dev directory or a private temporary directory. Never edit the target in place. Write UTF-8. Use [the format](documentation.md). Set revision to the last read revision plus one and use the current time. For example, in PowerShell 7 with the absolute scripts directory, selected task ID and candidate file:

```powershell
$before = & "$scripts/state.ps1" read -TaskId $id | ConvertFrom-Json
# Prepare $candidate from the reviewed state, then save.
& "$scripts/state.ps1" save -TaskId $id -CandidatePath $candidate -ExpectedRevision $before.revision -ExpectedContentHash $before.contentHash
```

For a new task skip read and pass only `-ExpectedRevision 0` with the candidate and task. Review the returned state. On conflict reread, reconcile and rebuild. Remove just your candidate when done. For old-format tasks follow [recovery](recovery.md).

## Deliberate pause

Respect a stop request immediately. Check the last verified commit, working tree, pending processes and any necessary untracked or ignored hand-written drafts. Include local prerequisites and how to rebuild disposable outputs. A clean Git diff can miss important work.

Select only reviewed non-sensitive files. For example:

```powershell
& "$scripts/snapshot.ps1" save -TaskId $id -Path @('src/editor.ts','build/draft.ts')
& "$scripts/snapshot.ps1" check -TaskId $id -SnapshotId $snapshotId
```

Use the returned snapshot ID. The helper requires a Git worktree and accepts up to 128 paths, 8 MiB per source, 16 MiB total payload per snapshot. It captures working files, so check staged-only differences separately. Check completeness and document the location, gaps and first action. Skip an empty snapshot. Never sweep private data, keys, unrelated changes or large build artifacts into it. If protection fails, leave originals intact, disclose the gap and honor the stop. Save paused with the original phase. After successful save run `& "$scripts/session.ps1" unbind -TaskId $id` and confirm status. If saving failed, report that the handoff is incomplete.

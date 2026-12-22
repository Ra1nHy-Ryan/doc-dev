# Development and Git

Run `& "$scripts/git.ps1" probe`. Reuse any enclosing worktree, including an existing project's conventions. For a confirmed independent new project without a repository run `& "$scripts/git.ps1" ensure` automatically. Keep the project-local /.doc-dev/ ignored before writing local records. Check with git check-ignore. Never initialize in an uncertain parent directory. Report an unavailable Git or incomplete identity without inventing credentials.

Reconcile the latest spec and stop point before each milestone. Implement the smallest coherent deliverable, update related checks and [verify](verification.md). Record changed assumptions and failures promptly. Resolve failing prerequisites before dependent work.

For a new project, commit once after a milestone passes or once on completion for an undivided task. Honor project rules and user overrides. Save the verified checkpoint first. Inspect the actual diff and history, distinguish already committed work, and explicitly list only reviewed files. For example:

```powershell
& "$scripts/git.ps1" commit -Message 'Handle empty input' -Path @('src/count.ts','tests/count.ts','docs/tasks/count/STATE.md')
```

Use a PowerShell array, including related docs and tests as appropriate. Separate mixed edits or leave them untouched and report the issue. Never reset user changes, replace their index, commit secrets or push by default. Verify the resulting commit and remaining changes. Continuous delivery advances after checks pass. Staged delivery stops for the agreed review. A newer pause request wins.

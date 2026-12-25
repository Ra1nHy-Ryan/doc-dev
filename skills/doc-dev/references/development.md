# Development, verification and delivery

## Repository setup

1. From the initial cwd run `& "$scripts/git.ps1" probe | ConvertFrom-Json`. Pass `-ProjectRoot <directory>` for a user-designated management directory. Use the returned `projectRoot` for task operations. The separate `root` is the enclosing Git worktree, possibly null. By default use its top level. Outside Git, look for valid local task evidence in the current directory and up to eight parents, then fall back to the initial cwd. Resolve ambiguity with the user. Changing cwd, working on a subdirectory or later creating a parent repository never moves a task or extends edit authority.
2. Reuse any enclosing worktree. A failed probe is not evidence that Git is absent. Only after confirming no repository and a clear boundary, use `& "$scripts/git.ps1" ensure -ProjectRoot $projectRoot` for a requested Git operation requiring initialization or a confirmed independent new project needing version control. Honor prohibitions, skip ensure for ordinary existing projects or exploration. The optional `-NoInit` rejects initialization. Never infer permission to stage, commit, push or add remotes from initialization.
3. Before an authorized start or explicit takeover run `& "$scripts/git.ps1" prepare -ProjectRoot $projectRoot` at the confirmed directory. When locating or resuming an existing local task, add `-TaskId $id` to probe and prepare to require a matching local STATE before configuration changes. Snapshot save and delivery commit repeat the exclusion check themselves. Run them from the management directory with project-relative paths. No extra exclusion check on queries, ordinary checkpoints or Hooks. Non-Git preparation writes nothing. In Git these four operations may append a precise missing rule to local info/exclude, which linked worktrees can share. If configuration writes are prohibited, use only read-only checks and stop before an operation that would require a change. Never untrack existing data or change shared rules automatically. On conflict or failure, stop affected writes and report the gap. External changes between checks can expose local data.
4. Before editing inspect staged, unstaged, deleted, renamed and untracked paths using `git --no-optional-locks status --short --untracked-files=all`, both working and cached diffs, and relevant file contents. Preserve existing work. Record affected paths, change types and authorization in the checkpoint when needed. Reread external changes before continuing. Outside Git inspect existing files directly.

## Milestone work

Reconcile the latest spec and stop point before each milestone. Implement the smallest coherent deliverable, update related checks and [verify](#verification). Record changed assumptions and failures promptly. Resolve failing prerequisites before dependent work. Follow the [agreed delivery cadence](workflow.md) and the latest user instructions after each milestone.

## Verification

Choose evidence proportional to risk. Match each current acceptance outcome to actual checks and record the result in PLAN or VERIFICATION. Include the build, environment or reproduction steps when they affect interpretation. Distinguish a reviewed design, a test with fictional input and validation with real project data.

When requirements change, retain historical evidence and recheck affected behavior. Keep failures and untested conditions visible. For example, a test using a sample book catalog can verify that duplicate ISBNs are skipped. Keep validation on other CSV formats open if the samples did not cover them. Avoid repeating side effects to regenerate evidence.

## Delivery commits

For a new project, commit once after a milestone passes or once on completion for an undivided task. Honor project rules and user overrides. Save the verified checkpoint first. Inspect the actual diff and history, distinguish already committed work, and explicitly list only reviewed files. For example:

```powershell
& "$scripts/git.ps1" commit -Message 'Skip duplicate ISBNs' -Path @('src/import.ts','tests/import.ts')
```

Use a PowerShell array, including related docs and tests as appropriate. Review whole files against the original evidence. Do not submit paths with existing staged changes or include mixed user edits without explicit authorization. If the rest cannot stand alone, defer delivery. Never reset user changes, replace their index, commit secrets or push by default. Verify the resulting commit and remaining changes.

## Finish

Compare the agreed requirements and latest user instructions with the verification evidence. For a task with only STATE, check the agreed outcome there. If an acceptance condition is still open, keep the task active or blocked and record the next action. Respect any explicit pause. See [verification](#verification).

1. After acceptance, update existing shared material with lasting conclusions where needed and authorized. Include any shared changes that belong in delivery in the reviewed file list. A task with only STATE can keep the evidence there. If a final commit is required and still unverified, [save a checkpoint](checkpoint.md) with the evidence, intended scope and pending commit. Keep the task active, or blocked if an impediment remains. When no commit is required, proceed to the completion save.
2. Check Git history, the intended files and any recorded commit SHA before committing or retrying. A previous attempt may have committed even if its result was lost. If the intended delivery, including shared conclusions due in it, is already present in history and the files match, reuse that commit. Otherwise follow [delivery commits](#delivery-commits) for the authorized remaining scope. After committing, verify the result and remaining diff to confirm that all intended changes are included. If required delivery is missing or cannot be verified, save the gap and next action as active or blocked, keep the binding and report the failure. Obtain authorization before any additional commit outside the agreed delivery.
3. After confirming acceptance and any required delivery, save `completed` in the current phase with the evidence and delivery commit SHA when applicable. Record this completion in local STATE without changing shared documents solely to repeat the outcome or add the commit SHA. Read back STATE and verify status, task, phase, revision, hash and evidence against the intended save. If saving or verification fails, retain the binding and reconcile the actual delivery and checkpoint before retrying. Keep STATE excluded from delivery.
4. Confirm there is no other writer. From the original management directory, run the following step automatically with the verified readback. Use it for both Git and non-Git tasks. Never run it for an intermediate milestone.

```powershell
$result = & "$scripts/finish.ps1" -TaskId $id -ExpectedRevision $verified.revision -ExpectedContentHash $verified.contentHash | ConvertFrom-Json
$result.removed
$result.retained
```

The helper checks the same completed revision under the task lock, unbinds the current thread if applicable, verifies runtime ownership and evaluates each snapshot. It preserves unique drafts, uncertain material and recovery evidence. After a final ownership and content check it removes STATE, its lock and the empty task directory. Check the report and any stderr diagnostics. Report delivery evidence, removed data and all retained paths with reasons. Shared documents stay in place.

If interrupted, verify delivery and current files again. For the same verified completed checkpoint retry only the finish step. Resolve competing bindings, changed files or locks first. Leave uncertain data intact. A cleanup failure does not revoke completion. A missing STATE alone proves neither success nor failure. Never recreate a task, repeat a commit or delete leftovers based solely on its absence.

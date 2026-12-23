# Development, verification and delivery

## Repository setup

Run `& "$scripts/git.ps1" probe`. Reuse any enclosing worktree, including an existing project's conventions. For a confirmed independent new project without a repository run `& "$scripts/git.ps1" ensure` automatically. Keep the project-local /.doc-dev/ ignored before writing local records. Check with git check-ignore. Never initialize in an uncertain parent directory. Report an unavailable Git or incomplete identity without inventing credentials.

## Milestone work

Reconcile the latest spec and stop point before each milestone. Implement the smallest coherent deliverable, update related checks and [verify](#verification). Record changed assumptions and failures promptly. Resolve failing prerequisites before dependent work. Follow the [agreed delivery cadence](workflow.md) and the latest user instructions after each milestone.

## Verification

Choose evidence proportional to risk. Match each current acceptance outcome to actual checks and record the result in PLAN or VERIFICATION. Include the build, environment or reproduction steps when they affect interpretation. Distinguish a reviewed design, a test with fictional input and validation with real project data.

When requirements change, retain historical evidence and recheck affected behavior. Keep failures and untested conditions visible. For example, a test using a sample book catalog can verify that duplicate ISBNs are skipped. Keep validation on other CSV formats open if the samples did not cover them. Avoid repeating side effects to regenerate evidence.

## Delivery commits

For a new project, commit once after a milestone passes or once on completion for an undivided task. Honor project rules and user overrides. Save the verified checkpoint first. Inspect the actual diff and history, distinguish already committed work, and explicitly list only reviewed files. For example:

```powershell
& "$scripts/git.ps1" commit -Message 'Skip duplicate ISBNs' -Path @('src/import.ts','tests/import.ts','docs/tasks/shelf-import/STATE.md')
```

Use a PowerShell array, including related docs and tests as appropriate. Separate mixed edits or leave them untouched and report the issue. Never reset user changes, replace their index, commit secrets or push by default. Verify the resulting commit and remaining changes.

## Finish

Compare the current SPEC and newer user instructions with the [verification evidence](#verification). For exploration alone, check the agreed outcome in STATE. If an acceptance condition is still open, keep the task active or blocked and record the next action. Respect any explicit pause.

1. If the agreed delivery requires a final commit that has yet to be verified, [save a checkpoint](checkpoint.md) with the acceptance evidence, intended delivery scope and pending commit. Keep the task active, or blocked if an impediment remains. If the agreed outcome needs no commit, proceed to the completion save.
2. Check Git history, the intended files and any recorded commit SHA before committing or retrying. A previous attempt may have committed even if its result was lost. If the required delivery is already present in history and the intended changes match, reuse that commit. Otherwise follow [delivery commits](#delivery-commits) for the remaining scope, then verify the result. If required delivery cannot be verified, save the concrete gap and next action as active or blocked, keep the existing binding and report the failure.
3. After acceptance and required delivery are confirmed, save `completed` with the evidence and delivery commit SHA when applicable. If the save fails, keep the binding, reread the checkpoint and verify the existing delivery before retrying the save. A completion save after the delivery commit can leave an updated STATE in the working tree. Report that difference and follow the project's explicit instructions for committing it. Completion alone does not call for a second commit.
4. Once the completed checkpoint is verified, preserve the documents in place, run `& "$scripts/session.ps1" unbind -TaskId $id` when bound and confirm status. Report the result, evidence, remaining limitations and task location. If a retry finds the task already completed, verify the existing result and finish any pending unbind without repeating delivery.

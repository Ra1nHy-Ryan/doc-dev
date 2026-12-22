---
name: doc-dev
description: Explicit document-driven development with durable specifications, checkpoints and post-compaction recovery. Use for $doc-dev start, resume, status, checkpoint, pause or finish, or when recovering a bound doc-dev task.
---

# doc-dev · V0.1

Interpret the action after `$doc-dev` as a workflow request. Preserve the user's language and current scope. Run the helper from the original session cwd, using the absolute path to this skill's scripts/session.ps1. Never substitute another thread's ID.

- **start** — Read [workflow](references/workflow.md) and [documentation](references/documentation.md). Create the task docs, bind this thread, then carry out the request.
- **resume <id>** — Read [recovery](references/recovery.md). Reconcile the named task even without chat history. Reactivate a paused task and bind after checking scope. Leave completed tasks closed unless explicitly reopened.
- **status** — Report binding, current work, evidence, blockers and next action without changing files.
- **checkpoint** — Follow [checkpoint](references/checkpoint.md), verify the saved revision and report it.
- **pause** — Save a paused checkpoint, then unbind this thread.
- **finish** — Follow [completion](references/completion.md). Close only after verification.

On a doc-dev recovery notification follow [recovery](references/recovery.md) before implementation. During development use [checkpoint](references/checkpoint.md) throughout. Recheck the spec at each phase boundary. Do not wait for a compaction warning.

## Helper

```powershell
pwsh -NoProfile -File <skill>/scripts/session.ps1 status
pwsh -NoProfile -File <skill>/scripts/session.ps1 bind -TaskId <id>
pwsh -NoProfile -File <skill>/scripts/session.ps1 unbind -TaskId <id>
```

A binding is local to one cwd and thread. Use status before switching. Save and unbind the previous task first. Missing CODEX_THREAD_ID or a failed bind means manual recovery only. Report it and keep the documents usable. Do not assume the global hook is trusted from a successful bind.

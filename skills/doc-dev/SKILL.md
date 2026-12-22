---
name: doc-dev
description: Use for explicit $doc-dev start, status, checkpoint, pause, resume, phase, doctor or finish requests and recovery of an already bound doc-dev task. Develop from lightweight task documents across turns and sessions.
---

# doc-dev · V0.2

Treat the text after `$doc-dev` as a chat request. Keep the user's language, scope and latest stopping point. Use the original session cwd as project root. Run the PowerShell 7 helpers by absolute path from there. Below, `$scripts` means this installed Skill's scripts directory. Never invent a thread ID. If binding is unavailable, report manual recovery and keep the documents usable.

- **start <goal>** — [Start and select a phase](references/workflow.md), [write the documents](references/documentation.md), save a checkpoint and bind. Carry out only the requested work.
- **status** — Read `& "$scripts/session.ps1" status`, check the relevant evidence and report current work, blockers and next action. No writes or takeover.
- **checkpoint** — [Save and verify](references/checkpoint.md) without pausing. Also checkpoint significant decisions, scope changes, verification results, blockers and handoffs during ordinary work.
- **pause** — [Protect unfinished work](references/checkpoint.md), save paused status and unbind. Report the task ID, gaps and resume command.
- **resume <id>** — [Reconcile and take over](references/recovery.md). Use the named task even without chat history.
- **phase explore|plan|develop|auto** — Apply [phase selection](references/workflow.md) independently of lifecycle. Preserve pauses and blockers.
- **doctor** — Run `pwsh -NoProfile -File "$scripts/doctor.ps1"` and report binding, prerequisites, loaded paths, duplicates, enabled and trust state per event. Read-only. Distinguish missing access from missing installation. Never grant trust.
- **finish** — [Recheck acceptance and archive](references/completion.md). Leave gaps explicit.

On a recovery notification read [recovery](references/recovery.md). In development follow [development](references/development.md). Apply guidance to the task's scale. The [Chinese quick guide](README.md) is for users who want examples.

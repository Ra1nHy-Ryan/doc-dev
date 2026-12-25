---
name: doc-dev
description: Use for explicit $doc-dev start, list, status, checkpoint, pause, resume, phase, doctor or finish requests and recovery of an already bound doc-dev task. Develop from lightweight task documents across turns and sessions.
---

# doc-dev

Treat the text after `$doc-dev` as a chat request. Keep the user's language, scope and latest stopping point. Resolve the [project directory](references/development.md#repository-setup) from the original session cwd before task operations. Run the PowerShell 7 helpers by absolute path from that directory. Below, `$scripts` means this installed Skill's scripts directory. Never invent a thread ID. If binding is unavailable, report manual recovery and keep the documents usable.

- **start <goal>** — [Select a phase](references/workflow.md), [reuse or add documents as needed](references/documentation.md), save a checkpoint and bind. Carry out only the requested work.
- **list** — Run `& "$scripts/state.ps1" list` from the resolved project directory. Review `tasks` and `issues`, show unfinished tasks first and report damaged entries separately. The list covers local checkpoints. Querying leaves files, configuration and bindings intact.
- **status** — Read `& "$scripts/session.ps1" status`, check the relevant evidence and report current work, blockers and next action. Without a thread ID, use the project's local list and read a known task by ID. Keep the operation read-only.
- **checkpoint** — [Save and verify](references/checkpoint.md) without pausing. Also checkpoint significant decisions, scope changes, verification results, blockers and handoffs during ordinary work.
- **pause** — [Protect unfinished work](references/checkpoint.md#deliberate-pause), verify the paused checkpoint and unbind if bound. Report the task ID, gaps and resume command.
- **resume <id>** — [Reconcile and take over](references/recovery.md#explicit-takeover). Use the named task even without chat history. After an upgrade, [check older material](references/recovery.md#shared-material-and-older-records) before creating a missing local checkpoint.
- **phase explore|plan|develop|auto** — Apply [phase selection](references/workflow.md) independently of lifecycle. Preserve pauses and blockers.
- **doctor** — Run `pwsh -NoProfile -File "$scripts/doctor.ps1"` when permitted and report binding, prerequisites, loaded paths, duplicates, enabled and trust state per event. The script does not edit project files, Git state, installation files or trust settings. Starting Codex app-server can update its local data. If all writes are forbidden, skip the script and inspect only authorized files. Report actual load, enablement and trust as unverified if static inspection cannot establish them. Distinguish missing access from missing installation. Never grant trust.
- **finish** — [Verify acceptance, confirm delivery and finalize local task data](references/development.md#finish). Run the finish helper only after verified completion. Report retained paths and reasons.

On a recovery notification, reread this entry and then [recovery](references/recovery.md) before resuming work. Resolve the guides and scripts relative to this installed Skill. Select only the guidance relevant to the current phase and action. For development use [development](references/development.md).

For an intentional change of task, follow the [switch procedure](references/workflow.md#switch-tasks). Keep the existing task, phase and binding during brief questions or temporary read-only work. Honor the latest write scope, including permissions limited to named documents.

Before writing any task document, read [documentation](references/documentation.md). For every STATE creation or update, follow [checkpoint](references/checkpoint.md) and use `scripts/state.ps1 save`. If validation fails, reconcile and retry through the helper. Never edit STATE in place.

The [Chinese quick guide](README.md) is for users who want examples.

# Starting and steering a task

Check project instructions, existing tasks and `& "$scripts/session.ps1" status`. Save and unbind the previous task before an intentional switch. One writer per task. Choose an unused ASCII slug (1–96 letters, digits, hyphens or underscores, starting alphanumeric, no Windows device names). Work under `docs/tasks/<id>/` at the original cwd. Resolve uncertain project boundaries before initializing Git. Follow [development](development.md) for repository setup.

Default to automatic selection. Compare ideas in explore, organize requirements and milestones in plan, implement and verify in develop. A clear fix can start in develop. Discussion alone doesn't authorize implementation. Reconsider the phase when intent changes. With an explicit phase pin, note the user's choice in the STATE body and honor it across handoffs until changed or cleared with **phase auto**. Clear that note on auto and infer the phase again. Leave lifecycle and delivery cadence independent. If unbound, identify the task first. A phase change never reactivates paused, blocked or completed work.

Use [documentation](documentation.md), then save via [checkpoint](checkpoint.md). Bind an active task with `& "$scripts/session.ps1" bind -TaskId $id`. Verify status and tell the user the ID. Proceed within the current request. When switching from exploration to planning or development, add SPEC and PLAN before saving the phase.

Choose continuous delivery when the task can proceed through verified steps, staged when user trials or reviews gate further work. Respect any newer stop request. A trial gate can be an active waiting point. Use paused for a deliberate handoff and blocked for a concrete impediment. Record how to unblock.

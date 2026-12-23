# doc-dev

[简体中文](README.md) · **English**

**Pick up where you left off in a new Codex session.**

doc-dev is a Codex skill you invoke explicitly. It saves agreed requirements, verification results, and next steps in your project. When you resume, Codex checks those notes against Git history, the working tree, and your latest instructions to see what’s already done and where to continue.

The [user guide](skills/doc-dev/README.md), [workflow](docs/WORKFLOW.md), and [test instructions](tests/README.md) are in Chinese. The project uses the [MIT License](LICENSE).

## Try it across two sessions

Open Codex in your project root. Send these messages one at a time, reviewing each reply before continuing.

```text
$doc-dev start I want to import books into Paper Shelf, an offline catalog. Let's discuss import options first. Don't write any code yet.

Let's use CSV. Make a plan, implement a preview of the column mapping, then stop so I can try it.

$doc-dev pause
```

The next day, open a new session in the same directory. Replace `shelf-import` with the task ID Codex gave you.

```text
$doc-dev resume shelf-import Check the previous verification results. Tell me only the next step and keep the task paused.
```

When you’re ready, send `$doc-dev resume shelf-import` with your feedback. If you forget the ID, ask Codex to list the tasks under `docs/tasks/`. The [quick reference](skills/doc-dev/README.md#八个操作速查) covers all eight operations.

## Install

Tested on **Windows with PowerShell 7.7, Git, and Codex CLI 0.179.0**. The installer requires PowerShell 7.5 or later. Run Codex once to create its home directory. The installer uses `CODEX_HOME` if set and defaults to `~/.codex`.

Clone the repository in PowerShell and preview the changes. The installer reads files from Git tags, which require Git objects missing from GitHub’s source ZIP.

```powershell
git clone https://github.com/Ra1nHy-Ryan/doc-dev.git
Set-Location doc-dev
pwsh -NoProfile -File tools/install.ps1 -Revision v0.2.2 -CheckOnly
```

Check the destination before installing. If you already have V0.1, V0.2, or V0.2.1, use the [upgrade commands](#upgrade-or-roll-back) below.

```powershell
pwsh -NoProfile -File tools/install.ps1 -Revision v0.2.2
```

The installer copies the [skill](skills/doc-dev/) to `skills/doc-dev/` under your Codex home directory and merges the [hook rules](config/hooks.example.json) into `hooks.json`. Review both commands in Codex and trust only scripts you’ve checked. Open a new session and send `$doc-dev doctor`. Verify that exactly one copy of the skill is loaded and both hooks are enabled and trusted.

| Event | Script | What it does |
|---|---|---|
| PreCompact | [pre-compact.ps1](skills/doc-dev/scripts/pre-compact.ps1) | Before automatic or manual compaction, records the active task’s checkpoint revision, Git baseline, and indications of changes to selected files. |
| SessionStart | [restore-context.ps1](skills/doc-dev/scripts/restore-context.ps1) | After compaction or when resuming the original thread, supplies validated task context and prompts Codex to reread the installed skill and recovery instructions. |

## What stays in your project

- **Discussion** starts with just `docs/tasks/<id>/STATE.md`. Planning and development add SPEC and PLAN. Decisions and verification results get separate files as needed.
- **Delivery** for a new standalone project includes initializing a local Git repository and committing verified milestones. Existing projects follow their own conventions. By default, doc-dev doesn’t push commits.
- **Pausing** can save patches for uncommitted changes and copies of necessary files. Session bindings, compaction data, and snapshots stay in the local `.doc-dev/` directory. Keep it out of Git. On resume, Codex compares changes first to protect later edits.

Checkpoint contents may enter the model’s context. Keep secrets, personal data, and sensitive logs out of checkpoints. Pause snapshots cover only selected local files. Keep independent backups.

## Upgrade or roll back

Run these commands on the `main` branch of your clone. For an existing clone, run `git pull --ff-only --tags` first to fetch release tags. Append `-CheckOnly` to preview any operation.

| Operation | Command |
|---|---|
| Upgrade from V0.2.1 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2.1 -Revision v0.2.2` |
| Upgrade from V0.2 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2 -Revision v0.2.2` |
| Upgrade from V0.1 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.1 -Revision v0.2.2` |
| Roll back from V0.2.2 to V0.2.1 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2.2 -Revision v0.2.1` |
| Roll back from V0.2.2 to V0.2 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2.2 -Revision v0.2` |
| Roll back from V0.2.2 to V0.1 | `pwsh -NoProfile -File tools/install.ps1 -FromRevision v0.2.2 -Revision v0.1` |

The installer checks files against the version manifest and preserves unrelated files and rules. Review any unrecognized local changes before proceeding. Recheck hooks after switching versions. V0.1 keeps only SessionStart. To check it, run `git show v0.1:tests/probe.mjs | node --input-type=module`.

Older tasks are upgraded as needed when you explicitly resume them and save a new checkpoint. Rolling back the installation leaves project data unchanged. V0.1 can’t read newer JSON checkpoints, so use V0.2 to resume upgraded tasks.

## Verification and design

The [test guide](tests/README.md) explains how to check that recovery instructions reach the model and how to verify its first action manually. For example, a checkpoint might say tests are still running while a newer log shows failures. Codex should investigate those failures before committing or starting another run.

**[V0.2.2](docs/releases/v0.2.2.md)** clarifies how to retry a failed delivery. Codex checks Git history before retrying and verifies delivery before marking the task complete and unbinding the session. The completion record may remain local to the working tree. Existing V0.2 tasks need no conversion.

[Design decisions](docs/tasks/002-doc-dev-v02/DECISIONS.md) · [Specification](docs/tasks/002-doc-dev-v02/SPEC.md) · [Acceptance results](docs/tasks/002-doc-dev-v02/PLAN.md) · [V0.1 archive](docs/tasks/001-doc-dev-v01/PLAN.md)

## Contributors

- **[Ra1nHy-Ryan](https://github.com/Ra1nHy-Ryan)** created and maintains the project, defined its use cases, made workflow and release decisions, and tested and accepted the results in real projects.
- **[Codex](https://github.com/codex) (OpenAI)** assisted with design, PowerShell implementation, regression testing, documentation, and field test reviews.

See the [full contribution credits](CONTRIBUTORS.md).

Released under the [MIT License](LICENSE).

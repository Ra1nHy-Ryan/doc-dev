# doc-dev

[简体中文](README.md) · **English**

**Pick up where you left off in a new Codex session.**

doc-dev is a Codex skill you invoke explicitly. It saves a local checkpoint in your project and updates shared requirements, plans, and acceptance records as needed. When you resume, Codex checks the workspace, Git history, and your latest instructions to verify what’s done and where to continue.

[V0.2.2](docs/releases/v0.2.2.md) is the current stable release. The workflow examples here describe the unreleased V0.3 candidate. See the [V0.3 implementation plan](docs/tasks/003-doc-dev-v03/PLAN.md) for acceptance progress.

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

When you’re ready, send `$doc-dev resume shelf-import` with your feedback. If you forget the ID, use `$doc-dev list` in V0.3 to see local tasks. See the [quick reference](skills/doc-dev/README.md#操作速查) for other commands.

## Install the stable release

Tested on **Windows with PowerShell 7.7, Git, and Codex CLI 0.179.0**. The installer requires PowerShell 7.5 or later. Run Codex once to create its home directory. The installer uses `CODEX_HOME` if set and defaults to `~/.codex`.

Clone the repository in PowerShell and preview the changes. The installer reads files from committed Git revisions. GitHub’s source ZIP lacks the required objects.

```powershell
git clone https://github.com/Ra1nHy-Ryan/doc-dev.git
Set-Location doc-dev
pwsh -NoProfile -File tools/install.ps1 -Revision v0.2.2 -CheckOnly
```

Check the destination before installing. If you already have V0.1, V0.2, or V0.2.1, use the [upgrade commands](#upgrade-or-roll-back-the-stable-release) below.

```powershell
pwsh -NoProfile -File tools/install.ps1 -Revision v0.2.2
```

The installer copies the skill to `skills/doc-dev/` under your Codex home directory and merges the rules for that release into `hooks.json`. Review the rules and scripts in Codex before trusting them. Open a new session and send `$doc-dev doctor`. Verify that exactly one copy of the skill is loaded and both hooks are enabled and trusted.

## What changes in the V0.3 candidate

| Event | Script | What it does |
|---|---|---|
| PreCompact | [pre-compact.ps1](skills/doc-dev/scripts/pre-compact.ps1) | Writes a compact record before compaction for a bound active task at the default project root. |
| SessionStart | [restore-context.ps1](skills/doc-dev/scripts/restore-context.ps1) | After compaction of an active task, attempts to consume the record once and reports observable differences. Ordinary resume leaves the record pending. If the record is unavailable, check current STATE and actual files. |

- **Records.** The local checkpoint lives at `.doc-dev/tasks/<id>/STATE.md`. Simple tasks can use that file alone. For shared work, reuse existing documents and add a SPEC, PLAN, or acceptance notes as needed.
- **Read-only requests.** These protect project files, shared documents, Git state, and Git configuration. Enabled hooks can still maintain their local compaction records independently. Disable the relevant hooks if the task requires zero writes.
- **Git.** Reuse the existing worktree. Initialize Git only when no repository exists and version control is clearly needed. Check the exclusion for `.doc-dev/` at task start, explicit takeover, before a pause snapshot, and before Git delivery. Ordinary checkpoints and hooks skip repeat checks. Follow project conventions for commits and obtain separate authorization before pushing.
- **Pause and finish.** Git projects can save patches or copies of selected files when pausing. In non-Git projects, pause saves a checkpoint. Check for later changes during takeover. After acceptance and required delivery, finish removes verified, disposable local task records and preserves shared material, unique drafts, and data with uncertain ownership or integrity.

Checkpoint contents may enter the model’s context. Keep secrets, personal data, and sensitive logs out of checkpoints. Pause snapshots cover only selected local files. Keep independent backups.

## Upgrade or roll back the stable release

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

## Upgrading to the V0.3 candidate

Use a committed candidate hash and a separate Codex directory for an isolated trial. Pass `-CodexHome` and `-CheckOnly` to preview the installation. When upgrading from stable, also pass the installed release as `-FromRevision`. See the [test guide](tests/README.md) for the rehearsal.

In the preview, `changes` counts changed Skill files. `hooksChanged` indicates whether the installer would replace `hooks.json`, including formatting changes. After a successful install, it reports whether the file was replaced. No update is needed when both fields indicate no changes.

If an install fails during writes or the process is stopped, pause use of that installation and investigate the failure. Forced termination can prevent a diagnostic from appearing. After resolving the issue, preview again with the same Codex directory and the original source and target commit hashes. Keep the target fixed if `HEAD` has moved. Review the remaining Skill and Hook changes, apply them, then check the preview and verify the loaded rules and trust status.

V0.3 switches directly to the new formats and preserves older tasks and snapshots for manual review. To continue older work, check shared documents, the workspace, and history, then establish a new checkpoint after verifying task ownership and authorization. Older snapshots are available for manual reference. Recovery skips automatic conversion and application. Rolling back the installation switches the skill and its hook rules while keeping project data in place. Preserve unfinished work and needed records separately if you plan to reopen them in another version.

## Verification and design

The [test guide](tests/README.md) explains how to check that recovery instructions reach the model and how to verify its first action manually. For example, a checkpoint might say tests are still running while a newer log shows failures. Codex should investigate those failures before committing or starting another run.

**[V0.2.2](docs/releases/v0.2.2.md)** clarifies how to retry a failed delivery. Codex checks Git history before retrying and verifies delivery before marking the task complete and unbinding the session. The completion record may remain local to the working tree. Existing V0.2 tasks need no conversion.

[V0.3 specification](docs/tasks/003-doc-dev-v03/SPEC.md) · [V0.3 implementation and verification plan](docs/tasks/003-doc-dev-v03/PLAN.md) · [V0.2 design decisions](docs/tasks/002-doc-dev-v02/DECISIONS.md) · [V0.1 archive](docs/tasks/001-doc-dev-v01/PLAN.md)

## Contributors

- **[Ra1nHy-Ryan](https://github.com/Ra1nHy-Ryan)** created and maintains the project, defined its use cases, made workflow and release decisions, and tested and accepted the results in real projects.
- **[Codex](https://github.com/codex) (OpenAI)** assisted with design, PowerShell implementation, regression testing, documentation, and field test reviews.

See the [full contribution credits](CONTRIBUTORS.md).

Released under the [MIT License](LICENSE).

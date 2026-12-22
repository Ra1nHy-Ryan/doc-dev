# Task documents

Use [templates](../assets/templates/) as examples. Keep the user's language and existing project conventions.

- **STATE.md** is sufficient in exploration. Use a single H1 followed by the first fenced `json` block as in [STATE](../assets/templates/STATE.md). Exactly seven fields, case-sensitive, no extras or duplicates. Integer schema 2, task matching the folder, status active/paused/blocked/completed, phase explore/plan/develop, execution undecided/continuous/staged, positive integer revision, updated as an ISO timestamp with timezone (`Get-Date -Format o`). Keep the checkpoint near 1,000 tokens, condense above roughly 1,500. The parser rejects files over 16 KiB. See [checkpoint](checkpoint.md) for saving.
- In plan and develop, [SPEC](../assets/templates/SPEC.md) holds effective requirements, constraints and verifiable outcomes. [PLAN](../assets/templates/PLAN.md) connects work to checks, their results and remaining gaps. Both can link to authoritative project documents. Short checklists usually suffice. Assign durable IDs where references benefit.
- Small decisions and evidence can stay inline. For significant changes consider [DECISIONS](../assets/templates/DECISIONS.md). State which part of a previous choice changed and what remains valid. Review affected requirements, code and previous results. For example, dropping single-file export can leave merge-on-import intact.
- For extensive results use [VERIFICATION](../assets/templates/VERIFICATION.md). Split large records by topic or milestone when it helps navigation. Keep the originals as indexes and preserve known anchors or update their links. Detail lives in one place.

Exclude private data, credentials, raw chat and full logs.

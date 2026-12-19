---
last-verified: <YYYY-MM-DD>
paths:
  # Only the code paths this document actually describes. Listed broadly, every unrelated commit triggers a check.
  - VimAction/...
---

# <Title — the name of the structure or flow covered>

<!--
Delete this comment. Summary of the rules (details in SKILL.md):
- Only flows that cross several files or targets, component boundaries and invariants. What one file shows is left to the code.
- Flows and relationships (three or more nodes) are mermaid, lists along one attribute are tables, prose is for why notes and invariants.
- Current state only. A design not implemented yet is marked (planned). Up to 200 lines.
-->

## Flow

```mermaid
flowchart LR
    A[Input] --> B[Processing] --> C[Output]
```

## Components <!-- Only when there is something to list along one attribute. Otherwise delete the section -->

| Item | Responsibility |
|---|---|
| <item> | <one line> |

## Invariants and constraints

- <a rule that breaks silently when violated>

> **why:** <one to three lines. Related decision: [yyyymmdd_slug.md](../../decisions/references/yyyymmdd_slug.md)>

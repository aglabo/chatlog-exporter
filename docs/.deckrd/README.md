---
title: Internal Design Directory
description: Purpose and usage of the .deckrd internal design directory
---

## .deckrd

Internal design and decision records.

- Not part of the public API.
- Record decisions as DR (Decision Records).
- May become a standalone repository later.

## notes/

Working notes and design drafts.

- Not stable or authoritative. May be incomplete, outdated, or contradictory.
- May later be promoted to requirements or decision records.

### How to Use

- Record ideas, design explorations, and unresolved discussions in `notes/`.
- Start notes file names with a datetime: `2025-12-26T21:38:00-about-agtKind.md`.
- Promote a finalized design decision to:
  - `decision-records.md` (one per module): explicit design decisions (DR)
  - `requirements/`: agreed functional or non-functional requirements

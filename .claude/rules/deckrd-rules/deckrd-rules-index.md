---
title: "Deckrd Rules: Index"
description: "Index of Deckrd rules. The bodies are in docs/.deckrd/rules/; Read them when needed"
version: 2.3.1
---

## Deckrd Rules: Index

This file is only an index.
The rules are under `docs/.deckrd/rules/`.

**Before work, Read each file whose "When to read" matches.**
Never rely on memory or guesswork.

## Rule list

| File name                            | Content                                | When to read                               |
| ------------------------------------ | -------------------------------------- | ------------------------------------------ |
| `deckrd-rule-workflow.md`            | Command order, session, branch, commit | At work start, first                       |
| `deckrd-rule-bdd-cycle.md`           | RGR cycle, delegation to bdd-coder     | Before writing, fixing, or running code    |
| `deckrd-rule-coding-guidelines.md`   | Coding style                           | Before writing implementation code         |
| `deckrd-rule-testing-guidelines.md`  | Test structure, test IDs               | Before writing tests or assigning test IDs |
| `deckrd-rule-runners.md`             | Project scripts for tests and lint     | Before running tests, lint, or format      |
| `deckrd-rule-document-model.md`      | IDs, naming, directories, dictionary   | Before assigning IDs                       |
|                                      |                                        | Before creating documents or directories   |
|                                      |                                        | Before editing a term dictionary           |
| `deckrd-rule-document-versioning.md` | SemVer, Change History                 | Before bumping a document version          |
| `deckrd-rule-second-opinion.md`      | Independent codex review               | Before a phase transition                  |
|                                      |                                        | When a design decision is unclear          |

## DR guideline

Read the DR guideline before writing or reviewing a DR.
Its path in the deckrd skill is:

- `references/guidelines/decision-record-authoring.md`

Use these commands:

- Add DRs with `/deckrd dr --add`. The `dr-writer` agent follows the guideline.
- Rewrite DRs with `/deckrd dr --refine`. The `dr-refiner` agent follows its section 7.

## Common Rationalizations

| Excuse                                         | Rebuttal                                                                                            |
| ---------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| I can guess the content from the rule name     | The index is a summary, not the norm. Exemptions and procedures are written only in the rule itself |
| Reading it every time is wasteful              | Use the room saved by not always loading rules to read the one you need accurately                  |
| I read it in a previous session, so I remember | Rules get updated. Nothing guarantees that what you read is the current version                     |

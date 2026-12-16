---
title: "Claude Rule: Command Execution"
description: "Pass slash command arguments to the skill as is; do not change explicit flags by guesswork"
version: 1.0.1
---

## Claude Rule: Command Execution

## Principle: pass `/<command>` + arguments to the skill as is

On `/<command> <arguments>` (slash command):

- Launch the matching skill with the Skill tool.
- **Pass the arguments uninterpreted and unaltered.** Process them as the skill body says.
- **Do not substitute your own argument parsing, target selection, or command construction.**
- **Follow parsing rules and execution steps in the skill body literally.**

## Prohibited

- **Removing or changing command flags (`--dry-run`, etc.) based on later conversation or guesses**
- **Splitting into a loop an argument pattern the skill says to run once**
- Building the command from similar past patterns or first impressions.
  Read the skill body closely instead

## When a flag and natural language conflict

Example: the command has `--dry-run`, and the user later says 「本番実行」 ("run for real").
**Do not pick one and run it.** Ask the user which to use.

## Common Rationalizations

| Excuse                                                     | Rebuttal                                                                                                   |
| ---------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| Parsing the arguments myself is faster                     | The skill body is the only authority. Parsing your own way ignores instructions and causes wrong execution |
| I ran a similar pattern this way before                    | The correct way to run differs per argument pattern. Check the body every time                             |
| The user said "run for real", so `--dry-run` is not needed | Do not override an explicit flag from conversation. Ask the user about the conflict                        |

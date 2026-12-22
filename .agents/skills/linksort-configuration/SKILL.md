---
name: linksort-configuration
description: >-
  Inspect, add, update, remove, or rotate Linksort production environment
  variables and secrets, or restart the Lightsail application container. Use
  when a release requires a new setting, a runtime value must change, a
  credential needs rotation, a secret may have leaked, or the app needs a
  fresh container.
---

# Linksort configuration and secrets

## When to use

Use this skill when listing production environment variable names, adding or
updating a setting before a release, rotating a secret, restarting the
application container, or responding to a leaked credential.

## Rules

Read "Rules for agents" in `docs/ops/README.md` first. They apply to every
step. The ones that matter most:

- Read-only checks are fine. Anything marked "Changes production", and any
  merge to `main`, needs the owner's approval for that action, each time,
  unless rule 1 authorizes it in advance (proven bug fixes, rolling back to
  a known-good, compatible image, restarting a confirmed stuck app). Tell the
  owner about every change.
- Never print deployment JSON, secrets, raw logs or user data, and never
  call an operation that returns credentials.
- The repository is public. Report security findings to the owner
  privately, never in a pull request, issue or commit message.

## Procedure

Paths below are relative to the repository root.

1. Read and follow `docs/ops/runbooks/configuration.md` as the single source
   of truth.
2. Read `docs/ops/topology.md` for the list of production environment
   variables and `docs/ops/README.md` for access requirements and known
   gaps.

## Report when done

Record the variable names inspected or changed (never values), the
deployment version before and after, the rotation date if rotating a secret,
and how the affected feature was verified.

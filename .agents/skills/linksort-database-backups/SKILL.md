---
name: linksort-database-backups
description: >-
  Check Linksort MongoDB daily logical dumps and Lightsail disk snapshots,
  restore lost or damaged data, or rebuild the database host. Use when
  verifying backups are landing, checking backup gaps or bucket usage,
  recovering deleted data, or planning a MongoDB restore or host rebuild.
---

# Linksort database backups and restore

## When to use

Use this skill when verifying that daily MongoDB dumps and disk snapshots
are succeeding, checking backup history or storage usage, recovering lost or
damaged data, or rebuilding the `mongo` Lightsail instance.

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

1. Read and follow `docs/ops/runbooks/database-backup-restore.md` as the
   single source of truth.
2. Read `docs/ops/topology.md` for database and backup architecture context
   and `docs/ops/README.md` for access requirements and known gaps.

## Report when done

- For backup checks, report the latest archive timestamp and size, any
  missing days, bucket usage, and snapshot statuses without including bucket
  names or IP addresses.
- For any restore or host rebuild, record what was run, the source archive
  or snapshot date, verification results, and any runbook corrections found.

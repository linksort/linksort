---
name: linksort-health-check
description: >-
  Run the Linksort production health check across public endpoints,
  Lightsail container service, MongoDB instance, backups, TLS certificate,
  CDN distribution, DNS, alarms, resource load, Sentry, and CircleCI. Use
  when starting an ops session, verifying a deploy or infrastructure change,
  or checking whether production is healthy.
---

# Linksort health check

## When to use

Use this skill when starting an operational session, after a deploy or
infrastructure change, or whenever asked whether Linksort production is
healthy.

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

1. Read and follow `docs/ops/runbooks/health-check.md` as the single source
   of truth.
2. Read `docs/ops/topology.md` for production architecture context and
   `docs/ops/README.md` for access requirements and known gaps.

## Report when done

- If every check is healthy and Sentry has no new or regressed issues,
  report "healthy".
- Treat any check that returns no data or an error as unknown, not healthy,
  and investigate before reporting.
- For any unhealthy or unknown check, report the check number and sanitized
  output (with identifiers removed) to the owner.

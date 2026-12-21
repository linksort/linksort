---
name: linksort-incident-response
description: >-
  Triage and mitigate a Linksort production outage, slowdown, error spike,
  failed health check, or suspected security incident. Use when linksort.com
  is down, returning 5xx errors, slow, failing API or AI requests, or
  showing signs of unauthorized changes.
---

# Linksort incident response

## When to use

Use this skill when `linksort.com` is down, slow, or returning errors, when
a health check fails, or when there are signs of a security incident.

## Rules

Read "Rules for agents" in `docs/ops/README.md` first. They apply to every
step. The ones that matter most:

- Read-only checks are fine. Anything marked "Changes production", and any
  merge to `main`, needs the owner's approval for that action, each time.
- Never print deployment JSON, secrets, raw logs or user data, and never
  call an operation that returns credentials.
- The repository is public. Report security findings to the owner
  privately, never in a pull request, issue or commit message.

## Procedure

Paths below are relative to the repository root.

1. Read and follow `docs/ops/runbooks/incident-response.md` as the single
   source of truth.
2. Start with the saved CloudWatch Logs queries ("High-severity first look"
   in `docs/ops/runbooks/cloudwatch-logs.md`). They show when the problem
   started, how big it is and whether anything is still being served.
3. Read `docs/ops/topology.md` for production architecture context and
   `docs/ops/README.md` for access requirements and known gaps.
4. When the cause is in the code, continue with
   `docs/ops/runbooks/debugging.md`.

## Report when done

- Tell the owner as soon as user impact is confirmed (what is failing, since
  when in UTC, and what you are checking next); do not wait for a full
  diagnosis.
- Afterwards, run the full health check and write a short account for the
  owner: UTC timeline, cause, what was done, what was not verified, and one
  or two changes that would have prevented or shortened the incident.

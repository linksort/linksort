---
name: linksort-incident-response
description: >-
  Handle a Linksort production problem: backend 5xx errors, backend high
  latency, a frontend bug, an outage, or a suspected security incident. Use
  when linksort.com is down, returning 5xx errors, slow, misbehaving, failing
  API or AI requests, or showing signs of unauthorized changes.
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
  The one exception is a backend 5xx or frontend bug fix: the Engineer may
  merge the exact revision that the Reviewer gave GREEN once CI has passed,
  and the Operator then verifies it. A latency mitigation always needs the
  owner's explicit approval first.
- Never print deployment JSON, secrets, raw logs or user data, and never
  call an operation that returns credentials.
- The repository is public. Report security findings to the owner
  privately, never in a pull request, issue or commit message.

## Procedure

Paths below are relative to the repository root.

1. Read and follow `docs/ops/runbooks/incident-response.md` as the single
   source of truth.
2. Pick the flow that matches: backend 5xx, backend high latency or frontend
   bug. When the site does not answer at all, follow
   `docs/ops/runbooks/site-down.md`.
3. Read `docs/ops/topology.md` for production architecture context and
   `docs/ops/README.md` for access requirements and known gaps.
4. For the coding steps (reproduce, fix, pull request), use
   `docs/ops/runbooks/debugging.md`.

## Report when done

- Tell the owner as soon as user impact is confirmed (what is failing, since
  when in UTC, and what you are checking next); do not wait for a full
  diagnosis.
- Afterwards, run the full health check and write a short account for the
  owner: UTC timeline, cause, what was done, what was not verified, and one
  or two changes that would have prevented or shortened the incident.

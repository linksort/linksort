---
name: linksort-cloudwatch-logs
description: >-
  Query Linksort production logs in the CloudWatch Logs group linksort-main
  with its saved Logs Insights queries and ad-hoc drill-downs. Use first in
  a high-severity incident, and for error spikes, latency investigations,
  following up a Sentry issue or confirming a fix after a release.
---

# Linksort CloudWatch logs

## When to use

Use this skill to find out what the server did: run the saved Logs Insights
queries on the CloudWatch Logs group `linksort-main` first in any
high-severity incident, then drill down to errors, single requests, slow
routes or one release.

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

1. Read and follow `docs/ops/runbooks/cloudwatch-logs.md` as the single
   source of truth.
2. Read `docs/ops/topology.md` for logging and observability context and
   `docs/ops/README.md` for access requirements and known gaps.

## Report when done

Report the UTC time window checked, which saved Logs Insights queries or
filters were run, and a concise summary of counts, patterns, and error
signatures without copying raw log lines or personal data.

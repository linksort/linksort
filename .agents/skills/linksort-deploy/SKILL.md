---
name: linksort-deploy
description: >-
  Ship, verify, troubleshoot, or roll back a Linksort production release on
  Amazon Lightsail and CircleCI, or adjust container service capacity. Use
  when merging to main, checking if a release reached production, diagnosing
  a failed deploy, rolling back a bad release, or scaling ls-prod.
---

# Linksort deploy and rollback

## When to use

Use this skill when shipping a change to production, verifying that a merge
reached `ls-prod`, troubleshooting a failed CircleCI or Lightsail deploy,
rolling back a bad release, or changing container service power or scale.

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

1. Read and follow `docs/ops/runbooks/deploy-and-rollback.md` as the single
   source of truth.
2. Read `docs/ops/topology.md` for production architecture context and
   `docs/ops/README.md` for access requirements and known gaps.
3. Run one deploy at a time (wait for an in-flight deployment to become
   `ACTIVE` before starting another) and prefer CircleCI over manual
   deploys.

## Report when done

Record what was run, the deployment version and image SHA before and after,
how the release was verified (including the health check and Sentry), and
anything not verified.

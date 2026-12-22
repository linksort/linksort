---
name: linksort-debugging
description: >-
  Debug a Linksort production bug or user-reported defect in the standard
  five-step order: read logs in CloudWatch, reproduce locally, develop a
  fix, test end to end, and cut a pull request. Use when investigating a
  production error or behavioral bug through to a tested PR.
---

# Linksort debugging

## When to use

Use this skill when debugging a Linksort production issue or user-reported
bug from log investigation through a verified pull request.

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

Start with the matching flow in `docs/ops/runbooks/incident-response.md`
(backend 5xx, backend high latency or frontend bug) to find the impact and the
trace. Then:

1. Reproduce locally.
2. Develop the fix.
3. Test end to end.
4. Open a pull request and ask the Reviewer to review it.

Read and follow `docs/ops/runbooks/debugging.md` as the single source of
truth for each step, and read `docs/ops/topology.md` and
`docs/ops/README.md` for production context and access requirements.

## Report when done

Summarize the root cause from logs (without raw log lines or personal data),
how the bug was reproduced locally, the fix, end-to-end test commands and
results, and the pull request URL.

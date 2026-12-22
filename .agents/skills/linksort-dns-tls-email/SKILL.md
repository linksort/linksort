---
name: linksort-dns-tls-email
description: >-
  Inspect or update Linksort Lightsail DNS records, verify TLS certificate
  renewal and CDN distribution settings, reset edge cache, or investigate
  undelivered password-reset email. Use when changing DNS for linksort.com,
  checking certificate expiry, clearing ls-cdn cache, or troubleshooting
  Mailgun or Zoho DNS records.
---

# Linksort DNS, TLS and email

## When to use

Use this skill when reading or updating DNS records in the `linksort.com`
Lightsail zone, checking TLS certificate status and renewal, inspecting or
clearing the `ls-cdn` distribution cache, or investigating undelivered
password-reset email.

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

1. Read and follow `docs/ops/runbooks/dns-tls-email.md` as the single source
   of truth.
2. Read `docs/ops/topology.md` for DNS, TLS, CDN, and email context and
   `docs/ops/README.md` for access requirements and known gaps.

## Report when done

Record what was checked or changed, the prior and new record values for any
DNS change so it can be reversed, verification results from `dig` or
`openssl`, and any step that requires the owner (such as Namecheap or
Mailgun dashboard checks).

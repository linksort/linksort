# Operating Linksort

This directory is the operations context for people and agents who run
Linksort in production. Start with [topology.md](topology.md), then use the
runbook that matches the task.

| Task | Runbook |
| --- | --- |
| Is production healthy? Daily or after a deploy | [Health check](runbooks/health-check.md) |
| Ship, verify or roll back a release | [Deploy and rollback](runbooks/deploy-and-rollback.md) |
| Add, change or rotate a setting or secret | [Configuration and secrets](runbooks/configuration.md) |
| Check backups, restore data, rebuild the database host | [Database, backups and restore](runbooks/database-backup-restore.md) |
| Change a DNS record, check the certificate or email records | [DNS, TLS and email](runbooks/dns-tls-email.md) |
| Production returns errors, is slow or has a bug | [Incident response](runbooks/incident-response.md) |
| The site is down | [Site down](runbooks/site-down.md) |
| Query production logs, run the saved queries | [CloudWatch Logs](runbooks/cloudwatch-logs.md) |
| Reproduce, fix and ship a bug fix | [Debugging a production issue](runbooks/debugging.md) |

Every runbook has the same shape: when to use it, what you need, read-only
steps you can always run, changes that need approval, and how to verify.

## Rules for agents

1. **Read with care, change only as authorized.** The read-only checks in
   these runbooks and public HTTP GETs are fine at any time. Other
   read-only calls are fine too, except any that return credentials, keys
   or passwords (instance access details, key pair downloads, bucket access
   keys): never call those. Every command marked **Changes production**
   needs the owner's approval for that specific action, each time, unless it
   is listed below as authorized in advance. A merge to `main` is a
   production deploy and follows the same rule. Downloading a backup archive needs approval as well;
   it holds every user's data.

   **Authorized in advance.** In response to an operational issue, do these
   without waiting for the owner, and tell the owner each time what you
   changed and why:

   - **Merge a bug fix** once the issue has been reproduced, the fix has been
     shown to work (the same test or steps fail before it and pass after it),
     the Reviewer, who did not write it, has given GREEN on that exact
     revision, and CI has passed. The Engineer merges and the Operator
     verifies the release. This includes a latency problem that is a bug in
     our code.
   - **Roll back** a bad release to an image that is known to have worked and
     is compatible with today's data and settings. The revert pull request
     that follows is a bug fix and has to meet the conditions above.
   - **Restart the app**, with a deployment identical to the active one, when
     its container is confirmed stuck: it does not answer, while the database
     and the other services it depends on are healthy.

   **Still ask first** for anything riskier: the database (adding a node,
   starting, rebooting, resizing or restoring it), capacity, settings and
   secrets, DNS and certificates, and a fix or revert for an issue you could
   not reproduce or prove fixed. When the compatibility of an image or the
   risk of an action is unclear, ask.
2. **This repository is public.** Never commit or paste secret values,
   connection strings, access keys, the AWS account ID, IP addresses, bucket
   names, origin hostnames, raw logs or user data. Look identifiers up with
   the commands here instead of writing them down. Report security findings
   and weaknesses to the owner privately, never in a pull request, issue or
   commit message. This guide deliberately leaves them out.
3. **Deployment JSON contains every production secret.** Never print the raw
   output of `get-container-services` or `get-container-service-deployments`.
   Always project it through `jq` as the runbooks do, and never enable shell
   tracing (`set -x`) or `--debug` around those calls.
4. **Logs contain personal data** (IP addresses, saved URLs, user agents,
   sometimes email addresses).
   Summarize; do not copy log lines into tickets, pull requests or chats.
5. **One deploy at a time.** Wait for a deployment to become `ACTIVE` before
   starting another. See the deploy runbook.
6. **Never point tests at production.** `go test` drops the database named
   `test`, which is also the name of the production database.
7. **Prefer the paved road.** Ship new builds through CircleCI, not by hand.
   Build and deploy one manually only when CI is unavailable and the owner
   agrees. This does not apply to the rollback and restart that rule 1
   authorizes, which reuse an existing image.
8. **Leave a trail.** After any change, record what you ran, the version
   before and after, and how you verified it, wherever the task was assigned.

## Access you need

- AWS CLI v2 with credentials for the Linksort account, region `us-east-1`
  for everything, and `jq`. Read-only Lightsail access, plus permission to
  list the backup bucket and read CloudWatch Logs (describe query
  definitions and log streams, start queries, get query results, filter log
  events), is enough for every check here. Lightsail's DNS,
  certificate and distribution APIs only answer in `us-east-1`.
- GitHub access to this repository, which is also how you see CircleCI
  results (commit statuses on `main`).
- Sentry organization `linksort`, projects `backend` and `frontend`.
- SSH to the database host is not part of any routine procedure. The few
  checks that need it are listed in the database runbook for the owner.

## Known gaps

These are the places where an operator cannot yet rely on automation.
Closing them is the roadmap for running Linksort with less human attention.
Security-relevant findings are tracked privately by the owner, not here.

- **One app node and one database host.** A host failure, or a bad release
  that still passes the health check, disrupts the service until someone
  acts.
- **Restores are untested.** Backups land every day, but no one has restored
  one end to end. Treat the restore runbook as unproven until a drill is done.
- **Backups are never pruned,** and the bucket is past its storage bundle.
- **The backup job lives on the host.** The script and its schedule are not
  in this repository and are not checked by CI.
- **Host state is not visible through the AWS API.** MongoDB version and
  configuration, disk and memory use need a look at the host itself.
- **Deploys can race.** The deploy job reads "newest image" and "newest
  deployment" rather than the ones it created.
- **Monitoring coverage is unverified.** Before relying on any alert,
  confirm with the owner what would actually notify someone.
- **Frontend, iOS and extension tests are not run by CI.**

## Keeping this current

Facts here were verified on 2026-12-21 against the live account and `main`.
When you change infrastructure, update the matching file in the same pull
request or immediately after. When a runbook step turns out to be wrong, fix
the runbook before you finish the task. Each runbook has a thin agent skill
in `.agents/skills/` that points at it; when you add or rename a runbook, do
the same to its skill and to the index in `.agents/skills/README.md`.
Markdown under `docs/` and `.agents/` does not trigger the web pipeline, so
these updates never deploy.

# Linksort agent skills

Thin [Agent Skills](https://agentskills.io/specification) wrappers around
the Linksort operations runbooks. Each skill points to its runbook under
`docs/ops/runbooks/` as the single source of truth; do not duplicate runbook
steps here.

| Skill | When to use | Runbook |
| --- | --- | --- |
| `linksort-health-check` | Check whether production is healthy | `docs/ops/runbooks/health-check.md` |
| `linksort-deploy` | Ship, verify, troubleshoot, or roll back a release | `docs/ops/runbooks/deploy-and-rollback.md` |
| `linksort-configuration` | List, change, or rotate settings and secrets, or restart the app | `docs/ops/runbooks/configuration.md` |
| `linksort-database-backups` | Check backups, restore data, or rebuild the database host | `docs/ops/runbooks/database-backup-restore.md` |
| `linksort-dns-tls-email` | Inspect or change DNS, TLS certificates, CDN cache, or email records | `docs/ops/runbooks/dns-tls-email.md` |
| `linksort-incident-response` | Handle backend 5xx, high latency, a frontend bug or an outage | `docs/ops/runbooks/incident-response.md`, `docs/ops/runbooks/site-down.md` |
| `linksort-cloudwatch-logs` | Query historical logs in `linksort-main` with Logs Insights | `docs/ops/runbooks/cloudwatch-logs.md` |
| `linksort-debugging` | Debug a bug from CloudWatch logs to local repro, fix, E2E test, and PR | `docs/ops/runbooks/debugging.md` |

Tools that follow the Agent Skills convention find this folder on their
own. A tool that reads another folder, such as `.claude/skills/`, needs a
link or copy there; none is checked in.

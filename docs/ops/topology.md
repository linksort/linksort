# Production topology

Verified on 2026-12-21. Everything runs in one AWS account, in Amazon
Lightsail, region `us-east-1`. No Lightsail resources exist in any other
region.

## Request path

```
browser, iOS app, extensions, MCP clients
        |
        v
linksort.com, www.linksort.com   Lightsail DNS zone, alias A records
        |
        v
ls-cdn                           Lightsail distribution (CloudFront), TLS
        |  HTTPS only, 30 s origin timeout
        v
ls-prod                          Lightsail container service, 1 node
        |  container "main", port 8080
        |  private Lightsail network
        v
mongo                            Lightsail instance, MongoDB
        |  cron, daily
        v
backup bucket                    Lightsail object storage
```

One container image serves everything on `linksort.com`: the Gatsby
marketing site, the React app, the REST API under `/api`, OAuth pages under
`/oauth` and the MCP server at `/mcp`. `/` returns the React app to a
signed-in browser and the marketing page to everyone else
(`handler/frontend/`). There is no separate hosting for the marketing site
and no `app.` or `api.` hostname.

## Resources

| Resource | Lightsail name | Size and state | Notes |
| --- | --- | --- | --- |
| Container service | `ls-prod` | `nano` (0.25 vCPU, 512 MB), scale 1 | Created 2021. Container `main`, HTTP 8080 |
| Distribution | `ls-cdn` | Smallest bundle (50 GB transfer) | Origin `ls-prod`, HTTPS only. Serves `linksort.com` and `www.linksort.com` |
| Certificate | `linksort-com` | Covers apex and `www` | Attached to `ls-cdn`. Renews automatically through DNS validation |
| Database instance | `mongo` | 1 vCPU, 512 MB, 20 GB disk, `us-east-1a` | Created 2022. MongoDB on the system disk; no extra disks, no static IP |
| Instance snapshots | add-on on `mongo` | Daily at 00:00 UTC, 7 kept | Whole-disk snapshots |
| Backup bucket | look up with `get-buckets` | 5 GB bundle, private | One `mongodump` archive per day |
| DNS zone | `linksort.com` | | Registrar delegates to Lightsail DNS |

Not used: Lightsail load balancers, static IPs, managed databases, extra
disks, and SES.

### Application container

- Health check: `GET /` on port 8080 must return 200. Interval 5 s, timeout
  2 s, healthy and unhealthy thresholds 2. A 200 from `/` proves the process
  is up, not that the database is reachable.
- The public endpoint is the `main` container. Users reach it through the
  distribution.
- Image names look like `:ls-prod.ls-full-<first 8 of git SHA>.<n>`. `<n>` is
  a registry counter, not the deployment version. Lightsail keeps a rolling
  history of images, and the API returns the last 50 deployments.
- Average load is low (CPU around 5 percent, memory around 8 percent of the
  node) with short CPU spikes to the limit. Memory has ample room; CPU burst
  does not.

### Distribution

Default behavior is no caching, so pages and API calls always reach the
container. `*.js`, `*.css`, `*.png`, `*.jpg`, `*.jpeg`, `*.svg`, `*.woff2`
and `*.map` are cached at the edge, 30 days by default and at most 365,
without cookies or query strings. Front-end bundles have hashed names, so
deploys do not need a cache reset. A changed static file that keeps its
name (an image, for example) does.

### Database

- MongoDB runs directly on the `mongo` instance. The app uses the database
  named `test` (`db/client.go`). Yes, in production.
- The app needs a replica set because writes go through transactions
  (`db.Transactor`). Development and CI use `mongo:7` as a single-member
  replica set `rs0`. The production server's exact version and configuration
  are not visible through the AWS API.
- The container reaches the instance over Lightsail's private network with
  the authenticated connection string in `DB_CONNECTION`. The database port
  is not open in the instance firewall.
- Load is low: CPU averages about 2 percent with a short daily spike during
  the backup. Memory and disk use are not reported by Lightsail.

### Backups

Two independent mechanisms, both daily:

1. **Logical dump.** A cron job on `mongo` runs `mongodump` for the `test`
   database, archives it as `YYYYMMDD_HHMMSS.tar.gz` and uploads it to the
   backup bucket. Archives arrive just after 02:00 UTC, about 31 MB each at
   the end of 2026. Nothing deletes old archives.
2. **Disk snapshot.** Lightsail's automatic snapshot of the whole instance
   at 00:00 UTC. The last seven are kept.

The backup script is not in this repository.

## DNS, TLS and email

- Registrar: Namecheap. The registration runs to 2035. Name servers are the
  four AWS servers of the Lightsail zone.
- `linksort.com` and `www.linksort.com` are alias A records to `ls-cdn`.
  `www` serves the same content and does not redirect.
- Two `_<hash>` CNAME records validate the certificate. Removing them stops
  renewal.
- Mailboxes for `linksort.com` are on Zoho (MX, SPF, DKIM).
- The app sends one kind of email, password resets, through Mailgun from
  `mg.linksort.com`, which has its own MX, SPF, DKIM and DMARC records
  (`email/email.go`, `MAILGUN_KEY`).

## Build and deploy

CircleCI, workflow `all` in `.circleci/config.yml`:

1. `test` on every push: Go tests against `mongo:7`. On branches other than
   `main`, `check_image` then builds the production image without uploading it.
2. `build_and_upload` on `main`: builds `docker/main.Dockerfile` (front end,
   marketing site and Go binary in one Alpine image) and pushes it to the
   container service's registry.
3. `deploy` on `main`: creates a new deployment from the newest image, with
   the newest deployment's environment plus `RELEASE=<git SHA>`, and waits
   up to ten minutes for it to become `ACTIVE`.

`.circleci/web-scope.sh` lets a push skip all three jobs when its whole
change range touches only the paths that script excludes: client-only
directories and documentation Markdown. Anything else, including a range it
cannot determine, runs the pipeline. The deploy jobs use the CircleCI
context `AWS`.

Lightsail starts the new container, waits for the health check and then
moves traffic. A deployment that fails to start or never becomes healthy is
marked `FAILED` and the previous one keeps serving. The server only starts
listening after it has set up its log stream, connected to MongoDB and
ensured its indexes (`cmd/serve/main.go`), so a database or AWS permission
problem shows up as a failed deployment.

## Identity

- The container assumes an IAM role, whose ARN is in `LOG_PUTTER`, to write
  CloudWatch Logs and call Amazon Bedrock. The role trusts the `ls-prod`
  service principal.
- AI features call Bedrock in `us-east-1` with a Claude Haiku cross-region
  inference profile (`agent/agent.go`, `analyze/ai.go`).

## Observability

| Signal | Where | Notes |
| --- | --- | --- |
| Application errors | Sentry, projects `backend` and `frontend` | `SENTRY_DSN` at run time, `REACT_APP_SENTRY_DSN` at build time. `RELEASE` tags backend events with the git SHA |
| Application logs | CloudWatch Logs group `linksort-main`, 90-day retention | One stream per release. JSON request records and application lines. 13 saved Logs Insights queries; see [CloudWatch Logs](runbooks/cloudwatch-logs.md) |
| Recent container output | `aws lightsail get-container-log` | Recent output only, 1,000 events per call. Use CloudWatch Logs for history |
| Container CPU and memory | `get-container-service-metric-data` | |
| Instance CPU, network, status checks | `get-instance-metric-data` | No memory or disk metrics |
| Alarms | Lightsail alarms, listed by `get-alarms` | Notify the owner by email |
| Marketing analytics | Plausible | Script tag on the marketing pages |

## Environment variables in production

Names and purpose only. Values exist only in the Lightsail deployment; the
[configuration runbook](runbooks/configuration.md) shows how to list the
names that are set.

| Name | Purpose |
| --- | --- |
| `PORT` | Listen port, 8080 |
| `DB_CONNECTION` | MongoDB connection string |
| `APP_SECRET` | Signs magic links and CSRF tokens |
| `RELEASE` | Git SHA, set by the deploy job. Sentry release and log stream name |
| `SENTRY_DSN` | Backend error reporting |
| `LOG_PUTTER` | IAM role ARN for CloudWatch Logs and Bedrock |
| `MAILGUN_KEY` | Password reset email |
| `ANALYZER_KEY` | Google Cloud key for automatic tags |
| `EXTRACTION_PROVIDER` | Ordered list of page extraction providers |
| `CONTEXT_DEV_API_KEY`, `STRING_API_KEY` | Extraction providers |
| `DIFFBOT_TOKEN`, `IFRAMELY_KEY` | Older extraction and metadata providers |

`PRODUCTION` is not set; the server treats that as production. See
`AGENTS.md` for the development-only variables.

## External services

| Service | Used for |
| --- | --- |
| AWS Lightsail | Compute, database host, backups, DNS, CDN, certificate |
| Amazon Bedrock | Chat assistant, summaries, link analysis |
| Amazon CloudWatch Logs | Application logs |
| CircleCI | Tests, image build, deploy |
| Sentry | Error reporting |
| Mailgun | Password reset email |
| Zoho Mail | Mailboxes |
| Context.dev, String | Page extraction when the local pass fails |
| Diffbot, Iframely | Older extraction and metadata providers |
| Google Cloud Natural Language | Automatic tags |
| Plausible | Marketing site analytics |
| Namecheap | Domain registration |
| App Store, Chrome Web Store, Firefox Add-ons | Client distribution |

## Cost

About 17 USD a month at the end of 2026: container service 7, database
instance 5, distribution 2.50, bucket and its overage about 1.20, snapshots
about 0.60, Bedrock up to about 1.

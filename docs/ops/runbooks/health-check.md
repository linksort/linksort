# Health check

**Use when:** starting a work session, after any deploy or infrastructure
change, or when someone asks whether production is fine.

**Needs:** AWS CLI with read access, `jq`, `curl`, `dig`. Everything here is
read-only and safe to run at any time.

## Run

```bash
R="--region us-east-1"

echo "1. Public endpoints (expect 200, 401, 401)"
curl -s -o /dev/null -w '%{http_code}\n' https://linksort.com/
curl -s -o /dev/null -w '%{http_code}\n' https://linksort.com/api/users
curl -s -o /dev/null -w '%{http_code}\n' -X POST https://linksort.com/mcp

echo "2. Container service (expect RUNNING, current ACTIVE, next null)"
aws lightsail get-container-services --service-name ls-prod $R --output json |
  jq -c '.containerServices[0] | {state, power, scale,
    current: (.currentDeployment | {version, state, image: .containers.main.image}),
    next: (.nextDeployment | if . then {version, state} else null end)}'

echo "3. Deployed commit vs main"
aws lightsail get-container-services --service-name ls-prod $R --output json |
  jq -r '.containerServices[0].currentDeployment.containers.main.image'
git ls-remote https://github.com/linksort/linksort.git refs/heads/main | cut -c1-8

echo "4. Database instance (expect running, no failed status checks)"
aws lightsail get-instance --instance-name mongo $R --output json |
  jq -c '.instance | {state: .state.name, addOns: [.addOns[] | {name, status}]}'
aws lightsail get-instance-metric-data --instance-name mongo \
  --metric-name StatusCheckFailed --period 3600 --unit Count --statistics Sum \
  --start-time "$(date -u -d '24 hours ago' +%FT%TZ)" --end-time "$(date -u +%FT%TZ)" \
  $R --output json | jq -c '{failed_checks_24h: ([.metricData[].sum] | add)}'

echo "5. Backups (expect an archive and a snapshot from the last 26 hours)"
BUCKET=$(aws lightsail get-buckets $R --query 'buckets[0].name' --output text)
aws s3api list-objects-v2 --bucket "$BUCKET" $R --output json |
  jq -c '{archives: (.Contents | length),
    total_gb: (([.Contents[].Size] | add) / 1e9 | . * 100 | round / 100),
    newest: (.Contents | sort_by(.LastModified) | .[-2:] | map({Key, LastModified, Size}))}'
aws lightsail get-auto-snapshots --resource-name mongo $R --output json |
  jq -c '[.autoSnapshots[] | {date, createdAt, status}] | sort_by(.date) | reverse | .[:2]'

echo "6. Certificate (expect ISSUED, more than 30 days left)"
aws lightsail get-certificates $R --include-certificate-details --output json |
  jq -c '.certificates[].certificateDetail | {domainName, status, notAfter,
    renewal: .renewalSummary.renewalStatus}'

echo "7. Distribution and DNS (expect Deployed, enabled, addresses returned)"
aws lightsail get-distributions $R --output json |
  jq -c '.distributions[] | {name, status, isEnabled, origin: .origin.name}'
dig +short A linksort.com | head -2

echo "8. Alarms (expect OK)"
aws lightsail get-alarms $R --output json |
  jq -c '.alarms[] | {resource: .monitoredResourceInfo.name, metricName, state}'

echo "9. Load, last 24 hours (percent)"
for m in CPUUtilization MemoryUtilization; do
  aws lightsail get-container-service-metric-data --service-name ls-prod \
    --metric-name $m --period 3600 --statistics Average Maximum \
    --start-time "$(date -u -d '24 hours ago' +%FT%TZ)" --end-time "$(date -u +%FT%TZ)" \
    $R --output json |
    jq -c --arg m $m '{metric: $m, avg: ([.metricData[].average] | add / length | round),
      max: ([.metricData[].maximum] | max | round)}'
done
```

Then check Sentry for new or regressed issues in `backend` and `frontend`,
and the CircleCI status of the latest commit on `main`:

```bash
gh api repos/linksort/linksort/commits/main/status \
  --jq '.state, (.statuses | map(.context + ": " + .state) | join(", "))'
```

## Reading the results

| Check | Healthy | If not |
| --- | --- | --- |
| 1 | 200, 401, 401 | [Incident response](incident-response.md) |
| 2 | `RUNNING`, current `ACTIVE`, next `null` | `next` present means a deploy is in flight: wait. `FAILED` latest deployment: see [Deploy and rollback](deploy-and-rollback.md) |
| 3 | Image label equals the newest commit on `main` whose pipeline was not skipped | Pushes that only touch excluded paths, and `[skip ci]` pushes, do not deploy, so a difference can be correct. Check with `git log` which commits since the deployed one changed server or web code |
| 4 | `running`, add-on `Enabled`, 0 failed checks | [Incident response](incident-response.md), database section |
| 5 | Newest archive and snapshot are less than 26 hours old; archive size close to the previous day's | [Database, backups and restore](database-backup-restore.md) |
| 6 | `ISSUED`, renewal `SUCCESS` | [DNS, TLS and email](dns-tls-email.md) |
| 7 | `Deployed`, enabled | Same |
| 8 | `OK` | CPU alarm on `mongo`: look for a runaway query or a stuck backup |
| 9 | Averages under 50 | Sustained high CPU: consider a larger power, with approval |

A check that returns no data or an error is unknown, not healthy: find out
why before reporting. A healthy run with nothing new in Sentry needs no
report beyond "healthy". Report anything else to the owner with the check
number and the output, after removing identifiers.

## What this does not prove

- That the database answers queries. `/` and `/api/users` without a session
  do not touch MongoDB. Signing in with a test account does.
- That a backup can be restored.
- That email is delivered.

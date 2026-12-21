# Incident response

**Use when:** the site is down, slow or returning errors, or a health check
failed.

**Needs:** AWS CLI, `jq`, `curl`. Diagnosis is read-only. Do not restart,
redeploy, roll back or resize anything without the owner's approval, unless
the owner has told you in advance that you may for this kind of incident.

## First five minutes

1. **Confirm and time-stamp.** Run checks 1, 2 and 4 of the
   [health check](health-check.md). Note the UTC time.
2. **Tell the owner** as soon as you have confirmed user impact: what is
   failing, since when, and what you are checking next. Do not wait for a
   diagnosis.
3. **Ask what changed.** Most incidents follow a change:

   ```bash
   aws lightsail get-container-service-deployments --service-name ls-prod \
     --region us-east-1 --output json |
     jq -c '.deployments[:3][] | {version, state, createdAt, image: .containers.main.image}'
   gh api 'repos/linksort/linksort/commits?per_page=5' \
     --jq '.[] | [.sha[0:8], .commit.committer.date, (.commit.message | split("\n")[0])] | @tsv'
   ```

4. **Find the layer** with the table below.

## Find the layer

| Symptom | Likely layer | Check |
| --- | --- | --- |
| DNS does not resolve | DNS or registrar | `dig +short NS linksort.com`, zone listing in [DNS, TLS and email](dns-tls-email.md) |
| TLS error in the browser | Certificate or distribution | Certificate status and dates |
| 502, 503 or 504 with a CloudFront error page | Container not answering, or answering too slowly: the distribution gives up after 30 seconds, well before the server's own timeout | Service state, newest deployment state, container log, slow request count |
| Marketing page loads, sign-in or any `/api` call fails or hangs | Database | Instance state and status checks; container log for MongoDB errors |
| 500 on some actions only | Application bug or a provider outage | Sentry, newest release |
| Slow everywhere | Container CPU, database CPU | Metrics below |
| AI features fail, everything else works | Bedrock or the IAM role | Sentry, container log for Bedrock errors |
| Saving links is slow or content is missing | Extraction providers | Container log; the local pass still works without them |

Service and database state:

```bash
R="--region us-east-1"
aws lightsail get-container-services --service-name ls-prod $R --output json |
  jq -c '.containerServices[0] | {state, stateDetail,
    current: (.currentDeployment | {version, state}),
    next: (.nextDeployment | if . then {version, state} else null end)}'
aws lightsail get-instance --instance-name mongo $R --output json |
  jq -c '.instance.state'
```

Recent container output. Start with the shape, which contains no personal
data: requests by status, how many took over ten seconds, and application
log lines by level. A call returns about a thousand lines at most, so keep
the window short.

```bash
aws lightsail get-container-log --service-name ls-prod --container-name main $R \
  --start-time "$(date -u -d '10 minutes ago' +%FT%TZ)" --output json |
  jq -c '[.logEvents[].message | (fromjson? // null) | select(type == "object")]
    | {requests_by_status: (map(select(.Status != null)) | group_by(.Status)
         | map({status: .[0].Status, n: length})),
       slow: (map(select((.Duration // 0) > 10000)) | length),
       app_lines_by_level: (map(select(.Status == null)) | group_by(.level)
         | map({level: .[0].level, n: length}))}'
```

Then read the lines that are not request records: application messages,
start-up output, errors and panics. They can contain saved URLs and email
addresses. Read them, summarize them, do not paste them.

```bash
aws lightsail get-container-log --service-name ls-prod --container-name main $R \
  --start-time "$(date -u -d '10 minutes ago' +%FT%TZ)" --output json |
  jq -r '.logEvents[] | .createdAt as $t | .message as $m
    | ($m | fromjson? // null) as $j
    | if ($j | type) == "object"
      then ($j | select(.Status == null) | "\($t) \(.level) \(.message)")
      else ($m | select(test("^(put logs|cleared log)") | not) | "\($t) \(.)") end' |
  cut -c1-200 | tail -30
```

Load over the last three hours:

```bash
for m in CPUUtilization MemoryUtilization; do
  aws lightsail get-container-service-metric-data --service-name ls-prod \
    --metric-name $m --period 300 --statistics Maximum \
    --start-time "$(date -u -d '3 hours ago' +%FT%TZ)" --end-time "$(date -u +%FT%TZ)" \
    $R --output json |
    jq -c --arg m $m '{metric: $m, recent_max: [.metricData | sort_by(.timestamp) | .[-6:][] | .maximum | round]}'
done
aws lightsail get-instance-metric-data --instance-name mongo --metric-name CPUUtilization \
  --period 300 --unit Percent --statistics Maximum \
  --start-time "$(date -u -d '3 hours ago' +%FT%TZ)" --end-time "$(date -u +%FT%TZ)" \
  $R --output json |
  jq -c '{mongo_cpu_recent_max: [.metricData | sort_by(.timestamp) | .[-6:][] | .maximum | round]}'
```

Older history is in CloudWatch Logs, group `linksort-main`, one stream per
release.

## Actions, with approval

| Cause | Action | Runbook |
| --- | --- | --- |
| Bad release | Roll back to the previous image, then revert the commit | [Deploy and rollback](deploy-and-rollback.md) |
| Container stuck or unhealthy with no recent change | Create a deployment identical to the active one, which starts a fresh container | "Restart the app" in [Configuration and secrets](configuration.md) |
| Container out of CPU for a sustained period | Larger power | [Deploy and rollback](deploy-and-rollback.md), "Capacity" |
| Database instance stopped or failing status checks | Start or reboot the instance; if it does not recover, rebuild from a snapshot | Below, then [Database, backups and restore](database-backup-restore.md) |
| Data deleted or damaged | Restore | [Database, backups and restore](database-backup-restore.md) |
| DNS or certificate | Fix the record | [DNS, TLS and email](dns-tls-email.md) |
| A provider is down | Usually wait. Extraction can be narrowed by changing `EXTRACTION_PROVIDER` | [Configuration and secrets](configuration.md) |

Database instance, **changes production**. Choose one. If the instance is
`stopped`:

```bash
aws lightsail start-instance --region us-east-1 --instance-name mongo \
  --query 'operations[].status' --output text
```

If it is `running` but failing status checks or not answering:

```bash
aws lightsail reboot-instance --region us-east-1 --instance-name mongo \
  --query 'operations[].status' --output text
```

A stop and start gives the instance a new public address. The app uses the
private address, which stays the same, so it reconnects by itself; confirm
by signing in.

## Suspected security incident

Unexpected deployments, unfamiliar images, configuration names you did not
add, or signs that a secret leaked: stop, tell the owner privately at once,
and change nothing until they answer. Do not describe the problem in a pull
request, an issue or a commit message. Preserve evidence: note deployment
versions and times; do not delete logs.

## Afterwards

Run the full [health check](health-check.md). Write a short account for the
owner: timeline in UTC, cause, what was done, what was not verified, and one
or two changes that would have prevented or shortened it. If a runbook was
wrong or missing a step, fix it in the same sitting.

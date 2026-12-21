# Incident response

**Use when:** the site is down, slow or returning errors, or a health check
failed.

**Needs:** AWS CLI, `jq`, `curl`, and the `lsq` helpers from
[CloudWatch Logs](cloudwatch-logs.md). Diagnosis is read-only. Do not
restart, redeploy, roll back or resize anything without the owner's
approval, unless the owner has told you in advance that you may for this
kind of incident.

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

4. **Read the saved queries.** Paste the helpers from
   [CloudWatch Logs](cloudwatch-logs.md) and run its "High-severity first
   look": server errors, client errors and successful requests per five
   minutes, and hourly durations. They show when it started, how big it is
   and whether anything is still being served.

   ```bash
   for q in "5xx by 5min" "4xx by 5min" "2xx by 5min"; do
     echo "== $q"; lsq "$q" "3 hours ago"
   done
   ```

   If there are 5xx, run "Errors and panics" from the same runbook to see
   which operation fails and in which release.
5. **Find the layer** with the table below.

## Find the layer

| Symptom | Likely layer | Check |
| --- | --- | --- |
| DNS does not resolve | DNS or registrar | `dig +short NS linksort.com`, zone listing in [DNS, TLS and email](dns-tls-email.md) |
| TLS error in the browser | Certificate or distribution | Certificate status and dates |
| 502, 503 or 504 with a CloudFront error page | Container not answering, or answering too slowly: the distribution gives up when the server sends nothing for 30 seconds, well before the server's own timeout | Service state, newest deployment state, `2xx by 5min`, slowest requests |
| Marketing page loads, sign-in or any `/api` call fails or hangs | Database | Instance state and status checks; errors and panics; container log for MongoDB errors at start-up |
| 500 on some actions only | Application bug or a provider outage | Sentry, errors and panics, status by route, newest release |
| Users are signed out or get 401 or 403 | Sessions, CSRF or a bad release | Client errors by status, newest release |
| Slow everywhere | Container CPU, database CPU | Metrics below |
| AI features fail, everything else works | Bedrock or the IAM role | Sentry, errors and panics |
| Saving links is slow or content is missing | Extraction providers | Slowest requests, application lines outside requests; the local pass still works without them |

The checks named after queries are in [CloudWatch Logs](cloudwatch-logs.md).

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

Recent container output. This is the fallback for the last few minutes
when CloudWatch is unavailable or the server cannot ship its logs, and the
only place for panic stack traces and for errors from a container that
exits during start-up. Start with the shape, which contains no personal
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

History beyond these few minutes is in CloudWatch Logs; see
[CloudWatch Logs](cloudwatch-logs.md).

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

When the cause is in the code, fix it with
[Debugging a production issue](debugging.md): logs, local reproduction,
fix, end-to-end test, pull request.

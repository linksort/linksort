# Site down

**Use when:** `linksort.com` does not answer, shows a CloudFront error page,
or fails for everyone. For errors, slowness or bugs on a site that is up, use
[Incident response](incident-response.md), which also has the rules on telling
the owner and changing production.

**Needs:** AWS CLI, `jq`, `curl`, `gh`. Finding the cause is read-only.

1. Run checks 1, 2 and 4 of the [health check](health-check.md) and note the
   UTC time. Tell the owner if it is confirmed.
2. See what changed, since most outages follow a change:

   ```bash
   aws lightsail get-container-service-deployments --service-name ls-prod \
     --region us-east-1 --output json |
     jq -c '.deployments[:3][] | {version, state, createdAt, image: .containers.main.image}'
   gh api 'repos/linksort/linksort/commits?per_page=5' \
     --jq '.[] | [.sha[0:8], .commit.committer.date, (.commit.message | split("\n")[0])] | @tsv'
   ```

3. See when it started and whether anything is still being served. Load the
   helpers from [CloudWatch Logs](cloudwatch-logs.md#query-helpers), then:

   ```bash
   for q in "5xx by 5min" "4xx by 5min" "2xx by 5min"; do
     echo "== $q"; lsq "$q" "3 hours ago"
   done
   for q in "Average GET Duration by Hour" "Average Write Duration by Hour"; do
     echo "== $q"; lsq "$q" "24 hours ago"
   done
   ```

   Compare with [what normal looks like](cloudwatch-logs.md#what-normal-looks-like).
   If there are 5xx, run "Errors and panics" from
   [Drilling down](cloudwatch-logs.md#drilling-down) to see which operation
   fails and in which release.

   For a CloudFront 504, also run the
   [slow request queries](incident-response.md#1-find-the-slow-requests-and-the-impact):
   the server can log a 200 after the distribution has given up. A missing row
   does not prove that the server never answered, because logs can be late or
   lost. Check the [container output](#container-output) before concluding that.
4. Find the layer in the table.
5. Take the matching [action](#actions), or ask the owner first where the
   table says so. Tell the owner about every change.

| Symptom | Likely layer | Check |
| --- | --- | --- |
| DNS does not resolve | DNS or registrar | `dig +short NS linksort.com`, zone listing in [DNS, TLS and email](dns-tls-email.md) |
| TLS error in the browser | Certificate or distribution | Certificate status and dates |
| 502, 503 or 504 with a CloudFront error page | Container not answering, or answering too slowly: the distribution gives up when the server sends nothing for 30 seconds, well before the server's own timeout | Service state, newest deployment state, the status and slow request queries in step 3 |
| Marketing page loads, sign-in or any `/api` call fails or hangs | Database | Instance state and status checks; [5xx traces](incident-response.md#backend-5xx); container log for MongoDB errors at start-up |
| 500 on some actions only | Application bug or a provider outage | [Backend 5xx](incident-response.md#backend-5xx) |
| Users are signed out or get 401 or 403 | Sessions, CSRF or a bad release | "Client errors by status" in [CloudWatch Logs](cloudwatch-logs.md), newest release |
| Slow everywhere | Container CPU, database CPU | [Load](#service-state-and-load) |
| AI features fail, everything else works | Bedrock or the IAM role | [Backend 5xx](incident-response.md#backend-5xx) |
| Saving links is slow or content is missing | Extraction providers | [Backend high latency](incident-response.md#backend-high-latency); the local pass still works without them |

## Service state and load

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

## Container output

Recent container output. This is the fallback for the last few minutes
when CloudWatch is unavailable or the server cannot ship its logs, and the
only place for panic stack traces and for errors from a container that
exits during start-up. Start with the shape, which contains no personal
data: requests by status, how many took over ten seconds, and application
log lines by level. A call returns about a thousand lines at most, so keep
the window short.

```bash
aws lightsail get-container-log --service-name ls-prod --container-name main \
  --region us-east-1 \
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
aws lightsail get-container-log --service-name ls-prod --container-name main \
  --region us-east-1 \
  --start-time "$(date -u -d '10 minutes ago' +%FT%TZ)" --output json |
  jq -r '.logEvents[] | .createdAt as $t | .message as $m
    | ($m | fromjson? // null) as $j
    | if ($j | type) == "object"
      then ($j | select(.Status == null) | "\($t) \(.level) \(.message)")
      else ($m | select(test("^(put logs|cleared log)") | not) | "\($t) \(.)") end' |
  cut -c1-200 | tail -30
```

## Actions

| Cause | Action | Ask first? | Runbook |
| --- | --- | --- | --- |
| Bad release | Roll back to the last known-good, compatible image | No. Yes if compatibility is unclear | [Deploy and rollback](deploy-and-rollback.md#roll-back) |
| Bad release, after the rollback | Merge a pull request that reverts the commit | No, if it meets the bug fix conditions. Yes if unproven | [Step 4 of Backend 5xx](incident-response.md#4-fix-review-merge-verify) |
| Container confirmed stuck: it does not answer, while the database and other dependencies are healthy | Create a deployment identical to the active one, which starts a fresh container | No | "Restart the app" in [Configuration and secrets](configuration.md) |
| Container out of CPU for a sustained period | Larger power | Yes | [Deploy and rollback](deploy-and-rollback.md), "Capacity" |
| Database instance stopped or failing status checks | Start or reboot the instance; if it does not recover, rebuild from a snapshot | Yes | Below, then [Database, backups and restore](database-backup-restore.md) |
| Data deleted or damaged | Restore | Yes | [Database, backups and restore](database-backup-restore.md) |
| DNS or certificate | Fix the record | Yes | [DNS, TLS and email](dns-tls-email.md) |
| A provider is down | Usually wait. Extraction can be narrowed by changing `EXTRACTION_PROVIDER` | Yes | [Configuration and secrets](configuration.md) |

Database instance, **changes production, ask the owner first**. Choose one. If
the instance is `stopped`:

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

## Afterwards

Run the full [health check](health-check.md), then follow "Afterwards" in
[Incident response](incident-response.md#afterwards).

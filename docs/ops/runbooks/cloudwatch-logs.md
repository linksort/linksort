# CloudWatch Logs

**Use when:** you need to know what the server did: during an incident, to
follow up a Sentry issue, to confirm a fix after a release, or to answer a
usage question.

**Needs:** AWS CLI v2 with read access to CloudWatch Logs, `jq`, GNU `date`,
bash. Everything here is read-only. Never create, change or delete saved
queries, streams, retention or the log group without the owner's approval.

## How the server logs

- **Group** `linksort-main` in `us-east-1`, 90-day retention. The server
  creates the group if it is missing (`log/sink.go`).
- **One stream per release.** The stream name is the full git SHA in
  `RELEASE` (`log/sink.go`, `cmd/serve/main.go`). A restart of the same
  release writes to the same stream.
- **Shipping.** Only in production mode, which is `PRODUCTION` unset or
  `1`. The server buffers log lines and sends them every five seconds, so
  the newest few seconds may be missing. It also writes everything to the
  container's output, which is what `aws lightsail get-container-log`
  shows. Health checker requests are dropped before they reach CloudWatch.
- **Not in CloudWatch:** the "put logs" and "cleared log buffer"
  housekeeping lines, failures to ship logs, and panic stack traces. Those
  go only to the container output, which
  [Site down](site-down.md#container-output) shows how to read.

Every CloudWatch record is one JSON object. There are three kinds:

| Kind | Fields | Level |
| --- | --- | --- |
| Request record, one per request | `Duration` (milliseconds), `IP`, `Method`, `RequestID`, `Size`, `Status`, `URL`, `UserAgent`, `level`, `time`; `UserID` when the request was authenticated; `MCPTool` for MCP tool calls | `info` |
| Application line | `message`, `level`, `time`; `RequestID` and `UserID` when it was logged during a request | `debug` |
| Step line, one per finished step, since release `edfc6b1` (2026-12-22 UTC) | `Step`, `StepDuration` (milliseconds), `Outcome` (`ok`, `error`, `timeout` or `canceled`), `message`, `level`, `time`; `RequestID` and `UserID` as above; `Background` when the response did not wait for it | `info` |

The steps (`log/step.go`) are the slow parts of saving and summarizing a
link: `page fetch`, `page parsing`, `iframely`, `classification`,
`oembed lookup`, `content provider <name>`, `database transaction` and
`summary model call`. Other requests log steps too: every database
transaction is timed, including those of folder changes, and any request can
log `database <command> <collection>` for a single command that took 100 ms
or more. A step line never says what went wrong or which address was called.

- **Steps overlap.** `page fetch` and `iframely` run at the same time, and
  `database transaction` contains the database commands inside it. Do not add
  the durations up.
- **`Background: true`** marks work that goes on after a link is saved, such as
  gathering its text. The user does not wait for it. Its lines can come before
  or after the request record, so leave them out when you ask why a response
  was slow.

How problems appear:

- **A 5xx response from an API handler** (`payload.ReportError`) writes an
  application line whose `message` is the error chain, such as
  `handler.CreateLink: controller.CreateLink: ...`, with the request's
  `RequestID`. It also goes to Sentry, where the error text starts with
  `RequestID=<id>`. Note that this line has level `debug`, not `error`.
- **A recovered panic** (`middleware.WithPanicHandling`) becomes a 500
  whose application line has the panic value as the `message`, with no
  operation in front, and sends Sentry an event with the stack. In the logs
  the stack trace is only in the container output.
- **A 4xx response from a handler error** also writes a `debug` line with
  the error chain. The 404 and 405 for an unknown API route have none.
  A 499 means the client went away before the answer; it is not a failure.
- **A 5xx from the front-end handler** (`handler/frontend`: static files
  and the app shell) writes its error as an application line too, but
  with no `package.Function` operation in front, and does not go to
  Sentry.
- **`log.Alarm`** (no request) writes level `error`. **`log.Fatal`** writes
  level `fatal` and exits at once, usually before the line is shipped, so a
  container that dies during start-up leaves its error only in the
  container output. Neither level appeared in the 90 days before
  2026-12-21.

So to find errors, start from requests with `Status >= 500` and read the
application lines with the same `RequestID`; filtering on `level` alone
misses them. Look for the last application line that is neither a step line
(`Step`) nor background work (`Background`). A failed step says only that it
failed, and other lines can come before the error, so neither the first nor
the very last `message` is reliable. The access record (the one with a
`Status`) carries no message. Every response carries the ID in its
`X-Request-Id` header, which is how a user report or a local reproduction
connects to a record.

## Privacy

Logs hold personal data: IP addresses, user agents, the URLs of requests
(which include search terms), user IDs, and in error messages sometimes
saved URLs or email addresses.

- Aggregate first: counts, percentiles, routes, operation names. Most
  questions never need a single record, and the queries below are written
  that way.
- When you must read records, select only the fields you need (`display` or
  `fields`), never `@message`, and never `IP`, `UserAgent` or the full `URL`
  unless that field is the question.
- `lsq_trace` and two queries below (alarm lines, application lines outside
  requests) print `message` text, cut to a fixed length. Run them for
  the request or window you are investigating, not across the board.
- What a query prints stays in your shell and your private notes. Never
  paste records, messages, request IDs or user IDs into a pull request,
  issue, commit or chat. Summarize instead: "28 failed link saves between
  14:05 and 14:20 UTC, all from `controller.CreateLink`, release
  `0123abcd`."

## Query helpers

Load these three functions into your shell from the repository root:

```bash
source <(sed -n '/^# lsq_run /,/^```$/{/^```$/!p;}' docs/ops/runbooks/cloudwatch-logs.md)
```

`lsq` looks the saved query up by name each time, so it follows edits made in
the console. `lsq_run` takes any query text. `lsq_trace` prints every event of
one request with its timing. All take an optional start and end in any form
GNU `date -d` accepts and default to the last three hours (seven days for
`lsq_trace`). They print a table on standard output, and the row count and scan
size on standard error. They return non-zero when the name is unknown, a call
fails or the query has not finished in three minutes.

```bash
# lsq_run '<query text>' [start] [end]   (GNU date strings, default last 3 hours)
lsq_run() {
  local q=$1 start=${2:-3 hours ago} end=${3:-now} id out st deadline=$((SECONDS + 180))
  id=$(aws logs start-query --region us-east-1 --log-group-name linksort-main \
    --start-time "$(date -u -d "$start" +%s)" --end-time "$(date -u -d "$end" +%s)" \
    --query-string "$q" --query queryId --output text) || return 1
  while :; do
    out=$(aws logs get-query-results --region us-east-1 --query-id "$id" --output json) || return 1
    st=$(jq -r .status <<<"$out")
    case $st in
      Complete) break ;;
      Scheduled|Running)
        if ((SECONDS > deadline)); then
          echo "gave up after 3 minutes; query $id may still be running" >&2; return 1
        fi
        sleep 2 ;;
      *) echo "query ended as $st" >&2; return 1 ;;
    esac
  done
  jq -r '[.results[] | map(select(.field != "@ptr") | {key: .field, value: (.value | gsub("\\s*\n\\s*"; " "))})
      | from_entries] as $rows
    | (reduce ($rows[] | keys_unsorted[]) as $f ([];
        if index([$f]) then . else . + [$f] end)) as $h
    | select($h | length > 0)
    | ([$h] + [$rows[] | [$h[] as $k | (.[$k] // "-")]]) as $t
    | [range($h | length) as $i | [$t[][$i] | length] | max] as $w
    | $t[] | [range($h | length) as $i | .[$i] + " " * ($w[$i] - (.[$i] | length))]
    | join("  ")' <<<"$out" || return 1
  jq -r '"\(.results | length) rows; \(.statistics.recordsMatched | floor) of \(.statistics.recordsScanned | floor) records matched, \(.statistics.bytesScanned / 1e6 | floor) MB scanned"
    + if (.results | length) >= 10000 then "\nWARNING: 10,000 rows is the limit; narrow the window or aggregate" else "" end' <<<"$out" >&2
}

# lsq '<saved query name>' [start] [end]
lsq() {
  local defs q
  defs=$(aws logs describe-query-definitions --region us-east-1 \
    --query-definition-name-prefix "$1" --output json) || return 1
  q=$(jq -r --arg n "$1" '.queryDefinitions[] | select(.name == $n) | .queryString' <<<"$defs")
  [ -n "$q" ] || { echo "no saved query named '$1'" >&2; return 1; }
  lsq_run "$q" "${2:-3 hours ago}" "${3:-now}"
}

# lsq_trace <RequestID> [start] [end]   (default last 7 days)
# Every event of one request: ms since the request began, ms since the previous
# event, then the event. The row with a status is the end of the request. Rows
# after it, and rows marked [background], are work the response did not wait for.
lsq_trace() (
  set -o pipefail  # a failed query must not look like an empty trace
  [[ $1 =~ ^[a-z0-9]{20}$ ]] || { echo "not a request ID: '$1'" >&2; return 1; }
  lsq_run "filter RequestID = \"$1\"
| sort @timestamp asc, Status asc
| display @timestamp, coalesce(Duration, \"-\") as ms, coalesce(Status, \"-\") as status,
    coalesce(Background, \"-\") as bg, coalesce(message, concat(Method, \" request ended\")) as event" "${2:-7 days ago}" "${3:-now}" |
    awk 'NR == 1 { next }
      { split($2, c, ":"); t[NR] = (c[1] * 3600 + c[2] * 60 + c[3]) * 1000
        if (NR > 2 && t[NR] < t[2]) t[NR] += 86400000
        if ($3 != "-") start = t[NR] - $3
        status[NR] = $4; bg = ($5 == "-" ? "" : "[background] ")
        $1 = $2 = $3 = $4 = $5 = ""; sub(/^ +/, ""); event[NR] = bg substr($0, 1, 200) }
      END { if (NR < 2) exit
        if (start == "") { start = t[2]; print "no end record: offsets count from the first event" }
        printf "%8s %8s  %-6s  %s\n", "at_ms", "gap_ms", "status", "event"
        for (i = 2; i <= NR; i++) {
          printf "%8d %8d  %-6s  %s\n", t[i] - start, t[i] - (i > 2 ? t[i-1] : start), status[i], event[i] } }'
)
```

```bash
lsq "5xx by 5min"
lsq "2xx by 5min" "2026-12-21 14:00 UTC" "2026-12-21 16:00 UTC"
```

To list the saved queries and read their text:

```bash
aws logs describe-query-definitions --region us-east-1 --output json |
  jq -r '.queryDefinitions[] | "## \(.name)\n\(.queryString)\n"'
```

A query that finds nothing prints no table and `0 rows`, and returns zero. A
failed one prints an error instead and returns non-zero. "Records
matched" counts the records that passed the filters, not the rows printed.
A time bin with no matching records has no row at all; it does not show as
zero. The saved queries do not sort their output: bins usually arrive
newest first, but read the timestamps rather than rely on the order. A
result stops at 10,000 rows; the helper warns when it gets there.

Logs Insights is billed by the amount of data scanned. On 2026-12-21 the
whole group was about 150 MB for 90 days, a seven-day scan read about 10 MB
and a query over the full 90 days took up to a minute, so cost is not a
reason to narrow a window.

## Saved queries

All 13 saved queries target `linksort-main`. Checked on 2026-12-21.

| Name | Answers | Reach for it |
| --- | --- | --- |
| `5xx by 5min` | Server errors per five minutes | First, in any incident |
| `4xx by 5min` | Client errors per five minutes | Sign-in or API failures; bot scans also land here |
| `2xx by 5min` | Successful requests per five minutes | Is traffic being served at all |
| `Average GET Duration by Hour` | Mean read latency per hour | "The site is slow" |
| `Average Write Duration by Hour` | Mean latency of `POST`, `PUT`, `PATCH`, `DELETE` per hour | Saves or edits are slow. Swamped by assistant chats, see below |
| `Average POST Duration by Hour` | Mean `POST` latency per hour | Saving links, signing in |
| `Average PUT Duration By Hour` | Mean `PUT` latency per hour | Assistant replies (`PUT /api/conversations/...`) |
| `Average PATCH Duration by Hour` | Mean `PATCH` latency per hour | Editing links, folders, the account |
| `Average DELETE Duration by Hour` | Mean `DELETE` latency per hour | Deletes. Rare, often no rows |
| `Links Saved by Hour` | `POST` to a `/api/links` URL with 201, per hour | Did saving stop. Also counts new highlights, see below |
| `Unique Users Who Saved Links Count` | Distinct users with a 201 on `POST /api/links` | Usage |
| `Users Created` | Sign-ups (`POST /api/users` with 201) | Usage, or whether sign-up works |
| `Unique Users Count` | Distinct `UserID` values in the window | Usage. Counts authenticated users only |

Caveats:

- The duration queries average per hour. One assistant chat or slow page
  fetch moves the hourly mean by seconds, so use them to see a trend, then
  the percentiles below to see whether it is real.
- `Links Saved by Hour` matches any URL containing `/api/links`, so a new
  highlight (`POST /api/links/<id>/highlights`, also 201) counts as a saved
  link. It overcounts by a few percent. `Unique Users Who Saved Links Count`
  matches the exact path.
- The status queries match `Status` against a pattern such as `/5\d{2}/`,
  which works because every status has three digits.

## What normal looks like

From the week before 2026-12-21:

- **`5xx by 5min`** is normally empty: about 120 server errors in 90 days,
  many of them bots. More than one or two in a bin is an incident.
- **`2xx by 5min`** has rows in every bin, with a median of about 6. Missing
  bins mean nothing was served or nothing was logged.
- **`4xx by 5min`** is bursty, mostly 404s from scanners. A burst alone is not
  an incident. A rise in 401 or 403 with users reporting sign-outs is.
- **Durations** by route are in
  [Incident response](incident-response.md#backend-high-latency).

## Drilling down

The queries for failing requests, slow requests, customer impact and
single-request traces are in [Incident response](incident-response.md). These
cover other questions. Each was run on 2026-12-21. Set the window to the
incident.

**Errors and panics.** Requests that ended in 5xx, counted by the operation
at the head of the last application message and by release. Step lines and
background work are left out so that they cannot hide the error.

```bash
lsq_run 'filter ispresent(RequestID) and !ispresent(Step) and !ispresent(Background)
| stats max(Status) as status, latest(message) as last_message,
    latest(@logStream) as stream, min(@timestamp) as t by RequestID
| filter status >= 500
| parse last_message /^(?<chain>[A-Za-z]+\.[A-Za-z]+):/
| stats count() as n, min(t) as first_seen, max(t) as last_seen
    by coalesce(chain, "(none)") as op, ispresent(last_message) as has_message,
    substr(stream, 0, 8) as release
| sort n desc' "24 hours ago"
```

Read the `op` and `has_message` columns together:

| `op` | `has_message` | Meaning |
| --- | --- | --- |
| an operation such as `handler.CreateLink` | 1 | An error returned by that handler |
| `(none)` | 1 | A message without a `package.Function:` operation in front: a recovered panic, an error from the front-end handler, or another line logged last. Read one of these requests, and look at the route with "Status by route", to tell which |
| `(none)` | 0 | Nothing was logged for the request besides the access record |

Lines logged at `error` or `fatal`, which come from `log.Alarm` and
`log.Fatal` outside a request (start-up, shutdown):

```bash
lsq_run 'filter level in ["error", "fatal", "panic"]
| fields @timestamp, level, substr(message, 0, 120) as message
| sort @timestamp desc
| limit 20' "7 days ago"
```

**Latency percentiles** per five minutes:

```bash
lsq_run 'filter ispresent(Status)
| stats count() as n, pct(Duration, 50) as p50, pct(Duration, 95) as p95,
    max(Duration) as max by bin(5m)' "3 hours ago"
```

**Status by route.** Which part of the API is failing. IDs are cut off with
the third path segment, so `/api/links/<id>` counts as `/api/links`:

```bash
lsq_run 'filter ispresent(Status)
| parse URL /^(?<route>\/[^\/?]*\/?[^\/?]*)/
| stats count() as n, sum(Status >= 500) as s5xx,
    sum(Status >= 400 and Status < 500) as s4xx, pct(Duration, 95) as p95
    by Method, route
| sort n desc
| limit 25' "24 hours ago"
```

**Client errors by status.** Tells sign-in trouble (401, 403) from scanner
noise (404):

```bash
lsq_run 'filter Status >= 400 and Status < 500
| stats count() as n by Status, bin(5m) as bin
| sort bin desc, n desc' "3 hours ago"
```

**One release.** List the newest streams, then limit a query to one of
them. Use this to compare a release with the one before it.

```bash
aws logs describe-log-streams --region us-east-1 --log-group-name linksort-main \
  --order-by LastEventTime --descending --max-items 5 --output json |
  jq -r '.logStreams[] | [.logStreamName, (.firstEventTimestamp / 1000 | todate),
    (.lastEventTimestamp / 1000 | todate)] | @tsv'
```

The last event time in that list can lag by an hour or so, and the list is
ordered by last event, not by deployment: after a rollback an older SHA is
on top. "Verify a release" in [Deploy and rollback](deploy-and-rollback.md)
shows what is deployed now. Choose the release yourself and put its full
40-character SHA in `SHA`:

```bash
SHA='<full release SHA>'
[[ $SHA =~ ^[a-f0-9]{40}$ ]] &&
  lsq_run "filter @logStream = \"$SHA\" and ispresent(Status)
| stats count() as n by bin(1h) as hour, Status >= 500 as is5xx
| sort hour desc" "24 hours ago"
```

**Application lines by level**, inside and outside requests:

```bash
lsq_run 'filter !ispresent(Status) and !ispresent(Step)
| stats count() as n by level, ispresent(RequestID) as in_request' "7 days ago"
```

Then read the ones outside requests (start-up), which is where index
migrations show up. Before release `edfc6b1`, failures while gathering a saved
link's text were logged here too; they now carry the request's ID:

```bash
lsq_run 'filter !ispresent(Status) and !ispresent(Step) and !ispresent(RequestID)
| fields @timestamp, level, substr(message, 0, 100) as message
| sort @timestamp desc
| limit 20' "24 hours ago"
```

## Watching live

`aws logs tail` follows new records as they arrive, which Insights cannot.
Project each record to non-personal fields as it goes by. Add `--follow` to
keep watching, for example while a release rolls out:

```bash
aws logs tail linksort-main --region us-east-1 --since 10m --format short |
  jq -Rr 'sub("^\\S+ "; "") | fromjson? | select(.Status != null)
    | "\(.time) \(.Status) \(.Method) \(.Duration | floor)ms"'
```

For the last few minutes before CloudWatch has them, or when CloudWatch
itself is unavailable, use the container log commands in
[Site down](site-down.md#container-output).

## Changes that need approval

Saving, editing or deleting a saved query, changing retention, and deleting
streams or the group. Add a new saved query in the console only after the
owner agrees, then add it to the table above.

## Verify

`lsq "2xx by 5min" "30 minutes ago"` returns rows ending within the last
five or ten minutes. If it does not while the site answers and has
visitors, the server is not shipping logs: check the container log for
`failed to put logs`.

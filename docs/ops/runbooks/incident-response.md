# Incident response

**Use when:** production returns errors, is slow, shows a bug, or is down.

**Needs:** AWS CLI, `jq`, bash, a checkout of this repository. Finding the
cause is read-only.

| What you see | Go to |
| --- | --- |
| Requests fail with a 5xx, or a `backend` issue in Sentry | [Backend 5xx](#backend-5xx) |
| Requests succeed but take too long | [Backend high latency](#backend-high-latency) |
| A page looks or behaves wrong, or a `frontend` issue in Sentry | [Frontend bug](#frontend-bug) |
| `linksort.com` does not answer at all, or shows a CloudFront error page | [Site down](site-down.md) |
| Signs of unauthorized access or a leaked secret | [Suspected security incident](#suspected-security-incident) |

Three rules for all of them:

- **Tell the owner as soon as you confirm that users are affected:** what is
  failing, since when, and what you are checking next. Do not wait for the
  cause.
- **Act on ordinary problems, then tell the owner.** Merging a proven bug fix,
  rolling back to a known-good, compatible image and restarting a confirmed
  stuck app do not wait for approval. Tell the owner about every production change you make. Ask first
  for risky actions, such as anything on the database, capacity or settings
  ([rule 1](../README.md#rules-for-agents)).
- **Keep user data out of chats and pull requests.** Share counts, routes and
  times, not log lines, request IDs or user IDs
  ([privacy rules](cloudwatch-logs.md#privacy)).

The Engineer is responsible for detecting 5xx errors and high latency in
production, finding the root cause, and developing, merging and verifying the
fix. The Reviewer reviews the fix independently. Anyone else who notices a
problem hands the findings to the Engineer.

Load the query helpers once per shell, from the repository root:

```bash
source <(sed -n '/^# lsq_run /,/^```$/{/^```$/!p;}' docs/ops/runbooks/cloudwatch-logs.md)
```

The queries below cover the usual questions. Change the time window at the
end of each one to fit the incident. When they do not answer yours, write
your own with `lsq_run`; [CloudWatch Logs](cloudwatch-logs.md) lists the
fields and more examples.

## Backend 5xx

### 1. Find the failing requests and the impact

How many requests failed, and how many customers were affected:

```bash
lsq_run 'filter Status >= 500
| stats count() as requests, count_distinct(UserID) as customers,
    sum(!ispresent(UserID)) as signed_out_requests,
    min(@timestamp) as first_seen, max(@timestamp) as last_seen' "24 hours ago"
```

The same, by route:

```bash
lsq_run 'filter Status >= 500
| parse URL /^(?<route>\/[^\/?]{0,30}(\/[^\/?]{0,30})?)/
| stats count() as requests, count_distinct(UserID) as customers,
    min(@timestamp) as first_seen, max(@timestamp) as last_seen by Method, route
| sort customers desc, requests desc
| limit 20' "24 hours ago"
```

The request IDs, newest first:

```bash
lsq_run 'filter Status >= 500
| parse URL /^(?<route>\/[^\/?]{0,30}(\/[^\/?]{0,30})?)/
| sort @timestamp desc
| display @timestamp, RequestID, Method, route, Status, Duration,
    ispresent(UserID) as signed_in, substr(@logStream, 0, 8) as release
| limit 20' "24 hours ago"
```

`customers` counts signed-in users only. Signed-out failures cannot be tied
to a person, so report them as requests. Many of them are bots asking for
files that do not exist, but check any on `/`, `/oauth` or `/api`.

No rows while users see a 502, 503 or 504 does not prove that the server never
answered. The distribution gives up after 30 seconds of silence, and the
server may still log a 200 later, so look for
[slow requests](#1-find-the-slow-requests-and-the-impact) too. Logs can also
be late or missing. Continue with [Site down](site-down.md).

### 2. Pull the whole trace

Take one or more of the request IDs. A Sentry `backend` event usually has one
at the start of its error text (`RequestID=<id>`). Panic events may not: match
those to a request in the list above by time, release and route.

```bash
lsq_trace '<RequestID>' "7 days ago"
```

This prints every event logged for that request, in order. The error is
usually the last line before `request ended` that is neither a step
(`... took 12 ms (error)`) nor marked `[background]`. It names the operations
it passed through, such as `handler.CreateLink: controller.CreateLink: ...`, which tells
you where to look in the code. For a panic, the stack is in Sentry.

If the failures began with a release, compare it with the one before:
`git log --oneline <old SHA>..<new SHA>`.

### 3. Reproduce it in the codebase

If possible, turn what the trace shows into a failing test, with made-up
data. [Debugging](debugging.md#2-reproduce-it-locally) has the setup and the
commands. If you cannot reproduce it, say so and record what you tried. The
fix then needs the owner's approval before it is merged.

### 4. Fix, review, merge, verify

1. The Engineer develops the fix and opens a pull request
   ([Debugging](debugging.md#3-develop-the-fix), steps 3 to 5). It shows how
   the issue was reproduced and that the fix works: the same test or steps
   fail before it and pass after it.
2. The Engineer asks the Reviewer, who did not write it, to review it.
3. When the Reviewer gives GREEN and CI has passed, the Engineer merges that
   exact revision, after going through
   [Before merging](deploy-and-rollback.md#before-merging). A new commit needs
   a new GREEN. Tell the owner; do not wait for an answer.
4. The Engineer confirms that the fix is deployed and the error has stopped
   ([Verify a release](deploy-and-rollback.md#verify-a-release)).

If users are failing right now and the cause is a new release, the Engineer
[rolls it back](deploy-and-rollback.md#roll-back) to a known-good, compatible
image while the fix is being made, and tells the owner. If compatibility is
unclear, ask the owner first.

## Backend high latency

### 1. Find the slow requests and the impact

Requests over one second, by route. Assistant replies (`PUT
/api/conversations/...`) are left out because they stream for several seconds
by design:

```bash
lsq_run 'filter Duration > 1000
    and not (Method = "PUT" and URL like /^\/api\/conversations\//)
| parse URL /^(?<route>\/[^\/?]{0,30}(\/[^\/?]{0,30})?)/
| parse URL /^\/api\/links\/[^\/?]+(?<link_action>\/[a-z]+)/
| stats count() as slow, count_distinct(UserID) as customers,
    max(Duration) as max_ms, min(@timestamp) as first_seen,
    max(@timestamp) as last_seen
    by Method, route, coalesce(link_action, "-") as action
| sort customers desc, slow desc
| limit 20' "24 hours ago"
```

`action` separates saving a link (`POST /api/links`, `-`) from summarizing one
(`/summarize`), which waits for a model.

The request IDs, slowest first:

```bash
lsq_run 'filter Duration > 1000
    and not (Method = "PUT" and URL like /^\/api\/conversations\//)
| parse URL /^(?<route>\/[^\/?]{0,30}(\/[^\/?]{0,30})?)/
| sort Duration desc
| display @timestamp, RequestID, Method, route, Status, Duration,
    ispresent(UserID) as signed_in, substr(@logStream, 0, 8) as release
| limit 20' "24 hours ago"
```

Is it still going on, and is it worse than before? Look at one route over
time, starting well before the problem:

```bash
lsq_run 'filter Method = "POST" and URL = "/api/links"
| stats count() as requests, sum(Duration > 1000) as slow,
    pct(Duration, 50) as p50, pct(Duration, 95) as p95 by bin(1h) as hour
| sort hour desc' "3 days ago"
```

Normal values, from the 30 days before 2026-12-22, in milliseconds:

| Route | p50 | p95 | Why |
| --- | --- | --- | --- |
| `GET /api/links` | 3 | 14 | Database only |
| `GET /api/conversations` | 2 | 7 | Database only |
| `POST /api/links` | 580 | 2,100 | Saving fetches the page being saved |
| `POST /api/links/<id>/summarize` | 2,600 | 4,100 | Waits for the summary model |
| `PUT /api/conversations/...` | 3,600 | 10,800 | Streams an assistant reply |

The distribution gives up when the server sends nothing for 30 seconds, so a
request over 30,000 ms probably reached the user as a 504 even if the log says
200.

### 2. Pull the whole trace

```bash
lsq_trace '<RequestID>' "7 days ago"
```

### 3. Find where the time went

`at_ms` is the time since the request began and `gap_ms` the time since the
previous event. The largest `gap_ms` shows the interval in which most of the
time went: between the previous line and the one it is printed on. Several
operations can run in that interval, so read the code between the two events
before naming one as the cause.

Saving or summarizing a link logs a line as each step finishes, such as
`page fetch took 850 ms (ok)`. The step began that long before its line, and
steps can overlap, so compare the durations rather than adding them up. Ignore
rows marked `[background]` and rows after `request ended`: the response did not
wait for them ([step lines](cloudwatch-logs.md#how-the-server-logs)).

To see which step is usually slow, across all requests:

```bash
lsq_run 'filter ispresent(Step) and !ispresent(Background)
| stats count() as n, sum(Outcome != "ok") as not_ok,
    pct(StepDuration, 50) as p50, pct(StepDuration, 95) as p95,
    max(StepDuration) as max_ms by Step
| sort p95 desc' "7 days ago"
```

`database <command>` steps are logged only from 100 ms, so their percentiles
describe slow commands, not all of them.

If the trace contains only the access record, it cannot tell you which step
was slow. Then compare:

- **One route is slow:** read its handler for calls that leave the process.
  Saving a link waits for the page's own site.
- **Every route is slow, even `GET /api/users`:** check the
  [load on the server and database](site-down.md#service-state-and-load).
- **It began with a release:** compare the two releases as in Backend 5xx.

Say when the source is an inference and not something the trace shows.

### 4. Tell the owner, then act or ask

High latency usually comes from a dependency, and often there is little to do
but wait. Tell the owner the impact, the likely source and how sure you are.
Then:

- **A dependency is slow:** report it and keep watching.
- **A bug in our code:** follow
  [step 4 of Backend 5xx](#4-fix-review-merge-verify).
- **The database or server is overloaded:** this may need a risky action, such
  as adding a MongoDB node. Write a short proposal with the change and its
  risk, and **wait for the owner's approval**.

If it has stopped, report what you found and leave production alone.

## Frontend bug

### 1. Reproduce the behavior

If possible, reproduce it on `https://linksort.com` with a test account. Note
the page, the steps, the browser, and what you expected. The Sentry `frontend`
issue, if there is one, has the stack, browser and release.

Keep the browser's network panel open. If an `/api` call fails or is slow, copy
its `X-Request-Id` response header, pull the trace with `lsq_trace`, and
continue with the matching backend flow.

### 2. Reproduce it in the codebase

If possible, run the web app locally (`AGENTS.md`, "Development Commands"),
repeat the steps with made-up data, and capture the bug in a failing test.

### 3. Fix, review, merge, verify

Follow [step 4 of Backend 5xx](#4-fix-review-merge-verify). CI does not run
the frontend tests, so run them yourself and put the result in the pull
request:

```bash
(cd frontend && CI=true yarn test && yarn build)
```

The Engineer repeats the steps from step 1 on the live site.

## Suspected security incident

Unexpected deployments, unfamiliar images, configuration names you did not
add, or signs that a secret leaked: stop, tell the owner privately at once,
and change nothing until they answer. Do not describe the problem in a pull
request, an issue or a commit message. Preserve evidence: note deployment
versions and times; do not delete logs.

## Afterwards

Check that the problem has stopped, then write a short account for the owner:
timeline in UTC, customers and requests affected, cause, what was done, what
was not verified, and one or two changes that would have prevented or
shortened it. If this runbook was wrong or missing a query, fix it in the same
sitting.

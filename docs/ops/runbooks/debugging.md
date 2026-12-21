# Debugging a production issue

**Use when:** production does something wrong and the cause is in the code:
a Sentry issue, a rise in 5xx, a user report, or the follow-up to an
incident once service is restored.

**Needs:** AWS CLI with read access to CloudWatch Logs, `jq`, Sentry, Go
and a local MongoDB replica set as described in `AGENTS.md`, Node 20 and
Yarn for front-end changes, and `gh`. Nothing here changes production.
The runbook ends with an open pull request. `AGENTS.md` says not to push
without approval, so the owner must have asked for the fix or given
standing approval to open pull requests. Merging deploys and needs its own
approval, each time.

If users are affected right now, follow
[Incident response](incident-response.md) first. A rollback restores
service faster than a fix; this runbook is how the fix gets made.

Always work in this order:

1. Read the logs in CloudWatch, and the Sentry issue if there is one.
2. Reproduce the issue locally.
3. Develop the fix.
4. Test end to end.
5. Cut a pull request.

## 1. Read the logs

Establish four facts before you touch code: what failed, when, in which
release, and for which request.

From Sentry, when there is an issue: the release (the git SHA), the first
and last time it was seen, the event count, and the `RequestID=<id>` at
the start of a backend event's error text.

From CloudWatch, paste the helpers from
[CloudWatch Logs](cloudwatch-logs.md) into your shell and start with the
saved query, over a window that reaches back before the first report:

```bash
lsq "5xx by 5min" "24 hours ago"
```

Then run two drill-downs from that runbook over the same window:

1. "Errors and panics" counts the failures by operation and release, and
   shows when each was first and last seen. It also separates handler
   errors from messages without an operation, such as panics.
2. "One request" prints everything logged for one `RequestID`. The error
   chain, or the panic value, is in the last application line (a row with
   a `message`), not in the access record.

For slowness rather than errors, use "Latency percentiles" and "Slowest
requests" instead.

If it started with a release, list what that release changed. Put the
release's SHA and the previous one in `NEW` and `OLD`; "One release" in
the same runbook lists the streams, which are named after the SHAs.

```bash
NEW='<release SHA>' OLD='<previous release SHA>'
git fetch origin && git log --oneline "$OLD..$NEW"
```

Write down what you learned in your own words: the route, the operation
in the error chain, the first and last time, the release, how many
requests. Keep the request IDs and messages in your private notes; they
stay out of pull requests, issues and chats ([privacy
rules](cloudwatch-logs.md#privacy)).

## 2. Reproduce it locally

Run the server and tests on your machine as `AGENTS.md` describes
("Backend Development", "Testing"): a local MongoDB replica set and
`PRODUCTION=0`. With `PRODUCTION=0` the server logs to the terminal in the
same fields as production (`RequestID`, `Status`, `Duration`, `message`)
and sends nothing to CloudWatch.

Never point local code or tests at production: no production
`DB_CONNECTION`, no production API tokens, no copies of user data. `go test`
drops the database named `test`, which is the name of the production
database and of your local one, so do not keep anything you need in the
local database you test against, and create your fixtures again after
each test run. Rebuild the failing input with synthetic
values (`example.com` addresses, made-up URLs and titles).

Aim for a failing test first. Most server bugs are reproducible in
`integ/` with the helpers in `testutil/`: `NewUser`, `NewLink` and
`NewFolder` create data, `HandlerWith` swaps a dependency for one that
misbehaves, `CaptureAlarms` records what would go to Sentry, and
`Bedrock().SetScript` scripts the assistant. `integ/cancel_test.go` shows a
test that forces an error and checks the status and the alarm. Run one test
by name:

```bash
go test ./integ/ -run '^TestCreateLink$' -count=1 -v
```

When the bug needs the running server, start it and replay the request.
This signs up a local user, takes its API token and saves a link with the
same request the browser extension sends. Adjust the last request to the
one that failed. It stops if sign-up fails. For the last request it only
prints the request ID and the HTTP status; it does not check the status,
so compare it with what you expect (201 for this example).

```bash
(
  set -euo pipefail
  B=http://localhost:8080
  CSRF=$(curl -fsS -D - -o /dev/null -X DELETE -H 'X-Csrf-Token: x' "$B/api/users/sessions" |
    tr -d '\r' | awk -F': ' 'tolower($1) == "x-csrf-token" {print $2}')
  test -n "$CSRF"
  TOKEN=$(curl -fsS -X POST "$B/api/users" -H "X-Csrf-Token: $CSRF" \
    -H 'Content-Type: application/json' \
    -d "$(jq -n --arg e "repro-$(date +%s%N)@example.com" \
      '{email: $e, firstName: "Repro", password: "local-only-password"}')" |
    jq -er '.user.token | select(length > 0)')
  curl -sS -o /dev/null -D - -w 'status %{http_code}\n' -X POST "$B/api/links" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d '{"url":"https://example.com/","title":"Example"}' |
    tr -d '\r' | awk 'tolower($1) == "x-request-id:" || $1 == "status"'
)
```

The `X-Request-Id` it prints matches the `RequestID` in the server's
output, as in production. If you cannot reproduce it, say so and record
what you tried; do not guess at a fix.

## 3. Develop the fix

Work on a branch cut from the current `main`:

```bash
BRANCH=fix/short-name
git fetch origin && git switch -c "$BRANCH" origin/main
```

- Make the smallest change that removes the cause, not the symptom. Turning
  a 500 into a 400 is a fix only when the client really sent something
  wrong.
- Use the existing helpers: `errors.E` with an `errors.Op` for error
  chains, `payload.WriteError` for responses, `payload.Valid` for input.
  Keep the error chain informative, because it is what the next person
  reads in CloudWatch and Sentry, but never put tokens, passwords or user
  content in it.
- Keep released clients working. The browser extension and older iOS
  versions call the API and update on the stores' schedule (`AGENTS.md`,
  "Working across components").
- Fix unrelated problems you find in a separate branch, or report them.

## 4. Test end to end

The test from step 2 must fail before the fix and pass after it. Then run
everything the change touches:

```bash
git diff --name-only -z --diff-filter=ACMR origin/main -- '*.go' | xargs -0 -r gofmt -l
go build ./... && go vet ./... && go test ./...
```

When `frontend/` changed, run its tests and build. CI does not run them.

```bash
(cd frontend && CI=true yarn test && yarn build)
```

Then exercise the real flow against the local server: the request from
step 2, and the screens that use it in the web app (`yarn start` in
`frontend/`, as `AGENTS.md` describes). If the API contract changed, check
the requests of the clients listed in `AGENTS.md` against the local
server. The released extension and iOS app talk only to production, so do
not test with them. Note anything you could not test.

## 5. Cut a pull request

Commit with the conventions in `AGENTS.md` and write the body to a file
outside the repository. Pushing needs the owner's approval, as said at the
top: do not push until the owner has asked for this fix or given standing
approval. Then push the branch and open the pull request:

```bash
git push -u origin HEAD
gh pr create --base main --title 'backend: <imperative summary>' --body-file /tmp/pr.md
```

The body says:

- **Cause:** what went wrong and why, in plain words.
- **Fix:** what changed and why that is the right place.
- **Evidence:** the test that failed before and passes now, the commands
  you ran and their results, and the local flow you exercised.
- **Impact:** the affected route and time range, and counts ("about 30
  failed saves over two days"), not records.
- **Not tested:** anything you could not verify.

Never include log lines, request IDs, user data, user IDs or saved URLs.
Leave out security details too: report those to the owner privately
(rule 2 in [the operations guide](../README.md)).

Wait for the `ci/circleci: test` status. Merging to `main` deploys to
production and needs the owner's yes for that pull request. Follow "Before
merging" in [Deploy and rollback](deploy-and-rollback.md).

## After the merge

Confirm the release with "Verify a release" in
[Deploy and rollback](deploy-and-rollback.md). Then check that the error
stopped: run `lsq "5xx by 5min"` and "Errors and panics" from
[CloudWatch Logs](cloudwatch-logs.md) over a window that covers both
releases.

The operation you fixed must not appear under the new release.
A rare error needs a longer wait before you can call it fixed: compare
with how often it happened before. Mark the Sentry issue resolved in that
release, and tell the owner what was fixed and how you verified it.

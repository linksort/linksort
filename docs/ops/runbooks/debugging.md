# Debugging a production issue

**Use when:** the cause of a production problem is in the code and you need
the commands to reproduce, fix and ship it. [Incident
response](incident-response.md) says which steps to take for a 5xx, slowness
or a frontend bug; this runbook has the detail for the coding steps.

**Needs:** Go and a local MongoDB replica set as described in `AGENTS.md`,
Node 20 and Yarn for frontend changes, and `gh`. Nothing here changes
production until the merge.

## 1. Read the logs

Follow steps 1 and 2 of the matching flow in [Incident
response](incident-response.md). Before you touch code, know what failed,
when, in which release, and for which request.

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
outside the repository. Then push the branch and open the pull request:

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

Ask the Reviewer to review it. The Engineer merges a bug fix without waiting
for the owner when the issue was reproduced, the evidence shows that the fix
works, the Reviewer gave GREEN on that exact revision, and
`ci/circleci: test` has passed. The merge deploys to production, so follow
"Before merging" in [Deploy and rollback](deploy-and-rollback.md), then tell the
owner and ask the Operator to verify the release. If you could not reproduce
the issue, ask the owner before merging (rule 1 in [the operations
guide](../README.md)).

## After the merge

Confirm the release with "Verify a release" in
[Deploy and rollback](deploy-and-rollback.md). Then check that the error
stopped: run the 5xx queries from [Incident
response](incident-response.md#backend-5xx) over a window that covers both
releases.

The operation you fixed must not appear under the new release.
A rare error needs a longer wait before you can call it fixed: compare
with how often it happened before. Mark the Sentry issue resolved in that
release, and tell the owner what was fixed and how you verified it.

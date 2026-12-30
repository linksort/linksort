# AGENTS.md

This file provides guidance to Claude Code and other AI agents when working with code in this repository.

## Commits

Use `<component>: <imperative summary>` for new commits, for example
`ios: fix share sheet layout`. Use `backend` (Go, API, MCP), `web` (React),
`ios` (app, Kit and extensions), `ext` (browser extension), `splash`
(marketing site), `ci` (pipelines), `infra` (Docker and development
infrastructure), `docs` (shared documentation) or `repo` (repository tooling
and structure). Keep each commit focused on one logical change. For an
atomic cross-component change, join scopes with commas, e.g.
`backend, web: add a filter option`. Keep unrelated fixes separate.

## Project Overview

Linksort is a source-available bookmarking application. The Go server at the
repository root serves the React app (`frontend/`) and API, backed by MongoDB
and AWS Bedrock. The SwiftUI app and its extensions live in `ios/`; the
Chrome and Firefox extension (Manifest V3) lives in `ext/`; the Gatsby
marketing site lives in `splash/`. Paths in this file are root-relative.

## Working across components

- For user-facing changes, assess both clients. Unless the task is scoped to
  one platform, implement the feature on both where applicable. Read
  [ios/AGENTS.md](ios/AGENTS.md) before editing iOS. Update
  [ios/PARITY.md](ios/PARITY.md) for shared behavior and intentional differences.
- Trace the API from `handler/`, `model/` and `payload/` through
  `frontend/src/hooks/` and `ios/LinksortKit/Sources/LinksortKit/{API,Models}/`.
  Keep responses compatible with released iOS versions. Update Swagger via
  the command below, the iOS mock server and affected tests when the contract changes.
- Keep `frontend/src/theme/theme.js` and the Kit's `Theme/Theme.swift` aligned.
  Changes to `frontend/src/utils/highlights.js` must also be checked against
  the Kit's `Utilities/HighlightScript.swift`.
- Run the tests for each affected component. For API changes, include affected
  client suites and load the extension unpacked (see its guide). For iOS, run
  the Linksort scheme from `ios/` on macOS (see its agent guide). For splash
  changes, use Node 20 and run `yarn build` in `splash/`. Go and React test
  commands are below.
- Read [ext/AGENTS.md](ext/AGENTS.md) before editing the browser extension.
  It has no build step or tests and talks only to production
  (`https://linksort.com`). Keep these server contracts compatible with
  released extension versions, which update on the stores' schedule, not
  with deployments:
  - `GET /oauth?redirect_uri=https://linksort.com/oauth` (`handler/oauth/`)
    redirects a signed-in browser (`session_id` cookie) to
    `<redirect_uri>?token=<API token>`; otherwise it renders the sign-in form,
    whose `POST /oauth` does the same redirect. `isValidRedirectURI` only
    accepts `https://linksort.com…` and `linksort://oauth-callback` (iOS). The
    extension watches `webNavigation` commits on `linksort.com` for a URL
    containing `?token=`, so keep the query parameter name and the host.
  - `POST /api/links` with `Authorization: Bearer <token>` and
    `{title, url, favicon}`. 201 means saved; a 400 whose `url` or `message`
    is `This link has already been saved.` also counts as success, so keep
    that string; 401 and 403 make the user sign in again.
  - CORS for `chrome-extension://`, `moz-extension://` and
    `safari-web-extension://` origins with the `Authorization` header
    (`middleware.IsExtensionOrigin`, `wrap` in `handler/handler.go`).
  - The token is the user's API token (`model.User.Token`, shown under API
    Access on the Account page). Changing the password
    (`controller.User.ChangePassword`) rotates it and signs out every extension.
- `ios/SafariExtension/Resources/` started as a copy of the same web extension
  but is a separate MV2 build: it signs in with `POST /api/users/sessions`
  and shares the app's Keychain token through native messaging (`token.js`).
  Its icons, fonts and `hushed-face.svg` are identical to `ext/src/`. When you
  change the popup or options page, check whether the Safari copy needs the
  same change; the two are not generated from each other.
- This repository is public. Never commit signing material, account details,
  local Xcode settings or screenshots containing private data. Use synthetic
  fixtures. Do not push or release without approval,
  except for the bug fixes described under "Operations".

CircleCI checks the full available change range in `.circleci/web-scope.sh`.
Only iOS, the extension and known documentation paths bypass the web
pipeline. Published Markdown in `splash/content/`, generated API code, mixed
changes and unknown ranges still run it. The web pipeline does not validate
iOS or the extension.

## Operations

Production runs on Amazon Lightsail in `us-east-1`: container service
`ls-prod` behind the distribution `ls-cdn`, MongoDB on the instance `mongo`,
daily backups to object storage, and DNS for `linksort.com`. A merge to
`main` that touches server or web code deploys to production through
CircleCI.

Read [docs/ops/README.md](docs/ops/README.md) before any operational task.
It holds the topology, the rules for working on production, and runbooks
for health checks, deploys and rollbacks, configuration and secrets,
database backups and restores, DNS and certificates, incidents,
CloudWatch Logs and its saved queries, and debugging. Each runbook is also
packaged as a thin agent skill in `.agents/skills/<name>/SKILL.md` that
points back at it.

For a production bug, follow the matching flow in
[docs/ops/runbooks/incident-response.md](docs/ops/runbooks/incident-response.md):
backend 5xx, backend high latency or frontend bug.

In short: the read-only checks listed there are fine at any time; never
call an operation that returns credentials; anything that changes
production needs the owner's approval for that action, except the ones rule 1
of that guide authorizes in advance: merging a bug fix that was reproduced,
shown to work, given GREEN by the Reviewer and passed by CI, rolling back a bad
release to a known-good, compatible image, and restarting a confirmed stuck app
(tell the owner each time); never print
deployment JSON, secrets, raw logs or account identifiers, and never commit
them; report security findings to the owner privately. Keep those files
current when infrastructure changes.

## Key Architecture Components

### Backend (Go)
- **Entry point**: `cmd/serve/main.go` - Main server with dependency injection setup
- **Handler layer**: `handler/` - HTTP routing and middleware, organized by domain (user, link, folder, conversation)
- **MCP server**: `handler/mcp/` - Exposes the link and folder APIs as Model Context Protocol tools at `POST /mcp`
- **Controller layer**: `controller/` - Business logic for each domain
- **Model layer**: `model/` - Data structures and store interfaces
- **Database layer**: `db/` - MongoDB implementations of store interfaces
- **Analysis system**: `analyze/` - Content extraction, summarization, and classification using multiple AI providers
- **AI Agent system**: `agent/` - AWS Bedrock integration for conversational AI features
- **Assistant system**: `assistant/` - Orchestrates AI agent interactions with link and folder operations
- **Billing**: `billing/` - Entitlements (which plan has which feature) and the payment providers (Stripe via stripe-go, and an in-memory fake); `controller/billing.go` and `handler/billing/` serve checkout, portal and the Stripe webhook
- **App Store**: `appstore/` - Verifies data signed by the App Store (offline, against Apple's pinned root in `appstore/certs/`) and calls the App Store Server API. `controller/app_store.go` uses it for purchases. `appstore/appstoretest/` is a fake App Store for tests. Trusting Xcode's or a fake store's certificate takes `VerifierConfig.NonProduction`, which must never be set in production

### Frontend (React)
- **Entry point**: `frontend/src/index.jsx`
- **Components**: `frontend/src/components/` - Reusable UI components
- **Pages**: `frontend/src/pages/` - Route-level components
- **Hooks**: `frontend/src/hooks/` - Custom React hooks for API calls and state management
- **Utils**: `frontend/src/utils/` - API utilities, mutations, and helpers

## Development Commands

### Full Development Setup
```bash
docker compose up
```
Access at http://localhost:8000

### Backend Development (without Docker Compose)
```bash
# Setup MongoDB replica set
docker build -f docker/mongo.Dockerfile -t mongo-rs .
docker run -p 27017:27017 -v db-data:/data/db -d mongo-rs

# Set environment variables
export PRODUCTION=0
export ANALYZER_KEY=$(cat /path/to/key)  # Optional
export DIFFBOT_TOKEN="<YOUR KEY>"  # Optional
export IFRAMELY_KEY="<YOUR KEY>"  # Optional
export EXTRACTION_PROVIDER=contextdev  # Optional; see "Page Content Extraction"
export CONTEXT_DEV_API_KEY="<YOUR KEY>"  # Optional
export LOG_PUTTER="<AWS IAM ROLE ARN>"  # Optional; leave unset locally to use the default AWS credential chain (see README "AI Chat Features")
export FRONTEND_HOSTNAME=localhost
export FRONTEND_PORT=3000

# Start backend with hot reload
air
```

### Frontend Development
```bash
cd frontend
yarn start
```
Access at http://localhost:8080

### Testing
```bash
# Setup test database
docker build -f docker/mongo.Dockerfile -t mongo-rs .
docker run -p 27017:27017 -v db-data2:/data/db2 -d mongo-rs

# Run all tests
go test ./...

# Frontend tests (CI=true runs jest non-interactively; required for agents)
cd frontend
CI=true yarn test
```

### Production Build
```bash
# Build production image
docker build -f ./docker/main.Dockerfile -t ls .

# Run production locally
docker run -e ANALYZER_KEY="$ANALYZER_KEY" -e DB_CONNECTION="mongodb://172.17.0.2:27017/?connect=direct" -p 8080:8080 ls
```

### API Documentation
```bash
# Install swag. The version must match the one pinned in go.mod, or the
# generated docs/docs.go will not compile.
go install github.com/swaggo/swag/cmd/swag@v1.8.10

# Generate Swagger docs (the agent dir is needed to resolve agent.ToolUse)
swag init --dir cmd/serve/,handler,model,payload,agent
```

### Development Gotchas

- **Stale webpack cache after git operations**: if the frontend dev server reports `Module not found` for a file that clearly exists (e.g. after switching branches or merging while `yarn start` is running), stop the dev server, `rm -rf frontend/node_modules/.cache`, and restart it.
- **Finding orphaned dev servers**: `ps -a` hides processes without a controlling terminal (e.g. anything started with `nohup`). Use `lsof -nP -iTCP:3000 -sTCP:LISTEN` (or `ps aux`) to find what owns a port.
- **AWS credentials for Bedrock locally**: the Go SDK cannot read credentials from the browser-based `aws login` flow. Run `unset LOG_PUTTER && eval "$(aws configure export-credentials --format env)"` before `air`. Exported credentials are a snapshot and expire; re-run and restart `air` if Bedrock calls start failing with credential errors.
- **Forcing a link review for manual testing**: reset the user's stamp to before their links were created, then reload with the chat pane visible:
  ```bash
  mongosh --quiet --eval 'db.getSiblingDB("test").users.updateOne(
    {email: "you@example.com"},
    {$set: {lastLinkReviewAt: new Date(Date.now() - 24*3600*1000)}})'
  ```

### Splash Site (Gatsby, `splash/`)
```bash
cd splash
nvm use 20        # Gatsby 5 breaks on Node 22+ (lmdb/msgpackr RangeError)
yarn && yarn start   # http://localhost:8000
```
The home page below the hero is composed from `splash/src/components/home/` (see `splash/README.md`). Design decisions live in the root `PRODUCT.md` and `DESIGN.md`; the sign-up button is the page's only call to action.

## Key Environment Variables

- `PRODUCTION` - Set to "0" for development mode
- `DB_CONNECTION` - MongoDB connection string
- `ANALYZER_KEY` - Google Cloud Platform key for content classification
- `DIFFBOT_TOKEN` - Diffbot API key for enhanced content extraction
- `IFRAMELY_KEY` - iFramely API key for enhanced content extraction (used in place of Diffbot in extract). Without it iFramely is not called.
- `EXTRACTION_PROVIDER` - Optional, comma-separated, in order: `contextdev`, `string`, `jina`, `diffbot`, or `none`. See "Page Content Extraction" below. Unset keeps the behaviour from before it existed.
- `CONTEXT_DEV_API_KEY`, `STRING_API_KEY`, `JINA_API_KEY` - Keys for those providers. Optional: all three answer without a key at low, trial-only rate limits.
- `EXTRACTION_TIMEOUT` - Go duration bounding each provider call (default `30s`).
- `MAILGUN_KEY` - Email service for password resets
- `APP_SECRET` - Application secret for CSRF tokens
- `FRONTEND_HOSTNAME` and `FRONTEND_PORT` - Frontend proxy configuration for development
- `BILLING_PROVIDER`, `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, `STRIPE_PRICE_ID`, `STRIPE_MANAGED_PAYMENTS`, `BILLING_GRANDFATHER_BEFORE`, `BILLING_TRIAL_FROM`, `APP_URL` - Billing; off unless a provider is configured. See "Subscriptions (Billing)" in `README.md`
- `APPLE_*` - App Store purchases; off unless all are set. See "Enabling App Store Purchases" in `README.md`
- `LOG_PUTTER` - AWS IAM role ARN used to access AWS APIs (CloudWatch Logs, Bedrock), called "LOG_PUTTER" for historical reasons. Optional: when unset, the server falls back to the default AWS credential chain, which is the easiest setup for local development.

## Page Content Extraction

A save (`analyze.Client.Do`) always extracts locally: the server fetches the page (10 MiB cap, 10 s timeout), reads metadata with go-htmlinfo, extracts the main content with go-readability and sanitizes it to the corpus whitelist (`analyze/corpus.go`: `h2`-`h6`, `p`, `a[href]` with http/https/mailto, `strong`, `em`, `i`, `code`, `pre`, lists, `blockquote`; at most 500,000 bytes). Non-HTML bodies (PDFs, images) and error pages give no corpus; on an error page the client's title and description win. iFramely is asked in parallel only if `IFRAMELY_KEY` is set.

After the link is saved, `GatherCorpus` runs in the background (`controller/link.go`) and may replace the corpus:

- `EXTRACTION_PROVIDER` unset: Diffbot for every link if `DIFFBOT_TOKEN` is set, otherwise nothing (no network call).
- `EXTRACTION_PROVIDER=contextdev,string` (for example): the page is extracted locally again; the providers are asked, in order, only if the local result failed, had status >= 400, was not HTML (a PDF), had under 500 characters of text (a JavaScript shell), or looked like a bot wall. YouTube and Twitter/X links are never sent (oEmbed describes them). The first provider with more text than the local pass wins, and its title, description, image, favicon and site replace the saved ones field by field, only where the stored value is still what the save wrote or is empty (`LinkStore.RefreshLinkDetails`), so user edits are never overwritten; if all fail, the link keeps the saved corpus and the reasons are logged. When the local result is fine and the page says it is an article (`og:type`), the corpus is stored again with `isArticle` for metadata only.
- `EXTRACTION_PROVIDER=none`: local only.

Every provider's output goes through the same whitelist (Markdown via blackfriday first), so reader view, summaries, search and MCP see the same HTML fragment format as before. Keys are sent only in headers and never logged; Diffbot and iFramely take theirs in the query string, which is redacted from logged errors.

Summary eligibility comes from the saved corpus, not `isArticle`. The controller derives `isSummarized` for full links: false tells web and iOS to request a summary on open, and true means a summary already exists or the content is ineligible. Old stored flags are ignored. `analyze.SummaryEligible` requires at least 2,000 normalized plain-text characters, less than 25% link text and, below 3,000 characters, no known paywall or login prompt. The same rule applies after background extraction. Reading a link does not itself call the model; only a summary request does.

Providers: Context.dev (`analyze/contextdev.go`; fetches, renders, unblocks, reads PDFs, returns Markdown and metadata; its privacy policy allows it to train on request content), String (`analyze/usestring.go`; fetches and unblocks, returns raw HTML that our own parser reads; PDFs are fetched again as Markdown), Jina Reader (`analyze/jina.go`), Diffbot (`analyze/diffbot.go`).

`go run ./cmd/extracteval -out /tmp/eval` runs a fixed list of real URLs through the local path and every provider that can run with the keys present, and writes per-URL results, corpora and a summary (`-list` shows what can run; `-extractors` and `-only` narrow it; `EVAL_STRING=1` opts in to String's 50-a-day keyless allowance).

## Data Flow

1. **Link Creation**: Links go through content analysis (`analyze/`) for metadata extraction, classification, and summarization
2. **AI Features**: User conversations (`controller/conversation.go`) use the assistant system to interact with links/folders via AI agents
3. **Authentication**: Session-based auth with CSRF protection via magic tokens, or the user's API token as `Authorization: Bearer <token>` (no CSRF token needed). The MCP endpoint accepts only the bearer token (`middleware.WithBearerToken`)
4. **Database**: All operations use transaction support via the `Transactor` interface

## MCP Server

`POST /mcp` is a stateless Model Context Protocol server (Streamable HTTP, JSON responses only, no sessions or SSE) over the same controllers as the REST API. See the "MCP Server" section of `README.md` for client setup.

- **Transport** (`handler/mcp/mcp.go`): the official Go SDK (`github.com/modelcontextprotocol/go-sdk`, which needs Go 1.25) does the protocol work: JSON-RPC, version negotiation for both the stateless `2026-07-28` revision and the `initialize`-based ones, and header validation. `Handler` builds one shared `sdk.Server`, registers the tools with the low-level `server.AddTool` (raw arguments, no SDK-side schema validation), and serves it with `sdk.NewStreamableHTTPHandler` in `Stateless` + `JSONResponse` mode. The authenticated user reaches tool handlers through the request context (`middleware.UserFromContext`). The SDK runs tool handlers on its own goroutines and does not recover panics, so `handle` does. Don't reimplement protocol behavior here; if the SDK gets something wrong, fix it upstream or with an SDK option.
- **Tools** (`handler/mcp/tools.go`): one tool per REST operation, plus `add_link_to_folder` and `remove_link_from_folder` (shorthands for `update_link` with a `folderId`, named like the assistant's tools), listed in `newTools()`. `newTool` is generic over the tool's argument struct: it decodes the arguments and validates them with `payload.Valid` (via `bind()`) before the implementation runs, so implementations only talk to controllers. Where the REST API has a request struct, the argument struct embeds it next to the ID that the REST API takes from the path, so validation rules live in one place (`payload.Valid` sanitizes embedded structs too). The controller interfaces (`link.Controller`, `folder.Controller`), the ID patterns (`model.LinkIDPattern`, `model.UUIDPattern`, `model.FolderIDOrRootPattern`) and the tag rule (`link.UserTagPattern`, `UpdateLinkRequest.InvalidUserTag`) are shared with the REST handlers and the assistant's tools rather than copied. Tool failures are returned as results with `isError: true` built from the error's client-facing messages (a Go error returned from a handler would become a JSON-RPC protocol error instead, so handlers never return one); `payload.ReportError`, which `payload.WriteError` uses as well, decides what the client gets to see: 5xx errors are alarmed on and replaced with a generic message, except for an error that comes from the client canceling its own request (the error is a `context.Canceled` and so is the request context's), which is only logged and answered with a 499. Results use view structs (`linkView`, `linkListItem`, `userView`) to leave out the API token and the corpus; only `get_link` returns the corpus, in windows.
- **Adding a tool**: add a `newTool(...)` entry with a JSON Schema for its arguments (`additionalProperties: false` comes from `object()`), write a `func(ctx, *config, *model.User, *yourArgs) (result, error)` against a controller (`linkResult` wraps the common "return the link" case, `invalid` builds errors for what validate tags can't express), and cover it in `integ/mcp_test.go`. The schema is what the model sees and the struct's `validate` tags are what is enforced, so keep the two in step. Keep tool names and argument names stable; clients cache the tool list.
- **Auth and origins**: `middleware.WithBearerToken` (no cookie fallback, so no CSRF). `withAllowedOrigin` rejects cross-origin browser requests except from browser extensions and localhost; `mcp.AllowedHeaders` feeds the CORS preflight in `handler/handler.go`. The SDK's own loopback `Host` check (DNS rebinding protection) is left on.

## Notes and Highlights

- **Model**: `model.Highlight` (`id`, `exact`, `prefix`, `suffix`, `start`, `end`, `note`, timestamps) on `model.Link.Highlights`; `IsAnnotated = len(Annotation) > 0 || len(Highlights) > 0`, set in `db.LinkStore.UpdateLink`. Caps live in `model/link.go` (`HighlightMaxPerLink` = 200 etc.). `GetLinksByUser` projects `annotation`, `isannotated`, and `highlights.{id,exact,note}` so cards and the Notes & highlights view need no extra request.
- **Endpoints** (`handler/link/link.go` → `controller.Link.CreateHighlight/UpdateHighlight/DeleteHighlight`): `POST /api/links/{id}/highlights`, `PATCH|DELETE /api/links/{id}/highlights/{highlightId}`; each returns `{"link": …}`. The controller does a transactional read-modify-write of the whole link (`mutateHighlights`). `PATCH /api/links/{id}` with `annotation` is unchanged for the iOS app and the public API. Note that `payload.Valid` trims all string fields, so stored `prefix`/`suffix` lose outer whitespace; the frontend matches them whitespace-insensitively.
- **Search / index migration**: `db.LinkTextIndexWeights` is the single source of truth for the links text index (title 10, annotation 6, highlights.note 6, highlights.exact 4, description 3, site 3, corpus 1). `db.SetupIndexes` lists indexes, finds the one with `textIndexVersion`, and drops + recreates it as `links_text` when its weights differ; `integ/highlight_test.go` (`TestSetupIndexesMigratesTextIndex`) covers the migration and idempotence. Use `testutil.Mongo()` to inspect collections in tests.
- **Search ranking**: `GetLinksByUser` hands a search to `db.LinkStore.searchLinks` (`db/search.go`), which every client reaches through `controller.Link.GetLinks`. It builds one ordered list of link IDs and slices it for the page: (1) links whose title, site, host or URL path match every word, ranked in Go by `rankLinks` (`db/searchrank.go`, pure functions); (2) `$text` with every word required; (3) with fewer than 5 results, step 1 again allowing typos; (4) with fewer than 18, `$text` with the query as typed. A pasted URL that is saved returns only its matches, and a query with `"` or a leading `-` on a word goes straight to `$text`. The thresholds must not depend on the page. Every query carries the user ID and all active filters. Step 1 reads only the `links_search_meta` index for the common filters; keep its fields in step with `getSearchRows`. Ranking tests are in `db/searchrank_test.go`, end-to-end ones in `integ/search_test.go`.
- **Anchoring (frontend)**: `frontend/src/utils/highlights.js` — `textIndex` (whitespace-normalized text with a per-character node/offset map; block boundaries count as a space), `describeSelection`/`describeRange` → `{exact, prefix, suffix, start, end}`, `findQuote`/`locate` (prefix/suffix disambiguation, `start` as tiebreaker), `wrapRange` (one `<mark class="ls-highlight" data-highlight-id>` per text segment; only the first is a tab stop), `unwrapAll`, `applyHighlights` (idempotent; returns orphaned ids). Tests: `utils/__tests__/highlights.test.js`.
- **UI**: `pages/LinkView.jsx` owns the state (annotation draft + debounced save, selection pill, popover, Notebook open state in localStorage `isNotebookVisible`, `#h={highlightId}` deep links). Components: `NotebookPanel`, `HighlightCard` (also debounced note auto-save), `SelectionToolbar`, `HighlightPopover`, `FloatingAnchored` (viewport-anchored floating surface), `LinkAnnotationIndicator` (cards), `LinkItemNoteCard` (Notes & highlights view). `hooks/highlights.js` wraps the three endpoints as mutations that update the detail cache and patch cached lists. The Notebook is a column when `(min-width: 64rem)` and, if the chat column is on screen (`isChatVisible` and ≥ 80rem), `(min-width: 87rem)`; otherwise a bottom `Drawer`. Marks are styled in `theme/prose.css` with the `highlight.100/200` tokens from `theme/theme.js` (the only yellow in the app).
- **Assistant**: `get_link` prepends a plain-text "USER'S OWN NOTE AND HIGHLIGHTS" block before the link JSON (small models overlook fields after a 75k-char corpus). `get_links` with `annotations: "1"` returns links with a note or highlights.

## AI Chat Features

- **Automatic link review**: `POST /api/conversations/review` starts a `link_review` conversation when the user has ≥3 links newer than `User.LastLinkReviewAt` and the last review was ≥4h ago (constants `ReviewMinNewLinks`, `ReviewMinInterval`, `ReviewMaxLinks` in `controller/conversation.go`); otherwise it returns 204. The frontend (`ChatProvider` in `frontend/src/hooks/chat.js`) calls it at most once per page load, the first time the chat is on screen: at ≥1536px when the chat panel is toggled on (usually on load), below that when the chat drawer is opened. Until then no request is made. On 201 it then sends `PUT /converse` with `{"trigger": "link_review"}`, which persists a hidden synthetic user message (`kind: "link_review_trigger"`, filtered out in `MessageList`) listing the new links (capped at 40) for the model. `lastLinkReviewAt` is server-managed and must not become settable via `PATCH /api/users`.
- **Choice prompts**: the assistant ends questions with a small determinate answer set with a trailing ```` ```choices ```` fenced block (2–5 lines). `frontend/src/utils/choices.js` strips it (including partial blocks mid-stream) and `MessageItem` renders the options as buttons; clicking sends the option text as a normal user message. The convention is defined in the system prompt in `assistant/assistant.go`.

## Billing

Billing is off unless `BILLING_PROVIDER` (or `STRIPE_SECRET_KEY`) is set; see "Subscriptions (Billing)" in `README.md` for env vars, Stripe setup and local testing. With billing off everyone has every feature and nothing else changes, so the existing tests run with billing off.

- **Entitlements** (`billing/entitlements.go`): `FeaturePlans` maps each feature (`assistant`, `autoTags`, `summaries`) to the cheapest plan that has it. `Entitlements.Has(user, feature)` is the only gate; a nil `*Entitlements` means billing off. Rules, in order: billing off → yes; `CreatedAt` before `BILLING_GRANDFATHER_BEFORE` → `grandfathered`, yes; Stripe status `active`/`trialing` → yes (unless canceling and the period end has passed); `past_due` → yes (Stripe is retrying); `unpaid`/`paused` → shown as `past_due`, no; `canceled` → no; anything else → `none`, no. An App Store subscription (`User.AppStore`) that is active or in its grace period also grants the plan, whatever Stripe says; `billing.status` and `canManage` keep describing Stripe only. Without any of these, an account created at or after `BILLING_TRIAL_FROM` has the plan for its first 7 days, and `billing.trialEndsAt` is present only for as long as that trial is what grants it (its `billing.status` is not `trialing`, which is Stripe's). `Has` reads only the stored `User.BillingState`, `User.AppStore` and `CreatedAt`, never the computed `Plan`/`Features`/`Billing` fields.
- **Gates** live in the controllers so REST, MCP and the assistant share them: `controller.Conversation` (`CreateConversation`, `Converse`, `StartLinkReview`) and `controller.Link` (`SummarizeLink` only when it would generate a summary; `CreateLink` passes `analyze.Request.SkipClassify` and drops tags). `Require` returns a 402 with `code: upgrade_required` and `feature`. A new AI feature needs a `model.Feature`, a `FeaturePlans` line, and a `Require`/`Has` call in its controller.
- **User JSON**: `handler.New` wraps the user store with `billing.WithEntitlements`, so every user any controller loads is decorated with `plan`, `features` and `billing` (REST, sign-in, the frontend's `SERVER_DATA`, MCP `get_user`). `BillingState` and `AppStore` are `json:"-"`; `PATCH /api/users` uses `DisallowUnknownFields`, so clients cannot set any of it.
- **Storage**: `User.BillingState` (`billing` in Mongo; unique partial index on `billing.customerId`). Only `UserStore.SetBillingCustomerID` and `UpdateUserBilling` write it; `User.AppStore` (`appStore`; unique partial index on `appStore.originalTransactionId`) is the App Store counterpart, written only by `EnsureAppStoreToken`, `SaveAppStore` and `MoveAppStore` in `db/app_store.go`. `UpdateUser` uses an update pipeline that keeps the stored `serverManagedFields` (`billing`, `appStore`), so saving a stale user can never undo a webhook. A server version from before `appStore` was added drops it on every user save, so once records exist, never roll back past that version. Processed webhook event IDs are in `billingEvents` (TTL 30 days).
- **Webhook** (`controller.Billing.HandleWebhook`): verify the signature on the raw body (`webhook.ConstructEventWithOptions`, API version check off because only IDs are read), skip known event IDs, take the customer ID from the event, then `SyncCustomer` lists the customer's subscriptions from the provider and stores `billing.Current(...)`. Never trust event contents or order.
- **App Store** (`controller/app_store.go`): purchases, notifications and the daily resync all verify signed data, then read the subscription from Apple and store that (`SaveAppStore`, guarded by `syncedAt`). Whoever stores a reading must get the user from `appStoreBuyer`, not assume the one on record: if another account bought the subscription again after it ended, `MoveAppStore` moves it in a transaction. Never grant from signed data alone. A refusal (taken, second subscription, family sharing) is a 409 to a client and an acknowledgement to Apple; other failures are 5xx so that Apple retries. Keep transaction and user IDs out of errors, since they reach alarms. `cmd/serve/app_store.go` reads the settings.
- **Account deletion**: `controller.User.DeleteUser` calls `Billing.DeleteCustomerOf` first (deleting a Stripe customer cancels its subscriptions); on failure the account is kept.
- **Tests**: `testutil.BillingHandler(t, grandfatherBefore)` builds the app with billing on and a fresh `billing.Fake`, plus a `TaggingAnalyzer` that tags links unless told to skip; `testutil.NewUserCreatedAt` backdates an account. `integ/billing_test.go` covers every gated route for free/plus/grandfathered/billing-off, checkout/portal/webhook flows, signatures, duplicates and ordering; `integ/app_store_purchase_test.go` covers App Store purchases with `appstoretest` and both stores together, and `integ/app_store_switch_test.go` a subscription that changes accounts; `billing/billing_test.go` covers the rules and the Stripe SDK calls against a stub server.

## Testing Strategy

- Integration tests in `integ/` cover end-to-end API functionality (`integ/highlight_test.go` covers highlights, note search, and the text-index migration; `integ/search_test.go` covers search ranking, filters and paging; `integ/mcp_test.go` covers the MCP endpoint)
- Tests require MongoDB replica set for transaction support
- The integration tests wire in `analyze.TestClient`, so they never fetch a page. `analyze/analyze_test.go` runs the real `analyze.Client` against a stubbed HTTP transport (the page and iFramely) and covers the fallback for pages that yield no metadata: the link is saved with the request's title/site/favicon, or else its URL and hostname
- The Go side primarily uses integration tests rather than unit tests; pure logic such as search ranking (`db/searchrank_test.go`) has unit tests
- `testutil/mock_bedrock.go` provides the mock Bedrock client used by all Go tests. It streams a fixed "Hello world" reply by default; tests can script multi-turn replies, including tool calls, via `testutil.Bedrock().SetScript(testutil.MockTurn{...}, ...)` and must call `testutil.Bedrock().Reset()` afterwards (see `integ/link_review_test.go`)
- `testutil.HandlerWith` builds the app like `testutil.Handler()` but with changes to its config, for tests that need a dependency to misbehave, and `testutil.CaptureAlarms` records the alarms that would go to Sentry. `integ/cancel_test.go` uses both to cover requests that the client cancels: no alarm and a 499, while the server's own cancellations and timeouts still alarm
- Frontend unit tests use jest via `react-scripts test` (run with `CI=true` to avoid watch mode). Existing suites: `frontend/src/utils/__tests__/choices.test.js` (choices parser), `frontend/src/components/__tests__/MessageList.test.jsx` (choice-button rendering), `frontend/src/components/__tests__/SidebarSearchInput.test.jsx` (sidebar search field: URL sync, Enter/Escape/×, `onNavigate`), `frontend/src/hooks/__tests__/chat.test.js` (streaming/`useConverse` behavior, including the review trigger request shape), `frontend/src/utils/__tests__/highlights.test.js` (highlight anchoring), `frontend/src/hooks/__tests__/highlights.test.js` (`useHighlights` cache updates), `frontend/src/hooks/__tests__/filters.test.js` (search query encoding from the URL to the API request, page reset), `frontend/src/components/__tests__/LinkItemNoteCard.test.jsx` (Notes & highlights card and the card indicator), `frontend/src/components/__tests__/QuickSwitcher.test.jsx` (quick switcher: shortcut, steps, saving, failures), with its pure helpers in `frontend/src/utils/__tests__/{keyboard,switcher,recents}.test.js`, `frontend/src/components/__tests__/Header.test.jsx` (when the mobile menu closes), `frontend/src/components/__tests__/KeyboardShortcuts.test.jsx` (single-key shortcuts, help sheet, off switch). `frontend/src/setupTests.js` loads jest-dom

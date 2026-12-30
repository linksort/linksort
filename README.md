# Linksort

[![CircleCI](https://circleci.com/gh/linksort/linksort/tree/main.svg?style=shield)](https://circleci.com/gh/linksort/linksort/tree/main) [![API Docs](https://img.shields.io/badge/-API%20Docs-blue)](https://linksort.com/docs/index.html)

![Screenshot](./splash/static/github.jpeg)

Linksort is a source-available bookmarking application. This repository contains
the server, web app, native iOS app, browser extension and marketing site. A
normal clone includes all five components.

| Component | Where to start | Local development |
| --- | --- | --- |
| Go API and MCP server | [Server entry point](cmd/serve/main.go), [handlers](handler/) | `docker compose up` from the root |
| React web app | [frontend/src](frontend/src/) | Included in Compose, or `cd frontend && yarn start` |
| Native app, Share and Safari extensions | [iOS development guide](ios/README.md) | On macOS, `open ios/Linksort.xcodeproj` and select the Linksort scheme |
| Chrome and Firefox extension | [Extension guide](ext/README.md) | Load `ext/src` unpacked; `cd ext && make zip` to package |
| Marketing site | [Splash guide](splash/README.md) | Node 20, then `cd splash && yarn && yarn start` |

See [AGENTS.md](AGENTS.md) for testing and commit conventions. The
[parity checklist](ios/PARITY.md) tracks shared features and intentional
platform differences. Xcode is not required to work on the web service.
The [operations guide](docs/ops/README.md) describes the production setup
and has the runbooks for running it.

## Web service development

Setting up your development environment is easy. Make sure you have [`docker`](https://docs.docker.com/get-docker/) and [`docker-compose`](https://docs.docker.com/compose/install/) installed and run the following command from the root of this repository.

```bash
docker compose up
```

That's it! Go to [http://localhost:8000](http://localhost:8000) to find the app up and running. Whenever you change a file, the code we be automatically recompiled and run.

---

Sometimes you need to develop without being inside a Docker container. Follow these steps to run the project in development mode without Docker.

You'll need a access to a mongodb endpoint that supports replica sets. You can build and run a docker image that provides such an endpoint by running the following commands.

```bash
# Build the image.
docker build -f docker/mongo.Dockerfile -t mongo-rs .

# Run it in the background.
docker run -p 27017:27017 -v db-data:/data/db -d mongo-rs
```

Run [`air`](https://github.com/air-verse/air) to start the backend server. This also starts a watcher that automatically rebuilds and runs the server whenever changes are detected. You'll also need to set the following environment variables.

```bash
export PRODUCTION=0
export ANALYZER_KEY=$(cat /path/to/key)  # Optional
export DIFFBOT_TOKEN="<YOUR KEY>"  # Optional
export ANTHROPIC_API_KEY="<YOUR KEY>"
export FRONTEND_HOSTNAME=localhost
export FRONTEND_PORT=3000
air
```

Page content is extracted locally by default. To have an extraction API read the pages that local extraction cannot (bot-protected, JavaScript-only, PDFs), set `EXTRACTION_PROVIDER` to `contextdev`, `string`, `jina` or `diffbot`, or a comma-separated list tried in order, with the matching `CONTEXT_DEV_API_KEY`, `STRING_API_KEY`, `JINA_API_KEY` or `DIFFBOT_TOKEN`. `AGENTS.md` ("Page Content Extraction") describes the behaviour; `go run ./cmd/extracteval -list` shows the evaluation harness.

For the AI chat features, the backend needs AWS credentials with Bedrock access. In production it assumes the role in `LOG_PUTTER`; locally, leave `LOG_PUTTER` unset and the server uses the default AWS credential chain instead. Note that the Go SDK cannot read credentials from the browser-based `aws login` flow — if that's what you use, export them as plain environment variables before starting `air`:

```bash
unset LOG_PUTTER
eval "$(aws configure export-credentials --format env)"
air
```

Open another terminal window and start the frontend. This server also starts a watcher that supports hot module replacement.

```bash
cd frontend
yarn start
```

Go to [http://localhost:8080](http://localhost:8080).

### Running Tests

```bash
# Build the mongo image.
docker build -f docker/mongo.Dockerfile -t mongo-rs .

# Run it. Note db-data2 and db2.
docker run -p 27017:27017 -v db-data2:/data/db2 -d mongo-rs

# Run tests. No need to repeat the previous steps for subsequent runs.
go test ./...

# Frontend unit tests (jest; CI=true makes it non-interactive).
cd frontend
CI=true yarn test
```

The mock Bedrock client used by the Go tests (`testutil/mock_bedrock.go`) streams a fixed reply by default, but tests can script multi-turn replies, including tool calls, with `testutil.Bedrock().SetScript(...)` (see `integ/link_review_test.go` for examples).

### Running in Prod Mode Locally

```bash
docker build -f ./docker/main.Dockerfile -t ls .
docker run -e ANALYZER_KEY="$ANALYZER_KEY" -e DB_CONNECTION="mongodb://172.17.0.2:27017/?connect=direct" -p 8080:8080 ls
```

### Generating API Docs

```bash
# Make sure swag is installed (the version must match go.mod).
go install github.com/swaggo/swag/cmd/swag@v1.8.10

# Generate docs.
swag init --dir cmd/serve/,handler,model,payload,agent
```

## MCP Server

Linksort is also a [Model Context Protocol](https://modelcontextprotocol.io) server, so AI agents and MCP clients can search, read and organize a user's links. The endpoint is `POST /mcp` (Streamable HTTP) and it authenticates with the same API token as the REST API, sent as `Authorization: Bearer <token>`. The token is shown under **API Access** on the Account page.

```bash
# Claude Code
claude mcp add --transport http linksort https://linksort.com/mcp \
  --header "Authorization: Bearer $LINKSORT_TOKEN"
```

```jsonc
// Cursor (.cursor/mcp.json). VS Code (.vscode/mcp.json) takes the same entry
// under "servers" instead of "mcpServers", with "type": "http" added.
{
  "mcpServers": {
    "linksort": {
      "url": "https://linksort.com/mcp",
      "headers": { "Authorization": "Bearer ${env:LINKSORT_TOKEN}" }
    }
  }
}
```

When running locally the URL is `http://localhost:8080/mcp` (port 8000 with Docker Compose). The Go server answers `/mcp` itself, in development and in production, before the frontend gets to see the request. To poke at it without a client:

```bash
curl -s http://localhost:8080/mcp \
  -H "Authorization: Bearer $LINKSORT_TOKEN" -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_links","arguments":{"search":"mongodb"}}}'
```

- **Tools**: each tool wraps a REST operation and goes through the same controllers and validation: `get_user` (profile, folder tree and tags; the API token is left out), `get_links`, `get_link`, `create_link`, `update_link`, `delete_link`, `summarize_link`, `add_link_to_folder`, `remove_link_from_folder`, `create_highlight`, `update_highlight`, `delete_highlight`, `create_folder`, `update_folder`, `delete_folder`. Results are JSON in a text content block. `create_link` takes only the URL, since the analyzer derives everything else from the page. `add_link_to_folder` and `remove_link_from_folder` are shorthands for `update_link` with a `folderId`. `get_link` returns the article text in windows (`corpusOffset`/`corpusLimit`, 30,000 characters by default) because a whole corpus is larger than most clients accept. Account management, sessions, conversations and imports are deliberately not exposed.
- **Errors**: invalid arguments, missing resources and other client errors come back as tool results with `isError: true` and the same messages the REST API gives, so that the model can correct itself. Unknown tools and malformed requests are JSON-RPC errors.
- **Protocol**: the protocol layer is the official [Go SDK](https://github.com/modelcontextprotocol/go-sdk), run statelessly: one JSON response per request, no sessions and no SSE streams (`GET` and `DELETE` return 405). It serves both the stateless `2026-07-28` revision (per-request `_meta`, `server/discover`, validated `Mcp-Method`/`Mcp-Name` headers) and the earlier `initialize`-based revisions (`2024-11-05` through `2025-11-25`) on the same endpoint. Requests must send `Accept: application/json, text/event-stream`, as MCP clients do.
- **Browsers**: only the bearer token is accepted; session cookies are ignored, so the endpoint needs no CSRF token. Requests with an `Origin` header are rejected with 403 unless they come from the same origin, a browser extension or a page on localhost (for tools like the MCP Inspector). The SDK also rejects, with 403, requests that reach the server over a loopback address with a `Host` header that is not a loopback name. That is its DNS rebinding protection; it matters if you put a tunnel or a reverse proxy on the same machine in front of the server without rewriting `Host` (see `DisableLocalhostProtection` in `handler/mcp/mcp.go`).
- **Code**: `handler/mcp/mcp.go` (SDK wiring, auth and origin checks), `handler/mcp/tools.go` (tool definitions and implementations), `integ/mcp_test.go` (tests).

## Subscriptions (Billing)

Linksort can charge for its AI features. With billing on, the free plan
saves links, and Linksort Plus adds the AI assistant (chat and link
reviews), automatic tagging when a link is saved, and AI summaries. The
table lives in `billing/entitlements.go` (`FeaturePlans`).

Billing is **off** unless a provider is configured. With billing off,
everyone has every feature, exactly as before, and the billing endpoints
answer 404.

### Environment Variables

| Variable | Meaning |
| --- | --- |
| `BILLING_PROVIDER` | `stripe`, `fake`, or unset. Unset means `stripe` if `STRIPE_SECRET_KEY` is set, otherwise billing is off. `fake` is refused when `PRODUCTION=1`. |
| `STRIPE_SECRET_KEY` | Stripe secret key (`sk_live_...`/`sk_test_...`) or a restricted key with write access to Customers, Checkout Sessions, Customer portal and read access to Subscriptions and Prices. |
| `STRIPE_WEBHOOK_SECRET` | Signing secret of the webhook endpoint (`whsec_...`). Required for `stripe`. |
| `STRIPE_PRICE_ID` | The recurring Price of Linksort Plus (`price_...`). Required for `stripe`. |
| `STRIPE_MANAGED_PAYMENTS` | `true` or `false`. Required for `stripe`, and sent with every checkout so that the Stripe account's default never decides. `true` sells through [Managed Payments](https://docs.stripe.com/payments/managed-payments): Link is the seller, and Stripe adds tax to the price where it applies and pays it. `false` makes Linksort the seller, responsible for its own taxes; checkout adds none. `true` also needs Managed Payments activated in the Stripe Dashboard and an [eligible tax code](https://docs.stripe.com/payments/managed-payments/eligibility) on the product. It applies to new subscriptions only. |
| `BILLING_GRANDFATHER_BEFORE` | RFC 3339 instant, e.g. `2026-12-15T00:00:00Z`. Accounts created before it keep every feature for free (status `grandfathered`). Unset means nobody is grandfathered (the server logs a warning at startup). An account is compared by its `createdAt`; a document without one (zero value) falls back to the creation time in its ObjectID, so it is grandfathered like any account of that age. |
| `BILLING_TRIAL_FROM` | RFC 3339 instant. Accounts created at or after it have Linksort Plus free for their first 7 days, without a card; then they are on the free plan unless they buy it. The end follows from the account's age (as above) and isn't stored. Unset means no trials. To end trials early, unset it. |
| `APP_URL` | Where Stripe sends users back after checkout and the portal. Defaults to `https://linksort.com`, or `http://localhost:$PORT` when `PRODUCTION=0`. |

The server refuses to start on an inconsistent configuration (for
example `BILLING_PROVIDER=stripe` without a price ID, or a date that is
not RFC 3339).

### Enabling Billing in Production

1. **Publish the new splash copy first.** Then set
   `BILLING_GRANDFATHER_BEFORE` to the moment you turn billing on, no
   earlier than the copy went live. Otherwise people who signed up under
   the promise that Linksort would "always be free" can land on the free
   plan and lose the AI features.
2. In the Stripe Dashboard:
   - Create a product "Linksort Plus" with one **recurring** price
     ($10.00 USD, yearly). Its ID is `STRIPE_PRICE_ID`. The amount, currency
     and interval shown in the app come from this price (cached for an
     hour).
   - Add a webhook endpoint at `https://linksort.com/api/billing/webhook`
     with the **Snapshot** payload style. The handler reads the event's
     object, not Thin events. Select `checkout.session.completed`,
     `checkout.session.async_payment_succeeded`,
     `customer.subscription.created`, `customer.subscription.updated`,
     `customer.subscription.deleted`, `customer.subscription.paused`,
     `customer.subscription.resumed`, `invoice.paid`,
     `invoice.payment_failed`, `invoice.payment_action_required`. Its
     signing secret is `STRIPE_WEBHOOK_SECRET`.
   - Customer portal (Settings > Billing > Customer portal): activate it,
     allow **Cancel subscription** (at the end of the billing period),
     allow updating **payment methods**, and enable invoice history.
     Leave plan switching off (there is one plan). Set the business name
     and terms link.
   - In Checkout and Payment Links settings, turn on **Limit customers
     to one subscription** and redirect existing subscribers to the
     customer portal. Keep the portal login link active or Stripe disables
     this protection. Linksort's checkout idempotency key covers only one
     clock minute. Two sessions opened across a minute boundary can both
     complete and leave the customer with two active subscriptions.
   - Failed payments (Billing > Revenue recovery): keep Smart Retries on
     and choose what happens when all retries fail. Users keep access
     while a subscription is `past_due` (Stripe is retrying); when Stripe
     gives up, either "cancel the subscription" or "mark it unpaid" ends
     access.
3. Set `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, `STRIPE_PRICE_ID`,
   `STRIPE_MANAGED_PAYMENTS` (and optionally `BILLING_PROVIDER=stripe`) and restart. **Never use
   test-mode keys with the production database.** Stripe's test and live
   modes do not share customers.

No database migration is needed: user documents without billing data read
as "no subscription", and the indexes are created at startup.

### Enabling App Store Purchases

The iOS app sells the same plan through Apple. This is **off**, and its
endpoints answer 404, until all of these are set. It also needs a
`BILLING_PROVIDER`. The server refuses to start if only some are set.

| Variable | Meaning |
| --- | --- |
| `APPLE_BUNDLE_ID` | The app's bundle ID. |
| `APPLE_APP_ID` | The app's number in App Store Connect ("Apple ID" under App Information). |
| `APPLE_PRODUCT_IDS` | Every subscription product ever sold, separated by commas. The first is on sale. **Never remove one**: its subscribers would no longer be recognized. |
| `APPLE_IAP_ISSUER_ID`, `APPLE_IAP_KEY_ID`, `APPLE_IAP_PRIVATE_KEY` | An In-App Purchase key from App Store Connect (Users and Access > Integrations). The private key is the content of the `.p8` file; line breaks may be written as `\n`. |
| `APPLE_ACCEPT_SANDBOX` | `true` or `false`. TestFlight and App Review buy in Apple's sandbox, where nobody pays, so production needs `true` for them to get the plan. Those purchases are marked and not counted as sales. `false` refuses them, and ends the plan of those accepted before. |

Then set both notification URLs in App Store Connect (App Information > App
Store Server Notifications, **Version 2**) to
`https://linksort.com/api/billing/apple/notifications`. Set the billing grace
period there too, and leave Family Sharing off: shared subscriptions are
refused. The price is Apple's; the server never knows it.

Two settings are for tests, and refused when `PRODUCTION=1`:
`APPLE_TEST_CERTIFICATE_FILE` accepts what that certificate signs (Xcode's
local store: Editor > Save Public Certificate), and `APPLE_TEST_API_URL` calls
another server than Apple's. Apple doesn't know purchases made in Xcode, so
those are taken at their word and not resynced.

### How It Works

- `GET /api/users` (and every other response with a user) has `plan`,
  `features` and `billing`. These are computed when the user is loaded,
  never stored and never accepted from clients.
- `POST /api/billing/checkout` returns a Stripe Checkout URL;
  `POST /api/billing/portal` returns a customer portal URL. After
  checkout Stripe redirects to `/account?billing=success` (or
  `?billing=canceled`); the portal returns to `/account`. Before creating
  a session, checkout re-reads the customer's subscriptions from Stripe and
  answers 409 if one is still billed (a subscription set to cancel whose
  period is over does not count, matching the plan the user is shown).
  Sessions are created with an idempotency key per user, minute and
  billing state, so two simultaneous clicks get the same session.
- `POST /api/billing/webhook` is called by Stripe. It has no session or
  CSRF check; it verifies the `Stripe-Signature` header against the raw
  body and answers 400 if it does not match. Each event is processed once
  (event IDs are kept for 30 days), and processing never trusts the
  event's contents: it re-reads the customer's subscriptions from Stripe
  and stores what Stripe says now, so duplicate, late and out-of-order
  events are harmless. If `STRIPE_WEBHOOK_SECRET` is somehow empty the
  endpoint refuses every event (500) instead of verifying against it. A
  sync never overwrites the result of one that started later
  (`billing.syncedAt`).
- Gated routes answer `402` with
  `{"message": "...", "code": "upgrade_required", "feature": "assistant"}`:
  `POST /api/conversations`, `PUT /api/conversations/{id}/converse`,
  `POST /api/conversations/review` (feature `assistant`) and
  `POST /api/links/{id}/summarize` (feature `summaries`; an existing
  summary is still returned). Saving a link always works; free users'
  links are just not auto-tagged. The MCP tool `summarize_link` returns
  an upgrade-required tool error.
- Deleting an account deletes its Stripe customer first, which cancels
  its subscription immediately. If Stripe cannot be reached, the account
  is kept and the user can try again.
- We can't cancel an App Store subscription. While
  `billing.appStore.autoRenew` is true, clients must warn that Apple will go on
  charging before they delete the account.

App Store purchases, when on:

- `POST /api/billing/apple/start` returns the product to buy and an account
  token to buy it with, or 409 if the user has the plan already.
  `POST /api/billing/apple/transactions` takes the signed transaction, for
  purchases, restores and updates. `POST /api/billing/apple/notifications` is
  called by Apple.
- Signed data only says which subscription to look up. What counts is what
  Apple's API answers, and a read never overwrites one that started later
  (`appStore.syncedAt`). So repeated and out-of-order notifications are
  harmless.
- A subscription belongs to one account. Another can claim it only after that
  account was deleted. But when a subscription has ended and the customer buys it
  again with another account, it moves there: Apple keeps the original
  transaction ID, and its transaction history shows who bought it and when. A
  purchase for another account while the subscription is active doesn't move it;
  it raises an alarm.
- `billing.sources` lists what gives the plan (`grandfathered`, `stripe`,
  `apple`), and `billing.appStore` describes the App Store subscription. The
  other `billing` fields are about Stripe only.
- Each store refuses a user who has the plan from the other, and a purchase in
  the App Store expires open Stripe checkout pages. If someone still pays in
  both, she keeps the plan and an alarm asks us to cancel and refund the Stripe
  subscription by hand; the customer ID is in the server log.
- Every day, the server reads all current subscriptions from Apple again, and
  handles notifications that failed to arrive in the past week.
- The first purchase of an account logs `billing: first App Store purchase`.

### Testing Locally with the Fake Provider

No Stripe account needed:

```bash
PRODUCTION=0 BILLING_PROVIDER=fake BILLING_GRANDFATHER_BEFORE=2025-01-01T00:00:00Z \
  DB_CONNECTION="mongodb://localhost:27017/?directConnection=true" go run ./cmd/serve
```

Checkout and portal return local URLs under `/api/billing/fake/`. Opening
the checkout URL subscribes the user (`?cancel=1` abandons checkout);
opening the portal URL cancels at the end of the period, and
`?action=cancel_now|resume|past_due|unpaid` simulates the other states.
Each step sends a signed webhook through the same code path as Stripe's.
The integration tests in `integ/billing_test.go` use the same fake.

### Testing Locally with Stripe (Test Mode)

```bash
stripe login
stripe listen --forward-to localhost:8080/api/billing/webhook \
  --events checkout.session.completed,customer.subscription.created,customer.subscription.updated,customer.subscription.deleted,invoice.paid,invoice.payment_failed
# copy the printed whsec_... secret

PRODUCTION=0 STRIPE_SECRET_KEY=sk_test_... STRIPE_WEBHOOK_SECRET=whsec_... \
  STRIPE_PRICE_ID=price_... STRIPE_MANAGED_PAYMENTS=false go run ./cmd/serve
```

Pay with the test card `4242 4242 4242 4242`. `stripe trigger
invoice.payment_failed` and the test clocks in the Dashboard exercise
renewals and failed payments.

## Notes and Highlights

Every link can carry a free-form **note** (`annotation`) and any number of **highlights**: passages of the saved article that the user marked, each with an optional note of its own. In the web app both live in the link page's **Notebook** (a column beside the article on wide screens, a bottom drawer on narrow ones), show up as a small indicator on link cards, and are listed in the **Notes & highlights** view (`?annotated=1`).

- **Model**: `model.Highlight` on `model.Link.Highlights`. A highlight is anchored by a text quote in the style of the W3C Web Annotation `TextQuoteSelector`: the `exact` text plus up to 64 characters of `prefix`/`suffix` context, with `start`/`end` character offsets as a hint. The frontend (`frontend/src/utils/highlights.js`) walks the article's text nodes, normalizes whitespace, re-locates each quote (prefix/suffix break ties when the text repeats), and wraps it in one `<mark>` per text segment. A quote that can no longer be found is listed as orphaned and never crashes the page. `isAnnotated` is true when a link has a note **or** highlights. Limits: 200 highlights per link, `exact` ≤ 2000 chars, notes ≤ 10,000 chars.
- **API**: `POST /api/links/{id}/highlights` (`{exact, prefix, suffix, start, end, note}` → 201), `PATCH /api/links/{id}/highlights/{highlightId}` (`{note}`), `DELETE /api/links/{id}/highlights/{highlightId}`. Each returns `{"link": …}` with the whole updated link. The link-level note is still set with `PATCH /api/links/{id}` `{"annotation": …}`; list responses include `annotation` and `highlights` (`id`, `exact`, `note`).
- **Search**: notes, highlighted text, and highlight notes are part of the links text index (`db.LinkTextIndexWeights`). MongoDB allows one text index per collection, so `db.SetupIndexes` compares the existing text index's weights with the desired spec and drops/recreates it when they differ (idempotent; it logs what it did).
- **Assistant**: `get_link` returns the note and highlights (as a plain-text preamble and in the link JSON); `get_links` with `annotations: "1"` returns links that have either.

## AI Chat Features

### AI Consent

`user.aiConsent` is `null` until the user answers. The authenticated
`PUT /api/users/ai-consent` accepts `{"allowed":true}` or `{"allowed":false}`
and returns the updated user with `aiConsent.allowed` and the server's
`aiConsent.answeredAt` timestamp. The answer applies across clients.

- **Unanswered or allowed**: existing plan checks apply. Consent never grants Plus.
- **Declined**: generation is disabled, even with billing off. Direct requests
  from eligible accounts get `403 ai_consent_declined`; automatic reviews
  return `204`. Saved summaries and conversations remain readable.
- **Saving**: when consent is declined or a client passes `"noAI":true` to
  `POST /api/links` or MCP `create_link`, skip automatic tagging. Page text is still
  fetched, including through configured external providers, and previews
  still work. The flag affects only this save, not later
  summary requests, reviews or assistant tools.

### Automatic Link Reviews

The first time the AI chat **is on screen** after a page load, the frontend calls `POST /api/conversations/review`. With a viewport of at least 1536px that is when the chat column is toggled on, usually on load; on smaller screens it is when the user opens the chat drawer. Until then no request is made and nothing is consumed.

If the user has at least **3** links created since their last review and at least **4 hours** have passed since it (constants in `controller/conversation.go`), the server creates a `link_review` conversation, stamps `User.LastLinkReviewAt` (server-managed; not settable via `PATCH /api/users`), and responds `201`; otherwise it responds `204` and nothing happens. The frontend then issues `PUT /api/conversations/{id}/converse` with `{"trigger": "link_review"}` (no message), which builds a hidden synthetic user message (`kind: "link_review_trigger"`) containing the new links as compact JSON (capped at the **40** most recent) and streams the assistant's review: a summary of what was saved, detected clusters, and folder-organization proposals that the user confirms before anything changes.

### Clickable Choice Prompts

When the assistant asks a question with a small, determinate set of answers, it ends its message with a fenced code block whose info string is `choices` (one option per line, 2–5 options, each ≤60 chars):

````
Want me to create a "Couch Options" folder?

```choices
Yes, do it
No thanks
```
````

The frontend (`frontend/src/utils/choices.js`) strips this block and renders the options as buttons under the message. Clicking one sends the option text verbatim as the user's next message; typing a free-form reply is always possible. Only the latest assistant message gets live buttons; answered prompts render inactive with the chosen option indicated.

### Testing Link Reviews Locally

To force a review for a user (e.g. after you've just saved some links), reset their review stamp and reload the app with the chat pane visible:

```bash
mongosh --quiet --eval 'db.getSiblingDB("test").users.updateOne(
  {email: "you@example.com"},
  {$set: {lastLinkReviewAt: new Date(Date.now() - 24*3600*1000)}})'
```

Set the stamp to a time *before* the links you want reviewed were created (links older than the stamp don't count). Using `$unset` instead treats all of the user's links as new (capped at 40).

## License

Copyright 2022-2026 Linksort LLC. Linksort is source available under the
[Elastic License 2.0](LICENSE). You can read, change and run it yourself. You
can't offer it to others as a hosted or managed service.

The Inter fonts have their own license, the SIL Open Font License 1.1
([web](frontend/public/fonts/LICENSE),
[iOS](ios/LinksortKit/Sources/LinksortKit/Resources/Fonts/Inter-LICENSE.txt)).
So do the reading fonts on the web:
[Literata](frontend/public/fonts/Literata-LICENSE.txt),
[Source Serif](frontend/public/fonts/SourceSerif4-LICENSE.txt),
[Source Sans](frontend/public/fonts/SourceSans3-LICENSE.txt) and
[Atkinson Hyperlegible Next](frontend/public/fonts/AtkinsonHyperlegibleNext-LICENSE.txt).

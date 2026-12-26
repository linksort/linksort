# Linksort for iOS

A native SwiftUI client for [Linksort](https://linksort.com), the source-available,
AI-powered bookmarking service. It mirrors the web app feature-for-feature (see
[`PARITY.md`](PARITY.md)), ships a **Share Extension** for saving links from any
app, and bundles the **"Save to Linksort" Safari Web Extension**.

Free accounts can use the app and its extensions. The AI features come with
Linksort Plus (see *Plans*). The app sells it as an App Store subscription while
the server has that turned on, and otherwise says nothing about buying.

Publishing steps live in [`docs/APP_STORE.md`](docs/APP_STORE.md).
Agents: read [`AGENTS.md`](AGENTS.md).

| Target | Bundle id | What it is |
|---|---|---|
| `Linksort` | `com.linksort.Linksort` | The app (iPhone + iPad, iOS 17+) |
| `ShareExtension` | `com.linksort.Linksort.ShareExtension` | Share-sheet extension |
| `SafariExtension` | `com.linksort.Linksort.SafariExtension` | Safari Web Extension (MV2, with native messaging) |
| `LinksortKit` | local Swift package | Shared API client, models, Keychain, theme, components, chat helpers |
| `LinksortTests` | `com.linksort.LinksortTests` | Unit tests: app (filters, store, chat) + the Kit test sources |
| `LinksortUITests` | `com.linksort.LinksortUITests` | UI tests (mocked backend) |
| `LinksortKitTests` | package test target | Kit unit tests (decoding, NDJSON, errors, grouping, choices, hashing, tags) |

Team `894WNW97KQ`, URL scheme `linksort://` (incl. `linksort://oauth-callback`),
app group `group.com.linksort`, keychain access group
`$(AppIdentifierPrefix)com.linksort.Linksort`.

## Layout

```
ios/
├── Linksort.xcodeproj                # MARKETING_VERSION / CURRENT_PROJECT_VERSION set once at project level
├── LinksortKit/                      # Swift package (no third-party deps)
│   ├── Sources/LinksortKit/
│   │   ├── API/        APIClient, APIError, NDJSON stream parser, CSRF scraper, config (base URL)
│   │   ├── Models/     User, Link, Highlight, Folder, TagNode, Conversation/Message, requests, LinkQuery
│   │   ├── Keychain/   KeychainManager (shared access group)
│   │   ├── Theme/      Theme tokens, Inter fonts, buttons/inputs/chips/FlowLayout, SVG logo + icons
│   │   ├── Utilities/  cover-gradient hash, tag validation, date formats, URL/HTML helpers, HighlightScript (port of utils/highlights.js)
│   │   └── Chat/       groupMessages / processToolUsePairs / collapseToolRuns / ToolActivity copy / streaming accumulator / Choices parser
│   └── Tests/LinksortKitTests
├── Linksort/                         # the app
│   ├── App/        LinksortApp, AppState (session, launch flags, mock routes), RootView
│   ├── Store/      Store (react-query-like cache), ToastCenter
│   ├── Filters/    FilterState (+ UserDefaults persistence per folder+tag context)
│   ├── Navigation/ Router
│   ├── Components/ form inputs
│   ├── Features/   Auth, Shell (header, menus), Sidebar, Links (list, detail, article + highlights, Notebook), Chat, Graph, Account, Plus (prompt, paywall, App Store purchases), Extensions, Tour
│   ├── Testing/    MockServer (in-process fake API used by -UITestMock), FakeAppStore (stands in for StoreKit)
│   ├── Info.plist, PrivacyInfo.xcprivacy, Linksort.entitlements
│   └── Assets.xcassets (AppIcon1024.png must stay alpha-free)
├── ShareExtension/                   # ShareViewController + SwiftUI card + Action.js preprocessor
├── SafariExtension/                  # SafariWebExtensionHandler + web extension Resources/
├── LinksortTests/  LinksortUITests/
├── docs/APP_STORE.md                 # publishing checklist (accounts, listing, review notes, releases)
├── scripts/                          # see "Scripts" below
├── PARITY.md                         # web ↔ iOS checklist; update when porting features
└── AGENTS.md                         # conventions for humans/agents working here
```

## Requirements

- Xcode 16 or newer (the project uses file-system-synchronized groups), iOS 17 SDK.
  Developed with Xcode 27.1 / iOS 26 simulators; the simulators used throughout
  the scripts are **iPhone 17**, **iPhone 17 Pro Max** and **iPad Pro 13-inch (M5)**.
- If `xcodebuild` picks the wrong Xcode: `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- A Linksort account, free or Plus. It can be created in the app,
  which does not need Sign in with Apple for that (Guideline 4.8 is about
  third-party and social logins, and Linksort uses only its own accounts). A
  local backend without billing
  reports every feature as on.
- To run on a device: a provisioning profile for team `894WNW97KQ` that includes
  the app group and keychain sharing capabilities (automatic signing handles it).

## Build & test

From the [repository root](../README.md):

```bash
open ios/Linksort.xcodeproj                   # pick the "Linksort" scheme
# or from the command line:
cd ios
xcodebuild -scheme Linksort -destination 'platform=iOS Simulator,name=iPhone 17' build
xcodebuild -scheme Linksort -destination 'platform=iOS Simulator,name=iPhone 17' test
```

The `Linksort` scheme's Test action runs `LinksortTests` (which also compiles in
the `LinksortKit/Tests/LinksortKitTests` sources, so the Kit tests run on the
simulator too) and `LinksortUITests`. The Kit tests can also be run standalone
with `swift test` inside `LinksortKit/` or `scripts/kit-test.sh`. The UI tests
launch the app with `-UITestMock`, which swaps the network layer for an
in-process fake server (`Linksort/Testing/MockServer.swift`) and an in-memory
keychain, so they need no network or credentials.

`StoreKitPurchaseTests` buys, renews, refunds and restores with StoreKitTest and
`LinksortTests/Linksort.storekit`. Some simulator versions offer no products to
tests started by `xcodebuild` (iOS 26.4 and 26.5; 26.1 and 26.2 are reported to
work), and there the tests skip. To make sure they ran:

```bash
TEST_RUNNER_STOREKIT_REQUIRED=1 xcodebuild -scheme Linksort \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -parallel-testing-enabled NO test -only-testing:LinksortTests/StoreKitPurchaseTests
```

CI turns password AutoFill off in its simulator, because the offer to save a
password can cover what a test taps next. That also hides problems with typing a
password while AutoFill is on, so after a change to the sign-up form, run
`testSignUpSignsInAndShowsTheTour` and `testSignUpShowsServerErrorsUnderTheFields`
locally with AutoFill on (Settings > General > AutoFill & Passwords).

The share-sheet end-to-end test is opt-in (see *Testing the Share Extension*). The
UI tests also drive the article web view (long-press to select, the selection
pill, the mark popover, the Notebook sheet), so WebKit needs a moment on a cold
simulator; they wait up to ~25 s for it.

## Scripts

Run these from `ios/`. Use only synthetic data for test fixtures and keep
signing files, account details, archives and screenshots out of Git.

| Script | Purpose |
|---|---|
| `scripts/archive.sh [--no-upload]` | Release archive of app + extensions with automatic signing, then upload to App Store Connect via `xcodebuild -exportArchive` (`scripts/ExportOptions.plist`). `--no-upload` writes `build/export/Linksort.ipa` instead. `BUILD_NUMBER=n` overrides the build number. |
| `scripts/screenshots.sh` | App Store screenshots: builds a Debug app, boots the three simulators, sets a 9:41 status bar, signs in with `LINKSORT_EMAIL`/`LINKSORT_PASSWORD` against the real backend and captures six screens per device into `screenshots/<set>/` at the exact pixel sizes ASC requires. Options: `--sets`, `--skip-build`, `--delay`, `--base-url`, `--out`. |
| `scripts/kit-test.sh` | Runs the LinksortKit unit tests on macOS by calling Xcode's toolchain directly. |
| `scripts/typecheck-ios.sh` | Type-checks every target against the iOS Simulator SDK without producing an app (fast pre-flight when `xcodebuild` is unavailable). |
| `scripts/sim-run.sh [--mock\|--mock-signed-in] [--device "iPhone 17"] [--screenshot out.png]` | Compiles Kit + app with `swiftc`, assembles `Linksort.app` by hand, installs and launches it on a simulator. Extensions aren't built this way. |
| `scripts/sim-nav.sh "<route>" out.png` | Relaunches the mock-mode app at a given screen and screenshots it. |

`build/` and `screenshots/` are git-ignored.

## Launch arguments (Debug builds)

`AppState` reads these at launch (`Linksort/App/AppState.swift`):

| Argument | Effect |
|---|---|
| `-UITestMock` | Use `MockServer` + in-memory keychain; isolated, reset-on-launch settings; no welcome tour. Used by the UI tests. |
| `-MockSignedIn` | With `-UITestMock`: start already signed in. |
| `-MockLinkReview` | With `-UITestMock`: the first `POST /api/conversations/review` returns 201 and the review turn streams a reply ending in choice buttons. |
| `-MockFreePlan` | With `-UITestMock`: the stored session's account is on the free plan: every feature is off, one old chat exists, and `l2` has no summary yet. |
| `-MockLosesPlus` | With `-UITestMock -MockSignedIn`: the account has Plus at launch and is on the free plan from the moment the app goes to the background (or an AI request is refused, with `-MockUpgradeRequired`). It stays signed in. |
| `-MockUpgradeRequired` | With `-UITestMock`: the AI endpoints (conversations, converse, review, summarize) answer `402 upgrade_required`. The app shows the Plus prompt. Alone, the user refresh that follows still reports the features as on; with `-MockLosesPlus` it reports them as off. |
| `-MockRegainsPlus` | With `-UITestMock`: from the moment the app goes to the background, the account has Plus and nothing is refused. |
| `-MockAIUnanswered`, `-MockAIDeclined`, `-MockAIDeclinedElsewhere` | With `-UITestMock`: the account hasn't answered `AIConsentView` (an AI request is then answered 500, so tests notice it); has said no; or says no elsewhere after launch, so the first AI request is refused with 403. Otherwise it has allowed AI. |
| `-MockNoAutoTags`, `-MockUnsorted` | With `-UITestMock`: no link has auto tags; with `-MockUnsorted`, no folders or personal tags either. |
| `-MockSavesInBackground` | With `-UITestMock`: `l3` ("Mock Shared Link") is saved elsewhere when the app goes to the background. |
| `-MockChatFails` | With `-UITestMock`: `converse` answers 500. |
| `-MockCoverImages` | With `-UITestMock`: replaces the mock links with six (`c1`–`c6`) whose covers overflow their frame, two with a very tall image and two with a very wide one, generated locally and loaded from `file://` URLs. Used by `TileHitAreaUITests`. |
| `-MockAppStore` | With `-UITestMock`: the server sells through the App Store, for $10.00 a year. Without it `start` answers 404, as production does while purchases are off. The next five need it. |
| `-MockPurchase cancels\|fails\|waits` | How buying goes; `waits` is Ask to Buy. |
| `-MockPurchaseAlert` | Shows an alert like Apple's "You're all set" when buying. |
| `-MockConfirmFails`, `-MockConfirmRefused` | The server answers a paid transaction with 500 until the app has been in the background, or with 409. |
| `-MockHasEntitlement` | There is a subscription to restore. |
| `-MockPlanElsewhere` | The account got Plus on another device after launch: `start` answers 409. |
| `-MockBilling '<json>'` | With `-UITestMock`: replaces `user.billing`, to see a plan in Account. |
| `-MockRoute "<route>"` | Jump to a screen after launch (also as `linksort://mock/<route>`). Routes: `home`, `detail[?id=l1\|?index=0]`, `edit?id=l1`, `graph`, `account`, `extensions`, `sidebar`, `chat[?send=…]`, `newlink`, `tour`, `view?setting=condensed\|tall\|tiles`, `filters?favorite=1&search=…&tag=…&folder=…&page=…&group=day`. Honoured with `-UITestMock` or `-ScreenshotMode`. |
| `-ScreenshotMode -ScreenshotEmail e -ScreenshotPassword p` | Real backend, in-memory keychain, signs in with the given account, no tour or AI consent sheet (use an account that has allowed AI), honours `-MockRoute`. Used by `scripts/screenshots.sh`. Skips the automatic link review unless `-ScreenshotLinkReview` is also passed. |

Mock data: any email/password signs in (`wrongpass` → `400 Invalid credentials given.`)
as an account with Linksort Plus, except `free@example.com`, which is on the free
plan (see `-MockFreePlan`); `linksort://oauth-callback?token=mock-free-token` is the
web sign-in callback for the same free account (any other token is the Plus account);
links `l1` ("Mock First Link", favorite, with a seven-paragraph article, a note
and one highlight — so it appears in Notes & highlights) and `l2` (in folder
"Long Reads"); conversation `c1`; review conversation `rev`; the free account's conversation `old`. The highlight
endpoints (`POST/PATCH/DELETE /api/links/{id}/highlights[/{hid}]`) mutate the
in-memory links, and `GET /api/links` projects `highlights.{id,exact,note}`
without the corpus, like the real store.

## Pointing at a local backend

The API origin is a single constant, `LinksortConfig.baseURL`
(`LinksortKit/Sources/LinksortKit/API/APIConfig.swift`), which defaults to
`https://linksort.com`. Override it in one of two ways:

1. **Environment variable** (scheme → Run → Arguments → Environment):
   `LINKSORT_BASE_URL=http://localhost:8080` (`scripts/screenshots.sh --base-url` does this).
2. **Persisted override** shared with the extensions (app group defaults):
   `LinksortConfig.baseURLOverride = URL(string: "http://localhost:8080")`
   — or, in a DEBUG build, launch the app once with
   `-BaseURLOverride http://localhost:8080` (empty string clears it).
   The Share Extension reads the same value; both `Info.plist`s allow local
   networking. The Safari extension ignores it and **always talks to
   production** (see "Testing the Safari Web Extension").

Run the backend from the [repository root](../README.md) with
`docker compose up` or `air`. `NSAllowsLocalNetworking` is enabled in the app's `Info.plist`, so
plain-HTTP localhost works in the simulator. On a device use your Mac's LAN IP
and add an ATS exception if needed.

## Plans

Linksort has two plans, Free and Linksort Plus. A free account can use links,
folders, search, notes, highlights, the graph and both extensions. The AI
features come with Plus. The server says which of them an account has in
`user.features` (`assistant`, `autoTags`, `summaries`), having already accounted
for early members, trials, late payments and cancelled subscriptions
(`billing/entitlements.go` in the repository root).

- **The rule** is one method, `User.has(_:)` in LinksortKit (`Store.has` for the
  signed-in user). Nothing else is consulted, in particular not `plan`,
  `billing` or dates. A server with billing off reports every feature as on,
  and one too old to send `features` counts as the same.
- **The prompt** is one view, `PlusPrompt`. It says what Plus includes. While
  Plus can be bought it has a button that opens the paywall.
- **Chat.** Old chats stay readable. Without `assistant` no chat is created and
  no link review is started. Sending shows the prompt above the composer and
  keeps the draft (`ChatModel.draft`).
- **Link page.** An existing summary stays. Without `summaries` none is
  requested, and a link that could have one shows the prompt instead. A link
  with too little text to summarize shows neither, as with Plus.
- **Auto tags.** Existing ones stay. Without `autoTags` the tag tree, the link
  editor and the welcome tour don't promise new ones.
- **Losing Plus.** The user is refreshed at launch, on returning to the
  foreground, when Account opens, a few times after Apple's subscription sheet
  closes, on pull-to-refresh and in every mutation response, and the screens
  follow. Nobody is signed out.
- **`402 upgrade_required`** means the app's idea of the account was out of
  date. The screen that asked shows the prompt (a refused message goes back to
  the composer) and `AppState.handleUpgradeRequired` refreshes the user once.
  The request is not retried and the server's message is never shown.
- **Extensions.** Saving is part of the free plan. The server leaves out the auto
  tags when the account doesn't include them; the device doesn't check the plan.
- **Account** describes the plan from `user.billing` (`PlanSummary`), the only
  use of `billing` besides the warning before deleting the account.
- **Never about buying on the web**: no checkout or billing-portal links and no
  hint that Plus is sold elsewhere (Guideline 3.1.1). An account that pays on
  linksort.com is told only that it can manage the plan there. The extensions
  say nothing about buying at all.

### App Store purchases

`PlusPurchases` (`Features/Plus/`) does the buying, `StoreKitClient` is the only
code that calls StoreKit to buy, and `PaywallView` is the one paywall, opened
from the prompt and from Account. The product comes from the server and the price
from StoreKit; the app has neither of its own.

1. `POST /api/billing/apple/start` returns the product ID and the account's
   token. It is asked once per session, when something that offers Plus first
   appears, and again right before buying. A `404` means the server doesn't sell
   through the App Store, and the app shows no price, no button and no restore.
   Any other failure hides them quietly until the next return to the app. A
   `409` means the account has a plan, so the user is loaded again before Account
   says which.
2. StoreKit buys the product with that token.
3. The signed transaction goes to `POST /api/billing/apple/transactions`.
4. Only when the server has accepted it is the transaction finished, and the user
   is loaded again.

- **After buying** the paywall says so and stays until it is closed. Plus turns
  on under Apple's "You're all set". When the paywall closed itself at that
  moment it got stuck on a real iPhone, though never in the simulator. For the
  same reason `paywallSheet` belongs on a view that stays when the account gets
  Plus.
- **Paid but not confirmed.** Until step 4 StoreKit keeps the transaction. The
  app says that the payment went through and tries again after 5, 15 and 60
  seconds, then every five minutes, on every return to the app and at the next
  launch. A transaction the server refuses (400 or 409) isn't sent again until
  the next session, and isn't finished either.
- **Whose purchase it is.** People can share an Apple Account or a device.
  `Transaction.updates` is read from launch, but a transaction is only sent if
  its token is the signed-in account's (`AppAccountTokens`). "Restore purchases"
  sends what the Apple Account has whatever its token, and the server decides.
- **Ask to Buy** sends a request. The paywall says so, and nothing more can be
  bought until it is closed: a second request that is also approved can become a
  second subscription. Both end when it closes, because StoreKit never reports
  that a request was declined. An approval arrives in `Transaction.updates`, or
  at the next launch.
- **Deleting the account** doesn't stop Apple's billing. If Apple will charge
  again, or a payment is unconfirmed or was refused in this session, the app
  says so first and offers "Manage subscription". It also warns of a request to
  buy sent in this session, which may still be approved. It doesn't know of one
  from an earlier launch.

To try the paywall alone, use the mock: `-UITestMock -MockSignedIn -MockFreePlan
-MockAppStore -MockRoute account`.

For a whole purchase on one Mac, without Apple, the server has to trust Xcode's
signature. It can, but refuses to start that way with `PRODUCTION=1`:

1. Open `LinksortTests/Linksort.storekit` in Xcode and choose Editor > Save Public
   Certificate.
2. Make a throwaway key for the App Store Server API, which is never called:
   `openssl ecparam -genkey -name prime256v1 -noout | openssl pkcs8 -topk8 -nocrypt`.
3. Run the server from the repository root with `PRODUCTION=0`,
   `BILLING_PROVIDER=fake`, `BILLING_GRANDFATHER_BEFORE=2025-01-01T00:00:00Z`,
   `APPLE_BUNDLE_ID=com.linksort.Linksort`, `APPLE_APP_ID=1`,
   `APPLE_PRODUCT_IDS=com.linksort.plus.yearly`, `APPLE_ACCEPT_SANDBOX=false`,
   `APPLE_TEST_CERTIFICATE_FILE` (step 1), `APPLE_IAP_PRIVATE_KEY` (step 2), and
   any `APPLE_IAP_ISSUER_ID` and `APPLE_IAP_KEY_ID`.
4. Run the scheme **Linksort Local Store** in Xcode with
   `-BaseURLOverride http://localhost:8080`, and sign up.

Delete the test accounts of earlier runs first. StoreKit's local transaction IDs
can start at 0 again, and an old account that still owns the same ID makes the
server answer "This subscription belongs to another Linksort account".

Debug > StoreKit > Manage Transactions renews, refunds and approves. The server
learns only what the app sends it, and an Xcode purchase comes without renewal
information. `autoRenew` is then false, so such a plan says "Ends on", and
deleting the account doesn't warn that Apple's billing continues. The mock shows
"Renews on" and that warning. A real iPhone with a
sandbox Apple Account shows the rest: Apple's own sheets, the server asking
Apple, server notifications, and restoring after a reinstall.

### AI consent

No AI request leaves the app or the extensions until the account has allowed AI.
`user.aiConsent` is `null` or `{allowed, answeredAt}`, and
`PUT /api/users/ai-consent {allowed}` changes it for the app and the web.
`User.access(to:)` combines it with the plan: `needsPlus`, `unanswered`,
`declined` or `allowed`. Every AI feature checks for `allowed`.

- **Asking.** `AIConsentView` says what is sent and to whom. It opens by itself
  once per launch for an account with AI features and no answer, never over the
  welcome tour or anything else on screen. Free accounts are asked once they
  have Plus. Closing it stores nothing.
- **Until then** the chat and link pages without a summary show
  `AIConsentPrompt`, which opens the same sheet. Account shows the answer and
  changes it.
- **Auto tags** are made by the server while it saves a link, and it takes no
  answer for a yes. So a save sends `noAI: true` unless the account said yes.
  The page is still fetched.
- **Extensions** know only a token. The app leaves a fingerprint of the token of
  the account that said yes in the shared defaults (`AIConsentRecord`). A
  missing, unreadable or different one means `noAI: true`, and signing out
  clears it. An account that signed in only on the Safari extension's own page
  gets no auto tags on its saves until the app has been opened.
- **`403 ai_consent_declined`** means AI was turned off elsewhere. The app takes
  that as the answer and shows the prompt; a refused message goes back to the
  composer.

Keep the texts of `AIConsentView` in step with the privacy policy and the server.

To try it against a local backend, use the fake billing provider ("Testing
Locally with the Fake Provider" in the [root README](../README.md)): with
`BILLING_GRANDFATHER_BEFORE=2025-01-01T00:00:00Z` a newly created account is
free, opening its checkout URL gives it Plus, and opening its portal URL with
`?action=cancel_now` takes Plus away.

## Authentication model

- Sign in, sign up and forgot password are native screens. Sign-in calls
  `POST /api/users/sessions` (CSRF-exempt) and stores `user.token` in the shared Keychain. Every other request
  sends `Authorization: Bearer <token>`, which the backend treats as CSRF-exempt.
- Sign-up (`POST /api/users`) and forgot-password need the anonymous CSRF token;
  the client reads it from `<meta name="csrf">` on `/sign-up` / `/sign-in`
  (`CSRFScraper`). A new account is signed in with the token in the response, and
  the welcome tour opens.
- A `401` anywhere clears the token and returns to sign-in.
- **Late answers.** `APIClient` compares the token a request was sent with to the
  stored one when the answer arrives. If they differ, the session has ended and
  the request throws `APIError.cancelled`, whatever the answer was. Callers don't
  check the account themselves, and must not show `.cancelled` as an error.
  Within one session `Store.saveUser(_:answering:)` keeps a slow answer from
  undoing a newer one, such as a change to a folder, a tag, the profile or the
  plan. If nothing was stored since the request was sent, the answer is taken,
  whatever its date: servers' clocks can differ. If something was, the latest
  `updatedAt` wins, and with equal dates the request that was sent later, since
  the plan can change without a new date.
- **One session for the app and both extensions.** The shared Keychain item is
  the only place a token lives; `KeychainManager` never caches it in memory,
  because the Share Extension and the Safari extension's native host are
  separate processes that iOS keeps alive between uses — a cached copy there
  would outlive a sign-out or an account switch made in the app. Signing out
  (`AppState.signOut`) deletes the item, clears the in-memory store and the
  URL cache (the API session has no disk cache at all), so the next share or
  Safari save sees "Please sign in". Signing in as someone else replaces the
  item and the extensions save to the new account on their next use.
  `ShareExtensionUITests` proves all three transitions end to end, and that a
  free account, or one that loses Plus, can save from the share sheet.
- "Sign in with linksort.com" on the sign-in screen is the fallback
  `ASWebAuthenticationSession` flow via `https://linksort.com/oauth?redirect_uri=linksort://oauth-callback`.
  The token it returns is stored only after `GET /api/users` with that token
  has answered; a bad token offered this
  way never disturbs a session that is already signed in.

## AI chat

`Linksort/Features/Chat/` ports `hooks/chat.js`, `ChatSidepanel.jsx`,
`MessageList.jsx`, `MessageItem.jsx` and `MessageInput.jsx`:

- `PUT /api/conversations/{id}/converse` streams NDJSON (`textDelta` /
  `toolUseDelta`); `StreamingResponse` accumulates it and `MessageGrouping`
  merges assistant text + tool-use pairs into bubbles exactly like the web.
  A reply that fails halfway ends in `{"error":true}` and is treated like any
  other failed message.
- **Automatic link reviews.** When the chat pane is on screen (sheet on iPhone,
  trailing column on wide iPad) the app calls `POST /api/conversations/review`
  once per foreground session (`ChatModel.startLinkReviewIfDue`; the attempt
  flag resets when the app goes to the background). A `201` makes the returned
  `link_review` conversation active and sends `{"trigger":"link_review"}`; the
  hidden `link_review_trigger` user message is filtered out of the UI. A `204`
  is a no-op. The server-side 3-links / 4-hours gate lives in the backend. A
  review that fails or is interrupted shows no error, since nobody asked for it.
- **Clickable choice prompts.** `Choices.split` (port of `utils/choices.js`)
  strips a trailing ```` ```choices ```` block — including a partial one while
  streaming — and `ChoiceButtons` renders the options under the latest
  assistant bubble. Tapping sends the option text verbatim; answered prompts
  render inactive with the chosen option solid.
- Write tools (`create_folder`, `add_link_to_folder`, …) trigger user/link
  refetches through `ChatModel.onToolSuccess`.

## Notes and highlights

`Linksort/Features/Links/` ports `LinkView.jsx`, `NotebookPanel.jsx`,
`HighlightCard.jsx`, `SelectionToolbar.jsx`, `HighlightPopover.jsx` and
`LinkItemNoteCard.jsx`:

- The article (`corpus`, or the description when there is no corpus) renders
  in `ArticleWebView`, a self-sizing `WKWebView` with the web app's `.prose`
  CSS. `HighlightScript` (a plain-script port of `utils/highlights.js`) is
  injected into it: it anchors each highlight by its text quote (`exact` plus
  64 characters of `prefix`/`suffix`, whitespace-normalized, block boundaries
  counting as a space), wraps the matches in `<mark class="ls-highlight">`,
  reports document order and orphans, and posts selection / mark-tap events
  back through the `ls` message handler. `ArticleBridge` is the native side
  (`apply`, `describeSelection`, `paintPending`, `setActive`, `flash`,
  `markRect`).
- Selecting text shows the web's selection pill ("Highlight", "Highlight +
  note") under the selection; the same two actions are added to the native
  text-selection edit menu via `HighlightingWebView.buildMenu(with:)`. Creating
  a highlight paints a pending mark at once, posts
  `POST /api/links/{id}/highlights`, and the server's copy replaces it.
- Tapping a mark opens a popover (note, Edit note / Add note, Remove, Close).
- The **Notebook** holds "Your note" (auto-saved one second after the last
  keystroke) and one card per highlight in document order (note auto-saved,
  ⋯ menu with Add/Edit note, Copy text, Remove). It is a 20rem column beside
  the article when the page is wide enough (iPad with the sidebar), otherwise
  a bottom sheet; the "Notebook · n" toolbar toggle opens it. On wide layouts
  it opens by default when the link already has something written on it, and
  the user's last choice is remembered (`isNotebookVisible`).
- Tapping a card's quote (or a quote in the Notes & highlights list) scrolls
  the article to the mark and flashes it (`Router.pendingHighlightId` for
  the `/links/{id}#h=…` deep link).
- Every highlight endpoint returns the whole link; `Store` replaces the detail
  cache, patches cached lists and invalidates the Notes & highlights list.

## Testing the Share Extension

Simulator or device:

1. Run the `Linksort` scheme once and sign in (this puts the token in the shared Keychain).
2. Open Safari (or Notes with a URL, Messages, etc.), tap **Share**, and choose
   **Linksort** (first time: *More → enable Linksort*).
3. The card shows a spinner, then a big ✓ "Saved to Linksort" and auto-dismisses
   after ~1.5 s. Tap the folder button or ★ before it dismisses to organize the
   link (that keeps the sheet open until you tap Done).
   - Not signed in → "Please sign in to the Linksort app first." + **Open Linksort**.
   - Non-http(s) content → "This cannot be saved to Linksort".
   - Duplicate link (`400 This link has already been saved.`) counts as success.
   - `401/403` → "It looks like you'll have to sign in again." and the token is cleared.

To debug it in Xcode, choose the `ShareExtension` scheme (Xcode auto-creates one),
pick **Safari** as the host app when prompted, and share a page.

**End-to-end test.** `LinksortUITests/ShareExtensionUITests.swift` runs the real
app and the real extension against `FakeLinksortServer`, a small HTTP server
hosted inside the test runner (the extension is a separate process and cannot
see `MockServer`). It signs in as A, shares a page from Safari and checks the
server saw `Bearer token-a`; signs out and checks the share sheet says "Please
sign in"; signs in as B and checks the next save carries `token-b`. A second
test signs in as `free@example.com` (saved), then as A (saved), then makes the
server report A as free and returns to the app (still signed in, and saved
again). They drive Safari and the system share sheet, so they are opt-in:

```bash
TEST_RUNNER_SHARE_E2E=1 xcodebuild -scheme Linksort \
  -destination 'platform=iOS Simulator,name=iPhone 17' test \
  -only-testing:LinksortUITests/ShareExtensionUITests
```

They take about three minutes, use the simulator's real Keychain and app-group
defaults (restored afterwards), and were written against iOS 26's Safari (the
"⋯" page menu). The app's DEBUG-only `-BaseURLOverride <origin>` launch
argument is what points the app *and* the extensions at the in-runner server
(it writes `LinksortConfig.baseURLOverride`; pass `""` to clear it) — the same
switch works for a local backend.

Safari pages are pre-processed by `ShareExtension/Action.js`, which passes
`{URL, title, favicon, description, image}` to the extension so saved links get
rich metadata; other apps provide a plain URL (or text containing one).

## Testing the Safari Web Extension

1. Build & run the `Linksort` app on the simulator/device and sign in.
2. Enable the extension: **Settings → Apps → Safari → Extensions → Linksort**
   (older iOS: Settings → Safari → Extensions). Allow it on linksort.com / all websites.
   The in-app **Browser Extension** screen (gear menu) links to Settings.
3. In Safari, open any page, tap the **aA / puzzle-piece** button in the address
   bar, and choose **Linksort**. The popover shows a ✓ when the page is saved.

The extension's options page has its own sign-in form, for free and Plus
accounts alike.

`options.js`, `popover.js` and `manifest.json` have `https://linksort.com`
hard-coded (the Safari copy is not built from `LinksortConfig`), so
`-BaseURLOverride` does not reach them: even when the app uses a local
backend, a link saved in Safari goes to the production site. To try the
extension against a local backend, change those three origins by hand for the
session and **do not commit the change**. Never test against production.

Because the extension's `token.js` asks the native handler
(`SafariWebExtensionHandler`) for the token via `browser.runtime.sendNativeMessage`,
signing into the app signs the extension in too — and signing out of the app
signs it out. Whenever the native host answers, its answer is authoritative:
a token the options page stored in `chrome.storage.local` (email/password
form) is only used when native messaging is unavailable, as in the Chrome and
Firefox builds, and it is discarded as soon as the host reports that the app
has no token. To debug the extension's JS, enable
*Settings → Safari → Advanced → Web Inspector* and inspect the popover from
Safari on the Mac (Develop menu).

## Releasing

Full checklist: [`docs/APP_STORE.md`](docs/APP_STORE.md). The short version:

1. Bump `CURRENT_PROJECT_VERSION` (build number — must increase on every upload;
   currently `8`) and, for a new release, `MARKETING_VERSION` in the project
   build settings (both apply to the app and both extensions). Or pass
   `BUILD_NUMBER=n` to the script.
2. `xcodebuild … test` green.
3. `scripts/archive.sh` (or Xcode Product ▸ Archive ▸ Distribute). "Redundant
   Binary Upload" means the build number was already used — bump and retry.
4. TestFlight → listing/screenshots (`scripts/screenshots.sh`) → submit.

Things App Review depends on that are already in the repo: alpha-free 1024pt
icon, `PrivacyInfo.xcprivacy` in all three targets, `ITSAppUsesNonExemptEncryption = NO`,
account deletion in the app, only Linksort's own accounts (no third-party or
social login, so Guideline 4.8 does not call for Sign in with Apple), and no
purchasing or calls to purchase anywhere in the app or its extensions. The
in-app purchase rules are an open review risk: see `docs/APP_STORE.md`.

## Design

[`Theme.swift`](LinksortKit/Sources/LinksortKit/Theme/Theme.swift) ports the
[Chakra theme](../frontend/src/theme/theme.js) and the tokens in
[`DESIGN.md`](../DESIGN.md): brand/gray palettes (gray.600 is
`#666666`), the highlighter yellows (`highlight.100/200`, the only non-blue,
non-gray colour in the chrome), radii, spacing (4rem header, 3rem toolbar,
20rem Notebook), shadows, the cover-gradient palette and Inter (bundled TTFs,
registered at launch with CoreText; falls back to SF).
Icons map to SF Symbols; the custom web icons (folder, tag, graph, logo…) are
drawn from their SVG path data (`SVGPath.swift`). Light theme only, like the web.

## Notes

- Sort/group/view settings are persisted per `folderId + tagPath` context in
  `UserDefaults`, exactly like the web's localStorage keys.
- HTML (`summary`, `corpus`) is rendered in a self-sizing `WKWebView` with the
  web app's `.prose` CSS embedded; assistant Markdown is rendered natively.
- The graph is a native `Canvas` + force simulation (pan, pinch, tap, drag nodes)
  with the web's pastel cluster palette (one colour per top-level tag).
  When no link has auto tags, folders and personal tags connect the links instead.
- A container's `accessibilityIdentifier` in SwiftUI overrides its children's
  unless the container is an accessibility element itself; containers that
  carry an identifier use `.accessibilityElement(children: .contain)` first.

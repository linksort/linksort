# Linksort for iOS

A native SwiftUI client for [Linksort](https://linksort.com), the source-available,
AI-powered bookmarking service. It mirrors the web app feature-for-feature (see
[`PARITY.md`](PARITY.md)), ships a **Share Extension** for saving links from any
app, and bundles the **"Save to Linksort" Safari Web Extension**.

**The app needs a Linksort Plus account.** For the first release, accounts on
the free plan cannot sign in to the app or its extensions (see *Plans*). The
app sells nothing and has no prices, purchase buttons or purchase links.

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
│   ├── Features/   Auth, Shell (header, menus), Sidebar, Links (list, detail, article + highlights, Notebook), Chat, Graph, Account, Extensions, Tour
│   ├── Testing/    MockServer (in-process fake API used by -UITestMock)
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
- A Linksort account with Linksort Plus. Accounts are created on the web: the
  app has no sign-up flow in this release. That is a choice, not an App Store
  requirement (Guideline 4.8 is about third-party and social logins, and
  Linksort uses only its own accounts). A local backend without billing
  reports every account as Plus.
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
| `-MockFreePlan` | With `-UITestMock`: the stored session's account is on the free plan. With `-MockSignedIn` this is a token saved while the account still had Plus: the app goes straight to the sign-in screen with the Plus notice. |
| `-MockLosesPlus` | With `-UITestMock -MockSignedIn`: the account has Plus at launch and is on the free plan from the moment the app goes to the background (or an AI request is refused, with `-MockUpgradeRequired`), so returning to the app signs it out with the notice. |
| `-MockUpgradeRequired` | With `-UITestMock`: the AI endpoints (conversations, converse, review, summarize) answer `402 upgrade_required`. Alone, the account still has Plus and the app shows "This isn't available right now."; with `-MockLosesPlus` the user refresh that follows says `free` and the app signs out. |
| `-MockCoverImages` | With `-UITestMock`: replaces the mock links with six (`c1`–`c6`) whose covers overflow their frame, two with a very tall image and two with a very wide one, generated locally and loaded from `file://` URLs. Used by `TileHitAreaUITests`. |
| `-MockRoute "<route>"` | Jump to a screen after launch (also as `linksort://mock/<route>`). Routes: `home`, `detail[?id=l1\|?index=0]`, `edit?id=l1`, `graph`, `account`, `extensions`, `sidebar`, `chat[?send=…]`, `newlink`, `tour`, `view?setting=condensed\|tall\|tiles`, `filters?favorite=1&search=…&tag=…&folder=…&page=…&group=day`. Honoured with `-UITestMock` or `-ScreenshotMode`. |
| `-ScreenshotMode -ScreenshotEmail e -ScreenshotPassword p` | Real backend, in-memory keychain, signs in with the given account, no tour, honours `-MockRoute`. Used by `scripts/screenshots.sh`. Skips the automatic link review unless `-ScreenshotLinkReview` is also passed. |

Mock data: any email/password signs in (`wrongpass` → `400 Invalid credentials given.`)
as an account with Linksort Plus, except `free@example.com`, which is on the free
plan and is turned away; `linksort://oauth-callback?token=mock-free-token` is the
web sign-in callback for the same free account (any other token is the Plus account);
links `l1` ("Mock First Link", favorite, with a seven-paragraph article, a note
and one highlight — so it appears in Notes & highlights) and `l2` (in folder
"Long Reads"); conversation `c1`; review conversation `rev`. The highlight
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
   Extensions read the same value; both `Info.plist`s allow local networking.

Run the backend from the [repository root](../README.md) with
`docker compose up` or `air`. `NSAllowsLocalNetworking` is enabled in the app's `Info.plist`, so
plain-HTTP localhost works in the simulator. On a device use your Mac's LAN IP
and add an ATS exception if needed.

## Plans

Linksort has two plans, Free and Linksort Plus. The server puts the account's
current plan in the user JSON as `plan` (`"free"` or `"plus"`), having already
accounted for early members who have Plus at no charge, trials, late payments
and cancelled subscriptions (`billing/entitlements.go` in the repository root).

For the first release only accounts with Linksort Plus can use the app:

- **The rule** is one property, `User.canUseApp` in LinksortKit: every account
  except `plan == "free"`. A missing plan (an older server, or billing off) or
  an unfamiliar value is let in. Nothing else is consulted, in particular not
  `billing.status`, dates or `features`.
- **Signing in.** Both ways in apply it: email and password (`AppState.signIn`),
  and "Sign in with linksort.com" (`AppState.handleOAuthCallback`, which asks
  the server whose token came back with `APIClient.getUser(token:)` *before*
  storing it). A free account stays on the sign-in screen and reads "This app
  is for Linksort Plus members. This account doesn't have Linksort Plus."
  (`User.plusRequiredMessage`, shown by `SignedOutNotice` and announced to
  VoiceOver). Its token never reaches the Keychain, so the extensions stay
  signed out too. Someone who gets Plus later simply signs in again.
- **Losing Plus.** Every user the server sends passes through `Store.user`:
  at launch, on returning to the foreground, on pull-to-refresh and in every
  mutation response. A successful response that says `"free"` ends the session
  exactly as Sign out does and shows the same notice. A network failure, a
  timeout or a server error never signs anyone out.
- **`402 upgrade_required`.** `AppState.handleUpgradeRequired` refreshes the
  user once. If the plan is now `"free"` the app signs out as above; otherwise
  it shows one neutral toast, "This isn't available right now." The refused
  request is not retried, and the server's message, which says to upgrade, is
  never shown.
- **Safari extension.** Its options page has its own sign-in form and stores
  the token itself, so `options.js` applies the same rule to the `user.plan` in
  the sign-in response before `LinksortToken.setToken`.
- **Share Extension.** It has no sign-in form; once the app has removed the
  token it says "Please sign in to the Linksort app first."
- **Nothing about buying.** No prices, "Upgrade" or "Subscribe" buttons,
  StoreKit, checkout or billing-portal links, or instructions to get Plus
  elsewhere, in the app or either extension. The web's Plan section on the
  Account page is not ported.

If someone loses Plus and does not open the app, the extensions keep saving
until they do. That is accepted for this release: saving links is free on the
web, and there is no plan check on each save.

To try it against a local backend, use the fake billing provider ("Testing
Locally with the Fake Provider" in the [root README](../README.md)): with
`BILLING_GRANDFATHER_BEFORE=2025-01-01T00:00:00Z` a newly created account is
free, opening its checkout URL gives it Plus, and opening its portal URL with
`?action=cancel_now` takes Plus away.

## Authentication model

- Sign in and forgot password are native screens (there is no in-app sign-up). Sign-in calls
  `POST /api/users/sessions` (CSRF-exempt) and, if the account may use the app
  (see *Plans*), stores `user.token` in the shared Keychain. Every other request
  sends `Authorization: Bearer <token>`, which the backend treats as CSRF-exempt.
- Forgot-password needs the anonymous CSRF token; the client scrapes it from
  `<meta name="csrf">` on `/sign-up` / `/sign-in` (`CSRFScraper`). The Kit also
  exposes `APIClient.signUp` for completeness, but the app does not use it.
- A `401` anywhere clears the token and returns to sign-in.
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
  free account turned away at sign-in, or an account that loses Plus, leaves
  the share sheet signed out.
- "Sign in with linksort.com" on the sign-in screen is the fallback
  `ASWebAuthenticationSession` flow via `https://linksort.com/oauth?redirect_uri=linksort://oauth-callback`.
  The token it returns is stored only after `GET /api/users` with that token
  has answered with an account that may use the app; a bad token offered this
  way never disturbs a session that is already signed in.

## AI chat

`Linksort/Features/Chat/` ports `hooks/chat.js`, `ChatSidepanel.jsx`,
`MessageList.jsx`, `MessageItem.jsx` and `MessageInput.jsx`:

- `PUT /api/conversations/{id}/converse` streams NDJSON (`textDelta` /
  `toolUseDelta`); `StreamingResponse` accumulates it and `MessageGrouping`
  merges assistant text + tool-use pairs into bubbles exactly like the web.
- **Automatic link reviews.** When the chat pane is on screen (sheet on iPhone,
  trailing column on wide iPad) the app calls `POST /api/conversations/review`
  once per foreground session (`ChatModel.startLinkReviewIfDue`; the attempt
  flag resets when the app goes to the background). A `201` makes the returned
  `link_review` conversation active and sends `{"trigger":"link_review"}`; the
  hidden `link_review_trigger` user message is filtered out of the UI. A `204`
  is a no-op. The server-side 3-links / 4-hours gate lives in the backend.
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
test signs in as `free@example.com` (turned away, and the share sheet says
"Please sign in"), then as A (saved), then makes the server report A as free and
returns to the app (signed out with the notice, and the share sheet says "Please
sign in" again). They drive Safari and the system share sheet, so they are opt-in:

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

The extension's options page has its own sign-in form. It turns a free
account away with the same message as the app, before it stores anything
(see *Plans*).

`options.js`, `popover.js` and `manifest.json` have `https://linksort.com`
hard-coded (the Safari copy is not built from `LinksortConfig`), so
`-BaseURLOverride` does not reach them. To try the extension against a local
backend, change those three origins by hand for the session and **do not
commit the change**. Never test against production.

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
- A container's `accessibilityIdentifier` in SwiftUI overrides its children's
  unless the container is an accessibility element itself; containers that
  carry an identifier use `.accessibilityElement(children: .contain)` first.

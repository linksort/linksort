# Working on Linksort for iOS

Read the [root instructions](../AGENTS.md) for the shared workflow and commit
conventions. Run the commands below from `ios/` unless noted. Paths into the
web client, Go code and Swagger documentation are relative to the repository root.

## Source of truth

- The iOS app mirrors the web client in [frontend/src](../frontend/src/).
  Keep shared behavior in sync and record deliberate differences in
  [PARITY.md](PARITY.md). Each Swift file's header comment names the web
  file it mirrors (`/// \`MessageItem.jsx\``) — keep that convention.
- API contract: [Swagger](../docs/swagger.yaml) and [handlers](../handler/). Response
  envelopes are `{"user": …}`, `{"link": …}`, `{"conversation": …}` etc.
  (`Models/Requests.swift` bottom). Decoders are lenient (`decodeIfPresent` with
  defaults) so new optional server fields never break old clients.
- Design tokens come from `frontend/src/theme/theme.js` → `Theme.swift`. Don't
  invent colours/radii; add a token if the web has one.

## Conventions

- Swift 5 mode, SwiftUI + `@Observable` models, async/await, `URLSession`.
  **No third-party dependencies.** No `WKWebView` for primary UI (only for the
  `.prose` HTML fragments and `SFSafariViewController`).
- Anything shared by the app, the extensions and the tests goes in
  `LinksortKit`. The app's `Linksort/` must not be imported by the extensions.
- `typealias Link = LinksortKit.Link` (`App/Typealiases.swift`); use
  `SwiftUI.Link` for the view. `SortOrder` is `LinkSortOrder` to avoid the
  Foundation clash.
- All authenticated calls use `Authorization: Bearer` (CSRF-exempt). A `401`
  anywhere must sign the user out (`APIClient.unauthorizedHandler`), unless it
  answers a request made with a token that has since been replaced.
- Free accounts can use the app and both extensions; the AI features come with
  Linksort Plus. Decide with `User.has(_:)` (`Store.has` in the app), which
  reads the server's `user.features`; never use `plan`, `billing` or dates
  (`billing` only describes the plan in Account). Don't
  send an AI request the account doesn't include, and where a screen would
  have shown one, use the shared `PlusPrompt`. A `402 upgrade_required` shows
  that prompt and never ends the session; the server's message is never shown.
- Plus is bought only through `PlusPurchases` and `PaywallView` (README → *App
  Store purchases*). Never finish a transaction before the server has accepted
  it, and never send one by itself for another account's token. No price or
  product ID in the app's code. Nothing about buying may show unless
  `PlusPurchases.offer` is set, and never mention buying on the web. The
  extensions say nothing about buying.
- The shared Keychain item is the *only* place a token lives, and nothing may
  cache it: the Share Extension and the Safari native host are long-lived
  processes, so a copy there would survive the app's sign-out or an account
  switch. `KeychainManager` reads the Keychain on every call; `token.js`
  treats the native host's answer as authoritative. If you add another
  component that needs the token, read it through `KeychainManager` at the
  moment of use. `ShareExtensionUITests` (opt-in, see README) is the proof.
- Launch-argument-driven behaviour (`-UITestMock`, `-ScreenshotMode`, …) lives
  in `AppState` and is DEBUG-only where it touches credentials. Never commit
  credentials; the beta screenshot account's password is passed via env vars.
- Anything that runs *inside* the article `WKWebView` (highlight anchoring,
  selection reporting) lives in `LinksortKit/Utilities/HighlightScript.swift`
  as a plain script mirroring `frontend/src/utils/highlights.js`; keep the two
  in step (same `AFFIX_LENGTH`, block-tag list, prefix/suffix scoring). The
  native side only talks to it through `ArticleBridge`.
- Accessibility identifiers on *containers* must be preceded by
  `.accessibilityElement(children: .contain)`; otherwise SwiftUI copies the
  container's identifier onto every child and the UI tests can't find them.
- `AppIcon1024.png` must not have an alpha channel (App Store rejects it).
- Keep the three `PrivacyInfo.xcprivacy` files truthful if you add data
  collection or required-reason APIs.

## Verify before committing

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -scheme Linksort -destination 'platform=iOS Simulator,name=iPhone 17' test
```

That runs Kit + app unit tests and the UI tests against `MockServer`. For
anything touching sign-in/sign-out or the extensions also run the opt-in
share-sheet end-to-end test (`TEST_RUNNER_SHARE_E2E=1 … -only-testing:LinksortUITests/ShareExtensionUITests`,
~5 min, drives Safari). Add:

- a Kit test for parsing/model changes (`LinksortKit/Tests/LinksortKitTests`),
- an app test for `Store`/`FilterState`/`ChatModel` logic (`LinksortTests`,
  which uses a `URLProtocol` fake),
- a route in `Linksort/Testing/MockServer.swift` + a UI test for new screens
  (the mock's `l1` has an article, a note and a highlight; highlight routes
  mutate its in-memory list, so tests that remove/add highlights stay
  self-contained per launch).

For a quick look without a full test run: `scripts/sim-nav.sh "<route>" out.png`
after building, or `xcrun simctl launch … -UITestMock -MockSignedIn -MockRoute <route>`.
Screenshots of the live backend: `LINKSORT_EMAIL=… LINKSORT_PASSWORD=… scripts/screenshots.sh --sets iphone-6.3`.

## Porting a web change — checklist

1. From the repository root, inspect `git diff` and
   `git log -- frontend/src handler model payload` for related changes.
2. Update models and requests in `LinksortKit/Sources/LinksortKit/Models`
   and client methods in `LinksortKit/Sources/LinksortKit/API/APIClient.swift`.
3. State in the matching `@Observable` (`Store`, `FilterState`, `ChatModel`,
   `AppState`), view in `Linksort/Features/<Area>`.
4. `MockServer` route (+ a flag like `-MockLinkReview` if the behaviour is
   conditional) so UI tests and `sim-nav.sh` can exercise it offline.
5. Update tests, the `PARITY.md` row and the README if user-visible. Run the
   scheme tests above. Use the `ios:` prefix for native-only commits.

## Releasing

See `docs/APP_STORE.md`. Bump `CURRENT_PROJECT_VERSION` on every upload (or
`BUILD_NUMBER=n scripts/archive.sh`); `MARKETING_VERSION` per release.
Do not upload a build or publish the app without explicit approval.

## Known on-device verification gaps

Listed at the bottom of `PARITY.md` (app-group signing, Share Extension
`openURL:` hop, Safari native messaging, forgot-password CSRF scrape, very long
corpora in `WKWebView`, graph with ~1000 nodes). The app has been run on a
physical iPhone and uploaded to TestFlight; those items are "watch for", not
"known broken".

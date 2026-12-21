# Working on Linksort for iOS

Short orientation for humans and coding agents. The README covers *what* exists;
this covers *how we work on it*.

## Source of truth

- The iOS app is a port of the web app in the `linksort` repo
  (`frontend/src/…`, Go backend). When a feature lands there, port it here and
  tick it off in `PARITY.md`. Each Swift file's header comment names the web
  file it mirrors (`/// \`MessageItem.jsx\``) — keep that convention.
- API contract: the backend's `docs/swagger.yaml` and `handler/*`. Response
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
  anywhere must sign the user out (`APIClient.unauthorizedHandler`).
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

1. `git log` in the `linksort` repo; read the touched `frontend/src` files and
   any new handler/model fields.
2. Models/requests in `LinksortKit/Models`, client method in `APIClient`.
3. State in the matching `@Observable` (`Store`, `FilterState`, `ChatModel`,
   `AppState`), view in `Linksort/Features/<Area>`.
4. `MockServer` route (+ a flag like `-MockLinkReview` if the behaviour is
   conditional) so UI tests and `sim-nav.sh` can exercise it offline.
5. Tests, `PARITY.md` row, README section if user-visible, commit, push.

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

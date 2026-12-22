# Working on the Linksort browser extension

Read the [root instructions](../AGENTS.md) for the shared workflow and commit
conventions. Run the commands below from `ext/` unless noted. Paths into the
Go code and the web client are relative to the repository root.

## Source of truth

- The extension is plain Manifest V3 HTML, CSS and JavaScript in `src/`.
  There is no bundler, package manager, transpiler or test suite. What is in
  `src/` is exactly what ships: `make zip` puts the files of `src/` at the
  root of `build/ext.zip`.
- `src/popover.js` saves the active tab; `src/options.js` signs in and out.
  Both hard-code `BASE_URI = https://linksort.com`, and `manifest.json`
  grants `host_permissions` for that origin only.
- API contract: [Swagger](../docs/swagger.yaml), [`handler/oauth/`](../handler/oauth/)
  (sign-in redirect), [`handler/link/`](../handler/link/) (`POST /api/links`)
  and the CORS setup in [`handler/handler.go`](../handler/handler.go). The
  root guide lists what the server must keep compatible for released
  versions.
- The Safari extension in
  [`ios/SafariExtension/Resources/`](../ios/SafariExtension/Resources/) is a
  separate MV2 copy with native messaging and its own sign-in. Check it when
  you change the popup or options page, but do not try to share files.

## Conventions

- Use only `chrome.*` APIs that Chrome and Firefox both support in MV3. Keep
  the content security policy in `manifest.json` (`script-src 'self'`): no
  inline scripts, no remote code.
- Authenticated calls send `Authorization: Bearer <token>`, which is
  CSRF-exempt. The token is the user's API token, stored in
  `chrome.storage.local` under `token`; `"NULL"` means signed out.
- Don't add permissions casually. Each one shows up in store review and in
  the install prompt.
- Do not refactor or reformat the extension while doing unrelated work; a
  release needs a store review.
- Use the `ext:` prefix for extension-only commits. Never commit packaged
  archives, store credentials, signing keys or `.pem` files.

## Checking a change

1. `python3 -m json.tool src/manifest.json >/dev/null` (or `jq . src/manifest.json`).
2. `node --check src/popover.js && node --check src/options.js`.
3. Optional: `npx web-ext lint --source-dir src` for Firefox's validator. It
   currently reports that MV3 requires `browser_specific_settings.gecko.id`
   (see README).
4. Load `src/` unpacked in Chrome and Firefox (see README), sign in, and save
   a page. Saving the same page again must also show the check mark.
5. If the server contract changed, run `go test ./...` from the root as well.

## Releasing

Bump `version` in `src/manifest.json`, run `make clean zip`, and upload
`build/ext.zip` to the Chrome Web Store and Firefox Add-ons. Uploading and
publishing need the owner's store accounts and approval; agents must not do
it.

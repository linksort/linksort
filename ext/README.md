# Browser Extension

This browser extension allows users to save links to Linksort as they browse.
Learn more at [Linksort](https://linksort.com). It is the Chrome, Brave and
Firefox extension linked from the web app's Browser Extension page
([`frontend/src/pages/Extensions.jsx`](../frontend/src/pages/Extensions.jsx)).
The Safari extension is part of the [iOS app](../ios/README.md).

See [AGENTS.md](AGENTS.md) for conventions and the [root README](../README.md)
for the rest of the repository.

## Layout

```
ext/
├── Makefile
└── src/                 # The extension as it ships (Manifest V3)
    ├── manifest.json
    ├── popover.html/css/js   # Toolbar popup: saves the active tab
    ├── options.html/css/js   # Options page: sign in and sign out
    └── icons, fonts, hushed-face.svg
```

## How it works

1. The options page opens `https://linksort.com/oauth?redirect_uri=https://linksort.com/oauth`
   in a new tab. If the browser already has a Linksort session the server
   redirects immediately; otherwise the user signs in on that page.
2. The server redirects to `https://linksort.com/oauth?token=<API token>`.
   The extension sees the navigation through `webNavigation`, stores the
   token in `chrome.storage.local` and closes the tab.
3. Clicking the toolbar icon sends `POST https://linksort.com/api/links` with
   `Authorization: Bearer <token>` and the tab's title, URL and favicon.

The server side lives in [`handler/oauth/`](../handler/oauth/) and
[`handler/link/`](../handler/link/).

## Build

From the [repository root](../README.md):

```bash
cd ext

# To build build/ext.zip from src/
make zip

# To clean
make clean
```

`make zip` needs `zip`. There is no other tooling and no build step.

## Load unpacked

- Chrome or Brave: open `chrome://extensions`, enable Developer mode, choose
  Load unpacked and select `ext/src`. Use the reload button after changes.
- Firefox: open `about:debugging#/runtime/this-firefox`, choose Load
  Temporary Add-on and select `ext/src/manifest.json`. The add-on is removed
  when Firefox restarts. `npx web-ext run --source-dir src` does the same in
  a fresh profile.

## Testing against a local server

The extension talks only to production. `BASE_URI` in `src/popover.js` and
`src/options.js`, `host_permissions` in `src/manifest.json` and the
`hostEquals` filter in `src/options.js` are all `linksort.com`, and the
server only accepts `redirect_uri` values that start with
`https://linksort.com` (`isValidRedirectURI` in `handler/oauth/oauth.go`),
so the sign-in flow cannot complete against `docker compose up`.

To try saving against a local server without committing changes:

1. Run `docker compose up` from the root (http://localhost:8000), sign up,
   and copy the token under API Access on the Account page.
2. In a scratch copy of `src/`, set `BASE_URI` in `popover.js` to
   `http://localhost:8000` and add `http://localhost:8000/` to
   `host_permissions`. The API allows cross-origin requests from extension
   origins.
3. Load the copy unpacked, open its options page, and in that page's
   developer console run `chrome.storage.local.set({ token: "<token>" })`.
4. Use the toolbar button and check that the link appears in the local app.

Against production, load `src/` unchanged and sign in with a test account.

## Releasing

The repository does not contain store credentials or listing metadata. As far
as the code shows:

1. Bump `version` in `src/manifest.json`.
2. `make clean zip`.
3. Upload `build/ext.zip` to the
   [Chrome Web Store listing](https://chrome.google.com/webstore/detail/linksort/kihaljlbpfihdkajmmkmlkpjpipcabcn)
   (also used for Brave) and to
   [Firefox Add-ons](https://addons.mozilla.org/en-US/firefox/addon/linksort/).

Not verified: which version is currently published in each store, and
whether the stores accept this manifest. `npx web-ext lint --source-dir src`
reports an error because Firefox requires `browser_specific_settings.gecko.id`
for Manifest V3, which `manifest.json` does not set.

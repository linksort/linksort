# Publishing Linksort on the App Store

A step-by-step checklist for shipping `ios/` (app + Share Extension +
Safari Web Extension) to TestFlight and the App Store. Everything that can be
prepared in the repo already is; the rest happens in Xcode and App Store Connect.

## 0. What's already done in the repo

| Requirement | Where |
|---|---|
| Bundle IDs `com.linksort.Linksort`, `.ShareExtension`, `.SafariExtension`, team `894WNW97KQ`, automatic signing | `Linksort.xcodeproj` |
| App Groups (`group.com.linksort`) + Keychain Sharing entitlements for app and extensions | `*/*.entitlements` |
| 1024×1024 app icon **without alpha** (App Store rejects icons with transparency) | `Linksort/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png` |
| Privacy manifests (`UserDefaults` required-reason API `CA92.1`; collected data: email, name, user content; no tracking) | `Linksort/PrivacyInfo.xcprivacy`, `ShareExtension/…`, `SafariExtension/…` |
| Export compliance — HTTPS only, so `ITSAppUsesNonExemptEncryption = NO` (skips the encryption question on every upload) | `*/Info.plist` |
| Single version/build number shared by app and extensions (Apple requires them to match) | `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in the project build settings |
| Account deletion (Guideline 5.1.1(v)) | Account → Danger → Delete account |
| No in-app account creation, so Sign in with Apple (Guideline 4.8) is not required | sign-in only; users register at linksort.com |
| iPad support with proper layouts; Dynamic Type; VoiceOver labels | — |
| Screenshot generator | `scripts/screenshots.sh` |
| Archive & upload script | `scripts/archive.sh` (+ `scripts/ExportOptions.plist`) |

## 1. One-time account setup

1. **Apple Developer Program** — make sure the Apple ID you'll use is a member of
   team `894WNW97KQ` with the *Admin* or *App Manager* role (Account Holder for
   agreements): https://developer.apple.com/account.
2. **Xcode → Settings → Accounts** — sign in with that Apple ID and select the
   team. Xcode then creates/updates the *Apple Distribution* certificate and the
   three App IDs with their capabilities the first time you archive
   (`-allowProvisioningUpdates`).
   - If App Groups fail to provision automatically, create the group once at
     *Certificates, Identifiers & Profiles → Identifiers → App Groups →
     `group.com.linksort`* and re-archive.
3. **App Store Connect → My Apps → ＋ → New App**
   - Platform: iOS · Name: `Linksort` · Primary language: English (U.S.)
   - Bundle ID: `com.linksort.Linksort` (appears after step 2 registered it)
   - For an existing app, use its current record. Uploads are matched by
     bundle ID; nothing in the project needs the SKU or Apple ID.
   - The extension bundle IDs do **not** get their own App Store Connect records.
4. **Agreements, Tax, and Banking** — the free *Apple Developer Program License
   Agreement* must be accepted by the Account Holder (a banner shows if not). The
   Paid Apps agreement isn't needed for a free app.

## 2. Build the release

1. Bump the version if needed: project build settings `MARKETING_VERSION`
   (e.g. `1.0`) and `CURRENT_PROJECT_VERSION` (an integer that must increase on
   every upload; `scripts/archive.sh` accepts `BUILD_NUMBER=…`, and
   `ExportOptions.plist` lets App Store Connect manage it too). Uploading a
   build number that already exists for that version fails with *"Redundant
   Binary Upload"* — check *TestFlight ▸ iOS Builds* for the highest number
   used so far (builds 1–8 of 1.0 have been uploaded) and go above it.
2. Sanity-check locally:
   ```bash
   cd ios  # from the repository root
   xcodebuild -scheme Linksort -destination 'platform=iOS Simulator,name=iPhone 17' test
   ```
3. Archive and upload — either:
   - **Xcode:** select *Any iOS Device (arm64)* → *Product ▸ Archive* →
     Organizer → *Distribute App ▸ App Store Connect ▸ Upload* (keep "Upload
     your app's symbols" and "Manage version and build number" on), or
   - **CLI:** `scripts/archive.sh` (archives Release with automatic signing and
     uploads via `xcodebuild -exportArchive`). Use `--no-upload` to just produce
     `build/export/Linksort.ipa` for Transporter.
4. Wait for the "build has completed processing" email (10–30 min). The build
   then appears under *TestFlight ▸ iOS Builds*.

## 3. TestFlight (recommended before review)

1. *TestFlight ▸ Internal Testing ▸ ＋* — create a group, add yourself and any
   teammates (App Store Connect users), enable the build. Internal builds need
   no review.
2. Install from the TestFlight app on a real iPhone **and** iPad and verify:
   - sign in, list, detail, chat, graph, account;
   - **Share Extension** from Safari and from another app (Notes/Messages);
   - **Safari extension**: Settings → Apps → Safari → Extensions → Linksort →
     enable, allow on all websites, then save a page from the `aA`/puzzle menu;
   - a cold launch after force-quit still restores the session (Keychain).
3. Optional: an *External Testing* group (needs a quick Beta App Review) if you
   want outside testers.

## 4. Fill in the App Store listing

In App Store Connect → the app:

**App Information**
- Subtitle (≤30 chars), e.g. "AI-organized bookmarks".
- Category: *Productivity*; secondary *Utilities* (optional).
- Content rights: confirm you own or have rights to all content.
- Age rating: answer the questionnaire — all "None" → **4+**.
  (The app can display arbitrary web pages the user saved; the "Unrestricted
  Web Access" question refers to a built-in browser — `SFSafariViewController`
  does not count, answer No.)

**Pricing and Availability** — Free, all territories (or your choice).

**App Privacy** (must match the privacy manifests):
- Privacy policy URL: `https://linksort.com/privacy`
- Data collected: *Contact Info → Email Address, Name* and *User Content →
  Other User Content* (saved links, notes, chat messages).
  For each: *linked to the user's identity*, *not used for tracking*, purpose
  *App Functionality*. No third-party analytics or ads.

**Version page (1.0 Prepare for Submission)**
- **Screenshots**: run the generator (section 5) and drag the folders in:
  `screenshots/iphone-6.3` → *iPhone 6.3" Display* (required),
  `screenshots/iphone-6.9` → *iPhone 6.9" Display* (optional),
  `screenshots/ipad-13` → *iPad 13" Display* (required). Up to 10 per size;
  the first 3 are shown in search results.
- Promotional text / Description / Keywords (≤100 chars, comma-separated, e.g.
  `bookmarks,read later,links,save,ai,organize,tags,folders,safari extension`).
- Support URL: `https://linksort.com` (or a contact page); Marketing URL:
  `https://linksort.com`.
- Copyright: `© 2026 Linksort LLC`.
- **Build**: pick the processed build.
- **App Review Information**:
  - Contact name/phone/email.
  - *Sign-in required* → **Yes**, and supply the demo account
    details privately in App Store Connect. Never put them in this repository.
  - Notes for the reviewer (paste and adapt):
    > Linksort is a companion to the linksort.com bookmarking service. Accounts
    > are created on the website (there is no in-app registration and no
    > third-party login, so Sign in with Apple is not applicable). After signing
    > in with the demo account you will see saved links; tap a card's eye icon
    > for details, the chat bubble for the AI assistant, and "Graph" in the
    > sidebar for the tag graph. The app bundles two extensions: a Share
    > Extension (tap Share in Safari/any app → Linksort) and a Safari Web
    > Extension (enable under Settings › Apps › Safari › Extensions › Linksort,
    > then use the aA/puzzle-piece menu in Safari). Both use the account signed
    > into the app. Account deletion is under the gear menu › Manage account ›
    > Delete account.
- Version release: *Manually release* (lets you time the launch) or automatic.

## 5. Generate the screenshots

Provide `LINKSORT_EMAIL` and `LINKSORT_PASSWORD` through the local environment
using a dedicated demo account. Do not include credentials in commands,
screenshots, logs or checked-in files.

```bash
cd ios  # from the repository root
scripts/screenshots.sh
```

The script builds a Debug simulator app, boots **iPhone 17** (1206×2622, the
required iPhone size), **iPhone 17 Pro Max** (1320×2868, optional) and **iPad
Pro 13-inch (M5)** (2064×2752, required for iPad), sets the status bar to 9:41
with full signal/battery, signs into the given account with the real backend and
captures six screens per device into `screenshots/<set>/`:

| # | Screen | Route |
|---|---|---|
| 01 | Link list (tiles) | `view?setting=tiles` |
| 02 | Link detail | `detail` (first link) |
| 03 | AI chat | `chat` |
| 04 | Tag graph | `graph` |
| 05 | Folders & tags (iPhone drawer / iPad "comfy" list) | `sidebar` / `view?setting=tall` |
| 06 | Condensed list | `view?setting=condensed` |

Options: `--sets iphone-6.3,ipad-13`, `--skip-build`, `--delay 10` (slow
network), `--base-url http://localhost:8080`, `--out DIR`. Sizes are verified
after each capture. Screenshot mode (`-ScreenshotMode` + credentials as launch
arguments) only exists in DEBUG builds and keeps the session out of the
Keychain. Curate the shots — the account's most recent links are what appears,
so save a few good-looking articles to the demo account first — and feel free
to add marketing frames/captions on top (optional; plain device captures are
accepted as-is).

## 6. Submit and after

1. *Add for Review* → *Submit to App Review*. Expect 1–3 days; you'll get email
   at each status change.
2. Common rejection reasons to pre-empt:
   - **2.1 Performance / crashes** — test the TestFlight build on real devices.
   - **2.1 Information needed** — reviewer can't sign in: double-check the demo
     account works and has links, folders and a chat history.
   - **4.8 Login services** — not applicable (no third-party login); say so in
     the notes if asked.
   - **5.1.1 Data collection** — App Privacy answers must match reality
     (email/name/user content, linked, not tracked).
   - **2.5.13 / extensions** — the reviewer must be able to exercise the Safari
     extension; the notes above explain how to enable it.
3. If rejected, reply in the Resolution Center (often enough) or fix, bump the
   build number, re-upload and resubmit.
4. After approval: release (if manual), then monitor *App Analytics* and
   *Crashes* in Xcode Organizer (symbols are uploaded by the archive script).

## 7. Subsequent releases

1. Bump `MARKETING_VERSION` (and/or let ASC manage the build number).
2. `scripts/archive.sh` → new build appears in TestFlight.
3. In App Store Connect, *＋ Version*, add "What's New", attach the build, update
   screenshots only if the UI changed, submit.

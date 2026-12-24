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
| Only Linksort's own accounts: no third-party or social login, so Guideline 4.8 does not call for Sign in with Apple. (In-app sign-up is left out of this release by choice; adding Linksort's own sign-up form would not change this.) | sign-in only |
| Only accounts with Linksort Plus can sign in; no purchasing and no calls to purchase anywhere in the app or its extensions (see "In-app purchase" in section 6: an open review risk) | `User.canUseApp`, `README.md` → *Plans* |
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
   Paid Apps agreement isn't needed for a free app with no in-app purchases. It
   would be needed if in-app purchase is added later (see section 6).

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
   - sign in with an account that has Linksort Plus: list, detail, chat, graph, account;
   - sign in with an account on the free plan: it stays on the sign-in screen
     with "This app is for Linksort Plus members. This account doesn't have
     Linksort Plus.", and the Share and Safari extensions ask for a sign-in;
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
  **The description must say that a Linksort Plus account is required**, in its
  first lines, and must not give a price or say where or how to get Plus. For
  example: "Linksort for iPhone and iPad is for Linksort Plus members. Sign in
  with your Linksort Plus account to find, read and organize the links you've
  saved, and to save new ones from Safari and the share sheet." Keep prices,
  "subscribe", "upgrade" and links to sign-up or pricing pages out of the
  description, the promotional text, the screenshots and "What's New".
- Support URL: `https://linksort.com` (or a contact page); Marketing URL:
  `https://linksort.com`.
- Copyright: `© 2026 Linksort LLC`.
- **Build**: pick the processed build.
- **App Review Information**:
  - Contact name/phone/email.
  - *Sign-in required* → **Yes**, and supply the demo account
    details privately in App Store Connect. Never put them in this repository.
    **The demo account must have Linksort Plus** (an early-member account, or
    one with an active subscription that will not lapse during review): an
    account on the free plan cannot sign in, and the reviewer would be stopped
    at the first screen. Check it by signing in to a TestFlight build with it
    shortly before submitting.
  - Notes for the reviewer (a draft; paste and adapt):
    > Linksort is a bookmarking service at linksort.com with two plans, Free
    > and Linksort Plus. This app is for existing Linksort Plus members: it
    > lets them find, read and organize the links they have saved and save new
    > ones. Linksort Plus is sold on the linksort.com website only. The app
    > sells nothing: it has no in-app purchase, no prices, no purchase or
    > upgrade buttons, no links to a purchase or pricing page, and no
    > instructions on how or where to buy. An account on the free plan cannot
    > sign in to the app: it is shown "This app is for Linksort Plus members.
    > This account doesn't have Linksort Plus." and stays on the sign-in
    > screen. The demo account provided has Linksort Plus.
    >
    > Accounts are Linksort's own (email and password); the app uses no
    > third-party or social login. Accounts are created on the website; the
    > app has no registration screen.
    >
    > After signing in with the demo account you will see saved links; tap a
    > card's eye icon for details, the chat bubble for the AI assistant, and
    > "Graph" in the sidebar for the tag graph. The app bundles two
    > extensions: a Share Extension (tap Share in Safari/any app → Linksort)
    > and a Safari Web Extension (enable under Settings › Apps › Safari ›
    > Extensions › Linksort, then use the aA/puzzle-piece menu in Safari).
    > Both use the account signed into the app. Account deletion is under the
    > gear menu › Manage account › Delete account.

    The notes describe the app as it is. They do not claim that it is exempt
    from in-app purchase; that is for App Review to decide (section 6).
- Version release: *Manually release* (lets you time the launch) or automatic.

## 5. Generate the screenshots

Provide `LINKSORT_EMAIL` and `LINKSORT_PASSWORD` through the local environment
using a dedicated demo account. **The screenshot account must have Linksort
Plus**: a free account is turned away at sign-in, and every capture would be
the sign-in screen. Do not include credentials in commands, screenshots, logs
or checked-in files.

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
   - **4.8 Login services** — applies to apps that use a third-party or social
     login. Linksort uses only its own accounts, so it does not apply; say so
     if asked. (It is also why adding Linksort's own sign-up form later would
     not, by itself, require Sign in with Apple.)
   - **3.1 In-app purchase — open review risk.** The app is free to download
     and only works with a Linksort Plus account, and Plus is a paid
     subscription sold on the web. Three guidelines bear on that, and it is
     not settled how App Review will read them for this app:
     - *3.1.1 In-App Purchase*: unlocking features or functionality in an app
       must use in-app purchase. A reviewer may see a paid web subscription
       that unlocks the whole app as exactly that.
     - *3.1.3(b) Multiplatform Services*: an app may let people use what they
       bought on the web, "provided those items are also available as in-app
       purchases within the app". Linksort Plus is not offered as an in-app
       purchase.
     - *3.1.3(f) Free Stand-alone Apps*: a free app that is a stand-alone
       companion to a paid web-based tool need not use in-app purchase,
       "provided there is no purchasing inside the app, or calls to action
       for purchase outside of the app". The app meets the second half (no
       purchasing, no calls to action). Whether Linksort counts as a "paid
       web based tool" when it also has a free plan, and the app as a
       "stand-alone companion" to it, is App Review's call.

     Being Plus-only does **not** make the app exempt, and nothing in the
     review notes says it does. Be ready for a rejection under 3.1.1 or
     3.1.3(b). The owner's options then are to argue 3.1.3(f) in the
     Resolution Center, to add Linksort Plus as an in-app purchase (which
     needs StoreKit, server-side receipt handling and the Paid Apps
     agreement), or to let free accounts into the app. In-app purchase and
     Sign in with Apple were deliberately left for after the first release.
   - **Links out of the app.** The app links to linksort.com pages that in
     turn link to sign-up and pricing (the blog, the terms and privacy pages,
     the API docs, the Safari-extension blog post, and "Sign in with
     linksort.com"). None is a call to purchase, but a reviewer may follow
     them; the owner should decide whether to keep each one.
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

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
| Privacy manifests (`UserDefaults` required-reason API `CA92.1`; collected data: email, name, user content and, in the app, purchase history; no tracking) | `Linksort/PrivacyInfo.xcprivacy`, `ShareExtension/…`, `SafariExtension/…` |
| Export compliance — HTTPS only, so `ITSAppUsesNonExemptEncryption = NO` (skips the encryption question on every upload) | `*/Info.plist` |
| Single version/build number shared by app and extensions (Apple requires them to match) | `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in the project build settings |
| Account deletion (Guideline 5.1.1(v)) | Account → Danger → Delete account |
| Only Linksort's own accounts (email and password), created in the app or on the website. No third-party or social login, so Guideline 4.8 does not call for Sign in with Apple. | sign-in and sign-up screens |
| Free accounts can use the app. Linksort Plus is an auto-renewable App Store subscription, with a paywall, "Restore purchases" and "Manage subscription". Nothing in the app points to buying on the web. | `README.md` → *Plans* |
| The app asks before any AI feature sends data to another company (Guideline 5.1.2(i)) | `README.md` → *AI consent* |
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
4. **Agreements, Tax, and Banking** — selling Linksort Plus needs the *Paid Apps*
   agreement, which only the Account Holder can accept, and then the tax forms
   and a bank account. Wait until all three say *Active*: the subscription
   can't be tested with Apple before that.
5. **The subscription** — *Monetization ▸ Subscriptions*: a group "Linksort Plus"
   with one product, one year, $10.00 in the US, Family Sharing and Multiseat Purchases
   off. Turn on the 16-day billing grace period.
6. **The server** — create an In-App Purchase key (*Users and Access ▸
   Integrations*; it downloads once) and set the `APPLE_*` variables listed in
   the root `README.md`, all or none. Then enter
   `https://linksort.com/api/billing/apple/notifications` as the Version 2
   notification URL for production and sandbox. App Review and TestFlight buy in
   the sandbox, so the server must accept sandbox purchases while they do. Until
   the server is set up, the app shows no price and no Subscribe button.

## 2. Build the release

1. Bump the version if needed: project build settings `MARKETING_VERSION`
   (e.g. `1.0`) and `CURRENT_PROJECT_VERSION` (an integer that must increase on
   every upload; `scripts/archive.sh` accepts `BUILD_NUMBER=…`, and
   `ExportOptions.plist` lets App Store Connect manage it too). Uploading a
   build number that already exists for that version fails with *"Redundant
   Binary Upload"* — check *TestFlight ▸ iOS Builds* for the highest number
   used so far and go above it.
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
   - create a free account in the app: links, folders, search and saving work,
     and the chat and link pages offer Linksort Plus;
   - the question about AI: nothing is sent to an AI feature before "Allow", and
     Account changes the answer;
   - buy Linksort Plus in the sandbox, restore it after reinstalling, open
     "Manage subscription", and see the plan on linksort.com;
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

**Pricing and Availability** — Free (Linksort Plus is the in-app purchase), all
territories (or your choice).

**App Privacy** (must match the privacy manifests):
- Privacy policy URL: `https://linksort.com/privacy`
- Data collected: *Contact Info → Email Address, Name* and *User Content →
  Other User Content* (saved links, notes, chat messages) and *Purchases →
  Purchase History*.
  For each: *linked to the user's identity*, *not used for tracking*, purpose
  *App Functionality*. No third-party analytics or ads.

**Version page**
- **Screenshots**: run the generator (section 5) and drag the folders in:
  `screenshots/iphone-6.3` → *iPhone 6.3" Display* (required),
  `screenshots/iphone-6.9` → *iPhone 6.9" Display* (optional),
  `screenshots/ipad-13` → *iPad 13" Display* (required). Up to 10 per size;
  the first 3 are shown in search results.
- **Promotional text** (up to 170 characters; can be changed without a new version):
  > Save links from Safari and other apps, then find them again. Linksort Plus adds an assistant, summaries and automatic tags.
- **Description** (up to 4,000 characters):
  > Linksort keeps the links you want to come back to, on your iPhone, your iPad and the web.
  >
  > FREE
  > • Save links from the share sheet or the Safari extension.
  > • Read saved articles in the app.
  > • Sort links into folders and add your own tags.
  > • Highlight passages and write notes.
  > • Search everything you've saved.
  > • See how your links connect in the graph.
  >
  > LINKSORT PLUS
  > An optional yearly subscription adds the AI features:
  > • An assistant that answers questions about your links and organizes them.
  > • Link reviews that go through what you saved and suggest where it belongs.
  > • Summaries that tell you what a link is about.
  > • Automatic tags for new links.
  >
  > Linksort asks before it uses AI, and you can change your answer at any time.
  >
  > Linksort Plus renews every year until you cancel. You can cancel in your App Store settings.
  >
  > Terms: https://linksort.com/terms
  > Privacy: https://linksort.com/privacy
- **Keywords** (up to 100 characters):
  `bookmarks,read later,save links,articles,organize,tags,folders,notes,highlights,reading list,ai`
- No prices in the name, subtitle, screenshots or previews (Guideline 2.3.7).
- The description and the screenshots must make clear which features need
  Linksort Plus (Guideline 2.3.2): the chat and the summary do.
- Support URL: `https://linksort.com` (or a contact page); Marketing URL:
  `https://linksort.com`.
- Copyright: `© 2026 Linksort LLC`.
- **Build**: pick the processed build.
- **App Review Information**:
  - Contact name/phone/email.
  - *Sign-in required* → **Yes**, and supply the demo account
    details privately in App Store Connect. Never put them in this repository.
    Give the account that has Linksort Plus and links, folders and a chat. Put a
    second, free account in the notes field, so that the reviewer can buy
    Linksort Plus with it. **It must be a new account**: those from before
    Linksort Plus was launched have it for free and can't buy it. Check both in a
    TestFlight build shortly before submitting.
  - *In-App Purchases and Subscriptions* → add Linksort Plus. The first
    subscription has to be submitted together with an app version.
  - Notes for the reviewer (a draft; paste and adapt):
    > Linksort saves and organizes links. The app works with a free account,
    > which can be created in the app.
    >
    > LINKSORT PLUS is an auto-renewable yearly subscription that adds the AI
    > features: the assistant, link reviews, summaries and automatic tags. To
    > see it, sign in with the free account, then choose the gear menu › Manage
    > account and look under Plan, or open the chat bubble and send a message.
    > "Restore purchases" is on the same screen as "Subscribe". A subscriber
    > sees "Manage subscription" under Plan.
    >
    > Linksort Plus is also sold on linksort.com. An account that subscribed
    > there has it in the app too (Guideline 3.1.3(b)), and Account says "Billed
    > through linksort.com. You can manage it in your account there." The app
    > has no link to buy on the web.
    >
    > AI: before the first use the app says which data is sent to which company
    > (AWS Bedrock and Google Cloud) and asks. Nothing is sent to an AI feature
    > before "Allow". The answer can be changed under Manage account › AI
    > features. The demo account with Linksort Plus has allowed AI already.
    >
    > Accounts are Linksort's own (email and password); the app uses no
    > third-party or social login. An account can be deleted under Manage
    > account › Delete account.
    >
    > Extensions: a Share Extension (tap Share in any app › Linksort) and a
    > Safari extension (Settings › Apps › Safari › Extensions › Linksort, then
    > the page menu in Safari). Both use the account signed into the app and are
    > part of the free plan.
- Version release: *Manually release* (lets you time the launch) or automatic.

## 5. Generate the screenshots

Provide `LINKSORT_EMAIL` and `LINKSORT_PASSWORD` through the local environment
using a dedicated demo account. **The screenshot account must have Linksort
Plus and must have allowed AI**; otherwise the chat and the link page show a
prompt instead. Do not include credentials in commands, screenshots, logs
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
| 02 | Link detail | `detail` (first link; `--detail-index N` for another) |
| 03 | AI chat | `chat` |
| 04 | Tag graph | `graph` |
| 05 | Folders & tags (iPhone drawer / iPad "comfy" list) | `sidebar` / `view?setting=tall` |
| 06 | Condensed list | `view?setting=condensed` |

Options: `--sets iphone-6.3,ipad-13`, `--detail-index 2`, `--skip-build`, `--delay 10` (slow
network), `--base-url http://localhost:8080`, `--out DIR`. Sizes are verified
after each capture. Screenshot mode (`-ScreenshotMode` + credentials as launch
arguments) only exists in DEBUG builds and keeps the session out of the
Keychain. Curate the shots — the account's most recent links are what appears,
so save a few good-looking articles to the demo account first — and feel free
to add marketing frames/captions on top (optional; plain device captures are
accepted as-is).

You need the rights to everything a screenshot shows, and the account in it
should be fictional (Guideline 2.3.9). Covers and article text usually belong to
the publisher, so choose links with that in mind.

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
   - **3.1.1 In-app purchase** — the reviewer must find the subscription and be
     able to buy it: the server is set up (section 1), accepts sandbox purchases,
     and the free demo account can still buy.
   - **3.1.2 Subscriptions** — the paywall shows the price, the period, what is
     included, and links to the terms and the privacy policy.
   - **3.1.3(b) Multiplatform services** — Linksort Plus bought on the web works
     in the app because the app sells it too.
   - **5.1.2(i) AI** — the reviewer can see the question before any AI feature.
   - **Links out of the app.** The app links to linksort.com pages that in
     turn link to sign-up and pricing (the blog, the terms and privacy pages,
     the API docs, the Safari-extension blog post, and "Sign in with
     linksort.com"). None is a call to purchase, but a reviewer may follow
     them; the owner should decide whether to keep each one.
   - **5.1.1 Data collection** — App Privacy answers must match reality
     (email, name, user content and purchase history, linked, not tracked).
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

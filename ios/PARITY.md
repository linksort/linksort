# Web ↔ iOS parity checklist

Status: ✅ implemented · 🟡 implemented with an iOS-appropriate adaptation · 🚫 deliberately omitted · ⚠️ needs on-device verification (see "Verification" at the bottom).

## Auth (`SignIn.jsx`, `SignUp.jsx`, `ForgotPassword.jsx`, `ForgotPasswordSentEmail.jsx`, `AuthLayout.jsx`)

| Web | iOS | Status |
|---|---|---|
| Sign in (email, password), inline field errors, `message` on the email field | `SignInView` (`Features/Auth/AuthScreens.swift`). Unlike the web, a connection error or a failed server (5xx) shows above the submit button in all three forms, and nothing leaves a form while its request runs — tested | ✅ |
| Sign up (first*, last, email*, password* ≥6, helper texts), signs in and shows the tour | `SignUpView`; the server checks the form and its messages show under the fields. Adds a line with the terms and privacy policy. Doesn't need Sign in with Apple: Guideline 4.8 applies to third-party and social logins, and Linksort uses only its own accounts — tested | ✅ |
| Forgot password → "Check your email" | `ForgotPasswordView`, `ForgotPasswordSentView` | ✅ |
| Cross links ("I forgot my password.", "Go back to sign in", …) | ghost buttons | ✅ |
| Logo header + nav (Blog / Sign in / Sign up), FloatingPill card (radius 24, soft shadow), max-width 36ch, footer mouse type | `AuthFlowView`, `FloatingPill`, `MouseTypeView` | ✅ |
| (iOS extra) `ASWebAuthenticationSession` fallback via `/oauth` | "Sign in with linksort.com" | ✅ |

## Plans (`billing/entitlements.go`, `PlanSection.jsx`, `UpgradePrompt.jsx`, `utils/billing.js`)

Free accounts can use the app; the AI features come with Linksort Plus. New accounts may get Plus on trial (`billing.trialEndsAt`); they have the features and can still buy it. The app sells Plus through the App Store while the server has that turned on. When it is off, the app says nothing about buying. It never links to the web checkout or billing portal, or says that Plus is sold there.

| Web | iOS | Status |
|---|---|---|
| `hasFeature(user, …)`: `user.features` decides, never the plan | `User.has(_:)` / `Store.has(_:)`. A missing `features` object (older server) counts as everything on — tested | ✅ |
| Free accounts use the web app without the AI features | Same, in the app and both extensions — tested | ✅ |
| An account that loses Plus keeps its links and loses the AI features | Same: old chats, summaries and auto tags stay, and the screens follow the refreshed user. Nobody is signed out — tested | ✅ |
| `402` with `code: "upgrade_required"` → upgrade prompt | The screen that asked shows `PlusPrompt`; a refused chat message goes back to the composer. `AppState.handleUpgradeRequired` refreshes the user once. The request is not retried and the server's message is never shown — tested | ✅ |
| Free-plan messages in chat, summaries, the tag tree, the link editor and the tour (`UpgradePrompt`) | `PlusPrompt` in chat (after sending; the web replaces the composer) and on the link page; adapted text elsewhere. The button opens the paywall and is there only while Plus can be bought in the App Store — tested | 🟡 |
| Graph: a Plus message when no link is tagged | The graph connects the links through folders and personal tags — tested | 🟡 |
| Checkout (`POST /api/billing/checkout`, `?plan=plus` sign-up) | `PaywallView` and `PlusPurchases` with StoreKit 2, `/api/billing/apple/start` and `/api/billing/apple/transactions`, plus "Restore purchases". The web checkout is omitted — tested | 🟡 |
| Billing portal (`POST /api/billing/portal`) | "Manage subscription" opens Apple's sheet for App Store subscriptions. The portal is omitted; the app says such a plan is managed on linksort.com | 🟡 |
| Account → Plan section (`PlanSection.jsx`) | `PlanSection` / `PlanSummary`: free, early, web, App Store or both, with the grace period, cancelled and ended states — tested | ✅ |
| (iOS) Safari extension's own sign-in form | Free and Plus accounts alike | ✅ |
| (iOS) Share Extension | Has no sign-in form; once the app has removed the token it says "Please sign in to the Linksort app first." — end-to-end tested | ✅ |

Saving links is free, so neither extension checks the plan. The server skips auto tags for an account without them.

## AI consent (`ai_consent_declined`, `PUT /api/users/ai-consent`)

| Web | iOS | Status |
|---|---|---|
| No answer yet: AI works | No AI until "Allow": the app sends no AI request, and the app and both extensions save with `noAI: true` — tested | 🟡 stricter |
| Declined: a message in place of the AI features | `AIConsentPrompt` in chat and on the link page, adapted text for auto tags — tested | ✅ |
| None: the web only follows the answer | Account → AI Features. Turning it on goes through `AIConsentView` — tested | ✅ |
| `403` with `code: "ai_consent_declined"` | Taken as the account's answer; a refused message goes back to the composer — tested | ✅ |
| (iOS) | `AIConsentView` names who receives what. It opens once per launch until answered, for accounts with AI features — tested | ✅ |

## Home / link list (`Home.jsx`, `LinkItem*.jsx`, `hooks/filters.js`, `hooks/views.js`)

| Web | iOS | Status |
|---|---|---|
| Filters: folder, auto-tag, personal tag, favorites, notes & highlights (`annotated=1`), search, page (combinable) | `FilterState` → `LinkQuery` | ✅ |
| Sort toggle + Group toggle persisted per `folderId+tagPath` with `root` default | `FilterPersistence` (UserDefaults) — tested | ✅ |
| View setting persisted per context, default tiles | `FilterPersistence.view` — tested | ✅ |
| Tiles: 18rem card, radius xl, gray.100 border, shadow sm, 10rem cover, title/site (gray.700, truncated)/controls; 1/2/3 columns | `LinkItemTile`, `HomeView.tileColumns` | ✅ |
| `LinkAnnotationIndicator`: 14px highlighter glyph + count in gray.600 next to the site name when a link has a note or highlights (`title="2 highlights, 1 note"`); never changes a card's height | `LinkAnnotationIndicator` on tile/comfy/condensed, `Link.annotationSummary` — tested | ✅ |
| Notes & highlights view (`?annotated=1`): every card becomes `LinkItemNoteCard` (white, xl, hairline; favicon/title/site + controls; the note on three lines; each highlight as a quote behind a 3px highlight.200 edge with its note beneath); quotes link to `/links/{id}#h={highlightId}`; stacked with 1rem gaps | `LinkItemNoteCard`, `Router.showLink(_:highlightId:)` → `pendingHighlightId` — UI-tested | ✅ |
| Page padding 1rem on mobile, 1.5rem with the sidebar; "Previous" | `HomeView.pagePadding` | ✅ |
| Tall: dashed gray.200 border, radius lg, favicon+title+site, controls right/below | `LinkItemTall` (`ViewThatFits`) | ✅ |
| Condensed: 40pt rows, gray.50 bg, bottom border, favicon+title, ⋮ `LinkControlsMenu` | `LinkItemCondensed` | ✅ |
| Cover image or deterministic gradient (`hash()`/`COLORS`) | `CoverGradient` (exact port, tested against JS values) + `CoverImageView` | ✅ |
| Group-by-day headings `EEEE d LLLL` | `DateFormatting.heading` — tested | ✅ |
| Pagination Previous/Next (18/page); "Clear search" when searching | `HomeView.footer` | ✅ |
| Per-link controls: folder picker (hierarchical, Add to Folder: X, Remove from Folder: X, empty copy), favorite, view, copy ("Copied URL to clipboard"), More → Edit/Delete | `LinkItemControls`, `FolderPickerMenuContent` (nested native menus instead of Back) | 🟡 |
| Drag link → sidebar folder; drag folder → folder to nest | `.draggable`/`.dropDestination` (`DragPayload`) + "Move to…" context menu | ✅ |
| Toast copy after every mutation | `Store` + `ToastCenter` (exact strings) | ✅ |
| Cache updates: create prepends, update replaces, delete removes, `user` replaced | `Store` — tested | ✅ |
| Null screens (search / page>0 / favorites / folder / tag / notes ("Nothing written yet.") / welcome) with SVG illustrations | `NullScreen` + asset catalog SVGs; the welcome text explains the Share Sheet | ✅ |
| Loading skeletons & error screen | `LoadingScreen`, `ErrorScreen` (+ Retry) | ✅ |
| Welcome tour once, then `PATCH hasSeenWelcomeTour` | `WelcomeTourView` (4 steps sheet) | 🟡 |
| Fade-in staggered by index*0.03s | `LinkItemView` | ✅ |
| Refetch the links whenever Home is shown and on foreground (again a few seconds later, for saves still under way), the user on Account and on foreground; pull-to-refresh | `HomeView`, `AccountView`, `AppState.refreshOnForeground` | ✅ |

## Sidebar (`Sidebar.jsx`, `SidebarFolderTree.jsx`, `SidebarTagTree.jsx`, `SidebarTagCluster.jsx`, `SidebarCollapsableSection.jsx`)

| Web | iOS | Status |
|---|---|---|
| Logo in the 4rem band; always-visible **search field** (`SidebarSearchInput`: "Search" placeholder, magnifier, × clears, Return searches, Escape reverts, follows the URL); Sort by…, Group by… (detail in gray.600), Favorites, Notes & highlights (highlighter glyph), Graph | `SidebarView`, `SidebarSearchField`, `SidebarButton` — UI-tested | ✅ |
| `SidebarButton`: 1.75rem ghost, `sm` regular, 14px icon, `md` radius, gray.100 when active; 0.125rem between rows, nested ones included | `SidebarButton`, `SidebarButton.rowGap` | ✅ |
| Collapsible FOLDERS / PERSONAL TAGS / AUTO TAGS (0.6875rem semibold uppercase gray.600 at 0.06em, 16px chevron that points right when collapsed, 1.75rem between groups, persisted) | `CollapsibleSection` | ✅ |
| Mobile drawer closes on every in-app navigation (folder, tag, Favorites, Notes, search, logo) | `Router.navigateFromSidebar()` | ✅ |
| Folders: All, top-level folders, selected folder shows children + ⋮ Rename/Delete, "+ New folder" | `FolderTreeView`, `FolderItemView`, `RenameFolderSheet` | ✅ |
| Personal tags chips; empty copy | `TagClusterView` | ✅ |
| Auto tags tree; selected/ancestor expanded; empty copy | `TagTreeView` | ✅ |
| Footer mouse type (xs, gray.600) | `MouseTypeView` | ✅ |
| Quick switcher (`QuickSwitcher`: Command+K or Control+K, or the "Quick switcher" row under Search) | Web only for now; an iPad keyboard version is a possible later step | 🚫 |
| Single-key shortcuts and the "?" help sheet (`KeyboardShortcuts`, `ShortcutHelp`) | Web only, same as the quick switcher | 🚫 |
| Fixed 18rem column ≥1024px, left Drawer otherwise; gray.50 bg, gray.100 right border | `AppShell`: fixed column on iPad, drawer on iPhone | ✅ |

## Header (`Header.jsx`, `TopRightUserMenu.jsx`, `TopRightNewLinkPopover.jsx`, `TopRightViewPicker.jsx`)

| Web | iOS | Status |
|---|---|---|
| Context title (folder / tag / usertag / Favorites in X / Notes & highlights [in X] / Searching for "q" …; "Graph", "Account"); link title when scrolled on detail; 1.125rem at -0.01em | `HeaderView` + `FilterState.headerTitle` — tested | ✅ |
| + New Link (`sm` brand) → URL form, placeholder `https://zombo.com`, mono | `NewLinkSheet` | ✅ |
| "Feedback" (`sm` gray chip) | wide header button; compact: gear menu | ✅ |
| Chat toggle: gray chip, gray.200 when the column is on | column toggle (wide iPad) / sheet button | ✅ |
| Gear menu (`sm` gray chip): view picker, Blog, Browser extension, Manage account, Sign out | `UserMenu` (+ `ViewPicker` segmented control available) | ✅ |
| 4rem (3.5rem compact), white, gray.100 bottom border; 1rem/1.5rem side padding; mobile joined `sm` button group | `HeaderView`, `Theme.Layout.headerHeight[Compact]` | ✅ |

## Link detail (`LinkView.jsx`, `NotebookPanel.jsx`, `HighlightCard.jsx`, `SelectionToolbar.jsx`, `HighlightPopover.jsx`, `utils/highlights.js`, `hooks/highlights.js`)

| Web | iOS | Status |
|---|---|---|
| 3rem sticky white toolbar under the header: `sm` Back, Edit, Visit (SFSafariViewController), ⋮ on the left; **Notebook · n** toggle (highlighter icon, gray.200 when open) on the right; hides on scroll down | `LinkDetailView.toolbar` (`ViewThatFits`: Edit/Visit go icon-only on narrow phones so the Notebook label never truncates) | ✅ |
| Article-first body: meta row (1rem favicon, site truncated · "Saved {d MMM yyyy}" on phones / "Saved {h:mmaa on d MMMM yyyy}" otherwise, gray.700 sm); title 2xl/3xl at -0.02em; cover 14rem/22rem in an lg hairline frame only when there is an image | `titleBlock`, `DateFormatting.shortDate` — tested | ✅ |
| One tag wrap at 2rem: personal-tag chips, "+ Add tag" gray outline button, auto tags as gray.100 lg chips with → separators | `InlineTagEditor(extra:)` + `TagChip(cornerRadius: lg, semibold:)` | ✅ |
| Summary card (gray.50, gray.200 border, lg) only when a summary exists or is being written; brand spinner + "Writing…"; "The assistant is reading this link." | `summaryCard` | ✅ |
| "Article" (65ch Georgia prose when corpus > 1024; else the description; else "We couldn't read this page's text… Open the original") — no empty "No X" sections | `articleSection`, `Link.hasArticle` — tested | ✅ |
| Reading settings ("Aa" beside Notebook, only with article text): six fonts, 80–160% text size, three line spacings and a reset, kept on the device; the defaults are the original Georgia style | Not in the app yet; planned as its own change after 1.0 | 🚫 |
| Auto-summarize once when `!isSummarized` | `.task` | ✅ |
| Highlights in the article: `<mark class="ls-highlight">` in highlight.100 (2px radius, no padding), highlight.200 when active / for 600ms after a jump; anchored by text quote (`exact` + 64-char `prefix`/`suffix`, `start`/`end` hint), whitespace-normalized, block boundaries count as a space, prefix/suffix disambiguation, orphans detected | `HighlightScript` (plain-script port of `utils/highlights.js` injected into the article `WKWebView`) + `ArticleBridge` (`apply`, `describeSelection`, `paintPending`, `setActive`, `flash`, `markRect`) | ✅ |
| Selection pill: white 3xl pill with Pencil border + glow, ghost "Highlight" / "Highlight + note", below the selection on touch | `SelectionPill` overlay positioned from the page's selection rect — UI-tested (long-press → pill → highlight created). Also offered in the native text-selection edit menu (`HighlightingWebView.buildMenu`) | ✅ |
| Create: paint a pending mark immediately, `POST /links/{id}/highlights`, server copy replaces it; "+ note" opens the Notebook with that card's note focused; failure unwraps | `LinkDetailView.createHighlight`, `Store.createHighlight` — tested | ✅ |
| Tap a mark → popover (note or "No note on this highlight.", Edit note / Add note, Remove, Close); closes on scroll | `HighlightPopoverView` — UI-tested | ✅ |
| **Notebook**: 20rem white column with a hairline left edge beside the article when the content column is wide enough; 75vh bottom drawer with an xl top radius otherwise; 3rem header "Notebook" in the toolbar row (× in the drawer); opens by default on wide layouts when the link is annotated, the user's last choice (`isNotebookVisible`) wins | `NotebookPanel`; column when the page is ≥ 720pt wide (sidebar + 46rem, like the web's lg breakpoint; falls back to the sheet when the chat column leaves less room), `.sheet` with `.fraction(0.75)`/`.large` detents otherwise; pref in UserDefaults | 🟡 |
| "YOUR NOTE" label + quiet Saving…/Saved; auto-growing textarea "Why did you save this?" (white, Pencil border, md, sm); saves 1s after the last keystroke, never on load | `AutoGrowTextEditor`, debounced `saveAnnotation` | ✅ |
| "HIGHLIGHTS · n": one `HighlightCard` per highlight in document order (orphans last with "Text no longer found in the article."): white, lg, Paper-Edge border (gray.300 when active), 3px highlight.200 left edge, quote clamped to 3 lines + "Show more" over 200 chars, borderless note textarea ("Add a note…") auto-saved after 1s / on blur, ⋯ menu (Add/Edit note, Copy text → "Copied highlight", Remove highlight); tapping the quote scrolls the article to the mark and flashes it; empty: "Select some text in the article to highlight it." / "There's no article text to highlight for this link." | `HighlightCardView`, `scrollToHighlight` (1pt anchor + `ScrollViewReader`) — UI-tested (remove, counts) | ✅ |
| `/links/{id}#h={highlightId}` opens the page scrolled to that mark (and opens the Notebook column) | `Router.pendingHighlightId` consumed after `applied` — UI-tested | ✅ |
| Highlight mutations replace the detail cache, patch cached lists and invalidate the Notes & highlights list | `Store.createHighlight/updateHighlightNote/removeHighlight` — tested | ✅ |

## Link edit (`LinkUpdate.jsx`)

| Web | iOS | Status |
|---|---|---|
| Title, URL (mono), Description, Favicon, Image (+ Remove image), Site, Favorite switch, Personal tags editor, Auto tags read-only; Delete / Cancel / Update; inline errors | `LinkEditView` | ✅ |

## TagEditor (`TagEditor.jsx`)

| Web | iOS | Status |
|---|---|---|
| Chips with ×; "+ Add tag" (gray outline, sm) → inline field ("Type your tag name"), only `[a-z0-9-]`, Return commits, Escape cancels; regex validated | `TagEditor`, `TagValidation` — tested | ✅ |

## Chat (`ChatSidepanel.jsx`, `MessageList.jsx`, `MessageItem.jsx`, `MessageInput.jsx`, `hooks/chat.js`)

| Web | iOS | Status |
|---|---|---|
| "Chat" panel: 25rem right column ≥1280px, drawer otherwise | trailing column on wide iPad (≥1100pt), sheet elsewhere | ✅ |
| On open: list conversations, select newest or create | `ChatModel.load` — tested | ✅ |
| Intro message verbatim | `chatIntroMessage` | ✅ |
| Assistant messages sit directly on the panel (no bubble): sm markdown in gray.800; user bubble brand.500/white, 2xl radius with an md bottom-right corner, 85% max; 1.25rem between messages | `MessageBubbleView`, `MarkdownText` | ✅ |
| `groupMessages()` / `processToolUsePairs()` / `collapseToolRuns()`: a run of consecutive tool calls becomes one **activity card** (white, Pencil border, lg; gray.50 header strip with a status dot — brand pulsing / green / red — and "Working on it" / "Done" / "3 steps done" / "One step didn't go through"; one 1.5rem row per call with a check/cross glyph or brand spinner and a humanized label — "Looked through your links", "Filed a link"; raw tool names never show) | `MessageGrouping.collapseToolRuns`, `ToolActivity` labels/title — tested; `ToolActivityView` — UI-tested | ✅ |
| Typing indicator: three gray dots lifting in turn while the assistant is thinking | `TypingIndicator` | ✅ |
| Streaming: optimistic user bubble, growing assistant block, activity rows update, final `convertToMessages`, cancel | `ChatModel.send/abort`, `StreamingResponse` — tested | ✅ |
| A reply that ends in `{"error":true}` failed: an error, and the message goes back to the composer | Same, unless the server kept the message — tested | ✅ |
| Composer: 2xl pill on gray.50 with a gray.200 border → white with a brand.300 border on focus; borderless growing field "Ask about your links…"; round brand send button at 35% when empty, round gray stop button while streaming; Return sends, Shift+Return newline | `MessageInputView` | ✅ |
| Header: "Chat" centred, ghost "New chat" (pencil) on the right, disabled when the thread is empty or streaming | `ChatView` — UI-tested | ✅ |
| "Clear Chat": ghost `sm` button centred after the last message; starts a new chat; hidden when the thread is empty, while streaming, and when the assistant is unavailable | `MessageListView` — UI-tested | ✅ |
| `pageContext` (route + filters / linkId) | `AppState.currentPageContext` | ✅ |
| Refetch user / links after write tools succeed | `ChatModel.onToolSuccess` → `Store` | ✅ |
| Automatic link review: `POST /api/conversations/review` once per page load while the pane is visible; 201 → new `link_review` conversation becomes active, `PUT /converse {trigger:"link_review"}` streams the review; 204 → nothing; hidden `link_review_trigger` message; refresh user (`lastLinkReviewAt`); failures are only logged | `ChatModel.startLinkReviewIfDue` from `ChatView` on appear + foreground (once per foreground session; `Message.isHidden` filtered in `groupMessages`) — tested | ✅ |
| Clickable choice prompts: trailing ```` ```choices ```` block stripped (incl. partial block mid-stream) and rendered as brand outline **pill** buttons on white; only the latest assistant message is live; answered prompts inactive with the chosen option solid; tap sends the text verbatim | `Choices.split` (port of `utils/choices.js`, tested), `ChatBubble.displayContent/.choices`, `ChoiceButtons` — UI-tested with `-MockLinkReview` | ✅ |

## Graph (`Graph.jsx`, `GraphInfoPanel.jsx`)

| Web | iOS | Status |
|---|---|---|
| Fetch up to 1000 links with current filters | `GraphView` (`size=1000`) | ✅ |
| Nodes: dot per link w/ tagPaths (group = top segment of max-confidence tag), triangle per tag path + `None`; edges tag→link, parent→child | `GraphBuilder` (same graph — tested) | ✅ |
| (iOS) No link has auto tags | Triangles are folders and personal tags; without those, "Nothing to connect yet." | ✅ |
| Interactive force-directed graph, pan/zoom, tap to select | native `Canvas` + `GraphSimulation` (drag nodes too) | 🟡 |
| One pastel per top-level tag (`CLUSTER_COLORS`, `None` = #aaaaaa), no node strokes, 1px edges at 45% inheriting the source colour, 13px Inter labels in gray.700, 2px Linksort Blue border only on the selected node; `calc(100vh - 4rem)` | `GraphPalette.color(for:groups:)`, `GraphCanvas.draw` | ✅ |
| Info panel: "Choose a link…" → cover, title, description ≤256, favicon+site, View / Visit | `GraphInfoPanel` | ✅ |

## Account (`Account.jsx`)

| Web | iOS | Status |
|---|---|---|
| Profile (first, last, email with "We'll never sell your email.", brand "Update"; "Profile updated") | `ProfileSection` | ✅ |
| Plan (`PlanSection`: current plan, price, checkout and billing portal) | `PlanSection`; the price is on the paywall (see "Plans") | 🟡 |
| API Access (masked last 4, Show/Hide Key, API Docs) + Copy | `APIAccessSection` | ✅ |
| Import from Pocket (CSV → multipart → "Import complete") | `ImportPocketSection` (`fileImporter`) | ✅ |
| Download Your Data (zip → share sheet / Files) | `DownloadDataSection` | ✅ |
| Danger: delete account with confirmation copy, "Yes, Delete" / "No, Cancel" | `DangerSection`. When Apple will go on billing it says so first, with "Manage subscription" and "Delete anyway" — tested | ✅ |

## Extensions screen (`Extensions.jsx`)

| Web | iOS | Status |
|---|---|---|
| "Browser Extension" title, store links (Chrome/Brave/Firefox/Safari), screenshot, Go back | `ExtensionsView` + Safari-extension & Share-extension instructions, Open Settings | ✅ |

## Share Extension (§4)

| Requirement | iOS | Status |
|---|---|---|
| Activation rule (WebURL 1, WebPage 1, Text) | `ShareExtension/Info.plist` | ✅ |
| Token from shared Keychain, read afresh on every use (no in-process cache — the extension process outlives the app's sign-out); "Please sign in…" + Open Linksort | `ShareModel`, `KeychainManager` — unit-tested with two instances; end-to-end `ShareExtensionUITests` (sign-out and account switch propagate) | ✅ |
| URL extraction: `public.url` → JS preprocessing results (`Action.js`) → text; reject non-http(s) | `ShareModel.extractPage` | ✅ |
| Immediate `POST /api/links`; card with spinner → ✓ / "Uh oh!"; duplicate = success; 401/403 clears token | `ShareModel.save` | ✅ |
| Folder picker + Favorite toggle after saving | `ShareView` | ✅ |
| Auto-dismiss ~1 s after success; small footprint | 1.4 s (cancelled when organizing); SwiftUI + Kit only | ✅ |
| Card fills the sheet's width (16pt margins, 420pt max) rather than hugging its content; tap outside dismisses | `ShareView`, `ShareViewController` | ✅ |

## Safari Web Extension (§5)

| Requirement | iOS | Status |
|---|---|---|
| Target with `com.apple.Safari.web-extension`, resources copied verbatim (manifest, popover/options html/css/js, icons, hushed-face, Inter woff) | `SafariExtension/` | ✅ |
| Behaviour preserved (token in storage, options sign in/out, save active tab, error copy, duplicate = success) | `popover.js`, `options.js` | ✅ |
| Native messaging: `getToken` from the shared Keychain is authoritative (a "no token" answer also drops any `chrome.storage.local` copy, so an app sign-out signs the extension out); `chrome.storage.local` only when native messaging is unavailable | `token.js` + `SafariWebExtensionHandler` (fresh Keychain read per message) | ✅ |
| In-app "how to enable" | `ExtensionsView` | ✅ |

## Architecture (§6)

| Requirement | Status |
|---|---|
| Targets Linksort / ShareExtension / SafariExtension / LinksortKit / LinksortTests / LinksortUITests; team, bundle ids, scheme, iOS 17 | ✅ (`LinksortKit` is a local Swift package product linked by app + both extensions + tests) |
| SwiftUI + `@Observable`, async/await, URLSession, no third-party deps | ✅ |
| Layers: Kit API/Models/Keychain/Theme; app Features/Store/Filters | ✅ |
| iPhone + iPad layouts; Dynamic Type; VoiceOver labels | ✅ |
| Dark theme following the system setting (web only so far; the app is fixed to light in `LinksortApp.swift`) | Not implemented yet |
| 401 → sign out; connectivity error screen with retry | ✅ |
| (iOS) An answer that arrives after signing out or switching accounts is dropped (`APIClient`), and a late answer never replaces a newer copy of the user (`Store.saveUser`) | ✅ (tested) |
| Unit tests (API decoding, NDJSON, errors, filter persistence, groupMessages, tool activity, choices, highlights, gradient hash, tags, Keychain across instances, who may use the app) + UI tests with mocks + opt-in share-sheet end-to-end tests | ✅ (90 Kit + 147 app unit tests, 60 UI tests + 2 E2E) |
| README, AGENTS.md, docs/APP_STORE.md | ✅ |
| App Store readiness: alpha-free icon, privacy manifests, `ITSAppUsesNonExemptEncryption`, shared version/build numbers, archive + screenshot scripts | ✅ (`docs/APP_STORE.md`) |

## Verification

- `xcodebuild -scheme Linksort -destination 'platform=iOS Simulator,name=iPhone 17' build` — succeeds with no warnings in project code (app + both extensions).
- `xcodebuild … test` — **237 unit tests (90 Kit + 147 app) and 58 UI tests pass** on the iPhone 17 simulator (the UI tests cover sign-in, sign-up, a free account's sign-in, list, link pages, old chat, kept draft, graph and sidebar, losing Plus while signed in, the Plus prompt for a refused AI request, the AI consent sheet and prompts and changing the answer in Account, the notes view → article deep link, the Notebook sheet, long-press → selection pill → highlight creation, the mark popover, the sidebar search field, tool-activity cards, link-review choices, buying and restoring Plus with a fake App Store, and every tile control next to a cover image that overflows its frame). Two of the tile tests need the fixed sidebar and skip on iPhone; `TileHitAreaUITests` also passes on the iPad Pro 13-inch (M5) simulator in the two- and three-column grids, including dragging a tile by its cover onto a folder.
- `scripts/kit-test.sh` / `swift test` — the Kit tests also pass on macOS.
- `xcodebuild archive` (Release, generic iOS device) succeeds for app + both extensions; builds have been uploaded to App Store Connect (version 1.0, build numbers ≤ 8).
- Smoke-tested by hand on the iPhone 17 and iPad Pro 13" simulators with the mocked backend (sign-in, all list views, Notes & highlights, sidebar, detail with the Notebook column/sheet and highlights, edit, chat streaming with activity cards, graph, account, extensions, tour, null screens) and against production with the beta account (`scripts/screenshots.sh`, automatic link review + choice buttons).
- Validated by the maintainer on a physical iPhone.

Still worth a first pass on a real device / against production:

- Keychain sharing, share-sheet activation and `Action.js` results from Safari have been verified on device (that is how the stale-session bug was found) and are covered by the end-to-end test on the simulator. Still to watch on device: the `openURL:` responder-chain hop to the app, and the Safari extension's native messaging (`sendNativeMessage("application.id", …)`) after an app sign-out — the host process is long-lived, so this is exactly where a cached token would have shown.
- ⚠️ Forgot-password CSRF scraping against the live site; WKWebView sizing on very long corpora; graph performance with ~1000 nodes.
- `TEST_RUNNER_SHARE_E2E=1 … -only-testing:LinksortUITests/ShareExtensionUITests` — the real app + Share Extension against an in-runner HTTP server: save as A, sign out → "Please sign in", sign in as B → saved as B, with `noAI` because B declined AI; and for the plans: a free account saves, a Plus account saves, and it still saves after losing Plus. Passes on the iPhone 17 simulator (iOS 26.5).
- ⚠️ Highlights against real articles: the native edit-menu "Highlight" actions (`buildMenu(with:)`) on a device, selection handles inside the outer `ScrollView`, and anchoring on corpora with unusual markup (the mock corpus is plain paragraphs).

import SwiftUI
import LinksortKit

/// `ChatSidepanel.jsx`: "Chat" header with a "New chat" button, message list,
/// pill composer.
struct ChatView: View {
    let isSheet: Bool

    @Environment(AppState.self) private var app
    @Environment(ChatModel.self) private var chat
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAIConsentOpen = false
    @State private var isPaywallOpen = false

    private var needsConsent: Bool { chat.access == .unanswered || chat.access == .declined }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if isSheet {
                    LSIconButton(systemImage: "xmark", label: "Hide chat", variant: .ghost, size: .sm) { dismiss() }
                } else {
                    Color.clear.frame(width: 32, height: 32)
                }
                Spacer()
                Text("Chat")
                    .font(.inter(Theme.Fonts.lg, weight: .bold, relativeTo: .headline))
                    .foregroundStyle(Theme.Colors.gray800)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                LSIconButton(systemImage: "square.and.pencil", label: "New chat", variant: .ghost, size: .sm) {
                    if needsConsent { isAIConsentOpen = true } else { Task { await chat.createConversation() } }
                }
                .disabled(chat.messages.isEmpty || chat.isStreaming)
                .accessibilityIdentifier("new-chat")
            }
            .padding(.horizontal, 16)
            .frame(height: isSheet ? 56 : Theme.Layout.headerHeight)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.gray100).frame(height: 1) }

            MessageListView()

            // At large text sizes the card can be taller than the space above
            // the keyboard. The message box gets its height first, and the
            // card scrolls in what is left.
            if needsConsent || chat.isPlusPromptShown {
                ViewThatFits(in: .vertical) {
                    prompt
                    ScrollView { prompt }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .layoutPriority(1)
            }

            MessageInputView {
                if needsConsent { isAIConsentOpen = true } else { chat.sendDraft(pageContext: app.currentPageContext()) }
            }
            .layoutPriority(2)
        }
        .background(Color.white)
        .aiConsentSheet(isPresented: $isAIConsentOpen)
        .paywallSheet(isPresented: $isPaywallOpen)
        .task {
            await chat.load()
            await startLinkReviewIfDue()
        }
        .onChange(of: scenePhase) { _, phase in
            // The chat pane may already be on screen (iPad column) when the app
            // returns to the foreground; that is the mobile "page load".
            if phase == .active { Task { await startLinkReviewIfDue() } }
        }
        .onChange(of: chat.canAsk) { _, canAsk in
            // The account got Plus or allowed AI while the chat was open.
            if canAsk, app.isSignedIn { Task { await chat.load() } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat")
    }

    @ViewBuilder private var prompt: some View {
        if needsConsent {
            AIConsentPrompt(feature: .assistant, access: chat.access) { isAIConsentOpen = true }
        } else {
            PlusPrompt(feature: .assistant) { isPaywallOpen = true }
        }
    }

    /// `ChatProvider`'s one-shot effect: only runs while the pane is visible.
    /// Skipped for scripted runs so screenshots and UI tests stay deterministic.
    private func startLinkReviewIfDue() async {
        guard !AppState.isScreenshotMode || AppState.screenshotAllowsLinkReview,
              chat.activeStatus == .loaded || chat.conversationsStatus == .loaded else { return }
        await chat.startLinkReviewIfDue(pageContext: app.currentPageContext())
    }
}

/// `MessageList.jsx`
struct MessageListView: View {
    @Environment(ChatModel.self) private var chat
    @Environment(AppState.self) private var app

    private var intro: String {
        switch chat.access {
        case .allowed: return chatIntroMessage
        case .needsPlus: return chatIntroMessageWithoutAssistant
        case .unanswered, .declined: return chatIntroMessageUntilAIIsAllowed
        }
    }

    private var bubbles: [ChatBubble] { MessageGrouping.groupMessages(chat.messages) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if bubbles.isEmpty, !chat.isStreaming {
                        if chat.conversationsStatus.isLoading || chat.activeStatus.isLoading {
                            HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 24)
                        } else if let error = chat.conversationsStatus.error ?? chat.activeStatus.error {
                            VStack(spacing: 8) {
                                Text(error.message).font(.lsSm).foregroundStyle(Theme.Colors.red800)
                                Button("Retry") { Task { await chat.load() } }.buttonStyle(.ls(.solid, size: .sm))
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                        } else {
                            MessageBubbleView(bubble: ChatBubble(id: "intro", role: .assistant, content: [.text(intro)]))
                        }
                    } else {
                        ForEach(Array(bubbles.enumerated()), id: \.element.id) { index, bubble in
                            let isLast = index == bubbles.count - 1
                            let next = index + 1 < bubbles.count ? bubbles[index + 1] : nil
                            MessageBubbleView(
                                bubble: bubble,
                                choicesLive: chat.canAsk && isLast && !chat.isStreaming && bubble.role == .assistant,
                                answeredText: next?.role == .user ? next?.text : nil,
                                onChoiceSelect: { choice in chat.send(choice, pageContext: app.currentPageContext()) }
                            )
                            .id(bubble.id)
                        }
                        if chat.isStreaming {
                            MessageBubbleView(bubble: ChatBubble(id: "streaming", role: .assistant, content: chat.streamingResponse.content, isStreaming: true))
                                .id("streaming")
                        }
                        if chat.canAsk, !chat.isStreaming {
                            HStack {
                                Spacer()
                                Button("Clear Chat") { Task { await chat.createConversation() } }
                                    .buttonStyle(.ls(.ghost, size: .sm))
                                    .accessibilityIdentifier("clear-chat")
                                Spacer()
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentMargins(.vertical, 16, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chat.messages.count) { old, _ in
                if old == 0 { scrollToLastMessage(proxy) } else { scrollToBottom(proxy) }
            }
            .onChange(of: chat.streamingResponse) { _, _ in scrollToBottom(proxy, animated: false) }
            .onChange(of: chat.activeConversationId) { _, _ in scrollToLastMessage(proxy) }
            .onAppear { scrollToLastMessage(proxy) }
        }
    }

    /// A chat opens at the start of its last message, so that a long answer
    /// reads from its first line. A short one ends up at the bottom anyway.
    private func scrollToLastMessage(_ proxy: ScrollViewProxy) {
        guard !chat.isStreaming, let last = bubbles.last else { return scrollToBottom(proxy, animated: false) }
        proxy.scrollTo(last.id, anchor: .top)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
        } else {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }
}

/// `MessageItem.jsx`: a user bubble (brand, `2xl` with a `md` bottom-right
/// corner, 85% max) or an assistant block that sits directly on the panel:
/// markdown text, activity cards for tool runs, the typing dots while
/// streaming, and choice buttons.
struct MessageBubbleView: View {
    let bubble: ChatBubble
    /// Only the last assistant bubble of a conversation (while not streaming)
    /// gets live choice buttons; older prompts render inactive.
    var choicesLive = false
    /// The user's next message, used to highlight the option they picked.
    var answeredText: String? = nil
    var onChoiceSelect: ((String) -> Void)? = nil

    private var isUser: Bool { bubble.role == .user }

    var body: some View {
        Group {
            if isUser {
                userBubble
            } else {
                assistantBlock
            }
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(isUser ? "You" : "Assistant"): \(bubble.text)")
    }

    private var userBubble: some View {
        HStack {
            // ~15% of the panel stays free on the left (`maxWidth="85%"`).
            Spacer(minLength: 56)
            Text(bubble.text.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.lsSm)
                .lineSpacing(3)
                .foregroundStyle(.white)
                .textSelection(.enabled)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.Colors.brand500)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.xxl, bottomLeadingRadius: Theme.Radius.xxl, bottomTrailingRadius: Theme.Radius.md, topTrailingRadius: Theme.Radius.xxl, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var assistantBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            let blocks = bubble.blocks
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case let .text(text):
                    MarkdownText(markdown: text)
                case let .activity(chips):
                    ToolActivityView(chips: chips)
                }
            }
            if bubble.isStreaming || blocks.isEmpty {
                TypingIndicator()
            }
            if let choices = bubble.choices {
                ChoiceButtons(choices: choices, live: choicesLive, answeredText: answeredText, onSelect: onChoiceSelect)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// `TypingIndicator` in `MessageItem.jsx`: three dots that take turns.
struct TypingIndicator: View {
    @State private var phase = 0

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Theme.Colors.gray500)
                    .frame(width: 6, height: 6)
                    .opacity(phase == i ? 1 : 0.25)
                    .offset(y: phase == i ? -2 : 0)
            }
        }
        .frame(height: 20)
        .padding(.horizontal, 4)
        .accessibilityLabel("Assistant is typing")
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                withAnimation(.easeInOut(duration: 0.25)) { phase = (phase + 1) % 3 }
            }
        }
    }
}

/// `ToolActivity.jsx`: a run of consecutive tool calls as one quiet activity
/// card — a header that says what is happening, then one row per call. Raw
/// tool names never show.
struct ToolActivityView: View {
    let chips: [ToolUseChip]
    @State private var pulse = false

    private var working: Bool { ToolActivity.isWorking(chips) }
    private var failed: Bool { ToolActivity.hasFailure(chips) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(working ? Theme.Colors.brand500 : (failed ? Theme.Colors.red800 : Theme.Colors.green600))
                    .frame(width: 6, height: 6)
                    .opacity(working && pulse ? 0.35 : 1)
                Text(ToolActivity.title(for: chips))
                    .font(.inter(Theme.Fonts.xs, weight: .semibold, relativeTo: .caption))
                    .foregroundStyle(Theme.Colors.gray700)
                    .accessibilityIdentifier("tool-activity-title")
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Colors.gray50)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.gray100).frame(height: 1) }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(chips) { chip in
                    let done = chip.status != .pending
                    HStack(spacing: 8) {
                        StatusGlyph(status: chip.status)
                        Text(ToolActivity.label(for: chip.name, done: done))
                            .font(.lsXs)
                            .foregroundStyle(done ? Theme.Colors.gray700 : Theme.Colors.gray800)
                            .lineLimit(1)
                    }
                    .frame(height: 24)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.Colors.gray200, lineWidth: 1))
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tool-activity")
        .task(id: working) {
            guard working else { pulse = false; return }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.6)) { pulse.toggle() }
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }

    private struct StatusGlyph: View {
        let status: ToolUseStatus
        var body: some View {
            Group {
                switch status {
                case .success:
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(Theme.Colors.green600)
                        .clipShape(Circle())
                        .transition(.scale.combined(with: .opacity))
                case .error:
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(Theme.Colors.red800)
                        .clipShape(Circle())
                case .pending:
                    ProgressView().controlSize(.mini).tint(Theme.Colors.brand500).frame(width: 16, height: 16)
                }
            }
            .animation(.easeOut(duration: 0.2), value: status)
        }
    }
}

/// `ChoiceButtons` in `MessageItem.jsx`: the options of a trailing ```choices
/// block as wrapping pill buttons. Tapping one sends its text verbatim as the
/// user's next message; answered prompts render inactive with the chosen
/// option solid.
struct ChoiceButtons: View {
    let choices: [String]
    let live: Bool
    var answeredText: String?
    var onSelect: ((String) -> Void)?

    private var answered: String? { answeredText?.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        FlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(choices, id: \.self) { choice in
                let selected = answered == choice
                Button {
                    onSelect?(choice)
                } label: {
                    Text(choice)
                        .font(.lsSmSemibold)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(minHeight: Theme.Layout.buttonHeightSm)
                }
                .buttonStyle(ChoiceButtonStyle(selected: selected))
                .disabled(!live)
                .opacity(live ? 1 : (selected ? 0.9 : 0.5))
                .accessibilityIdentifier("chat-choice")
                .accessibilityHint(live ? "Sends this reply" : "")
            }
        }
    }
}

/// Chakra `colorScheme="brand"` `outline` / `solid` (selected) small pill
/// button whose label may wrap.
private struct ChoiceButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .foregroundStyle(selected ? Color.white : Theme.Colors.brand500)
            .background(selected ? Theme.Colors.brand500 : (pressed ? Theme.Colors.brand25 : Color.white))
            .overlay(
                Capsule()
                    .strokeBorder(Theme.Colors.brand500, lineWidth: selected ? 0 : 1)
            )
            .clipShape(Capsule())
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.15), value: pressed)
    }
}

/// `MessageInput.jsx`: a `2xl` pill on Paper with a Pencil border that turns
/// white with a Pen Blue border on focus; borderless growing field inside; a
/// round brand send button (35% when empty) swapped for a round gray stop
/// button while streaming.
struct MessageInputView: View {
    let onSend: () -> Void
    @Environment(ChatModel.self) private var chat
    @FocusState private var focused: Bool

    private var canSend: Bool {
        !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !chat.isLoading && !chat.isStreaming
    }

    var body: some View {
        @Bindable var chat = chat
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if chat.draft.isEmpty {
                    Text("Ask about your links…")
                        .font(.lsSm)
                        .foregroundStyle(Theme.Colors.gray500)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $chat.draft)
                    .font(.lsSm)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.Colors.gray800)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 32, maxHeight: 132)
                    .fixedSize(horizontal: false, vertical: true)
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        // Return sends; Shift+Return inserts a newline (hardware keyboards).
                        if press.modifiers.contains(.shift) { return .ignored }
                        send()
                        return .handled
                    }
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("chat-input")
            }
            .padding(.leading, 10)

            if chat.isStreaming {
                Button { chat.abort() } label: {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.Colors.gray800).frame(width: 10, height: 10)
                        .frame(width: Theme.Layout.buttonHeightSm, height: Theme.Layout.buttonHeightSm)
                }
                .buttonStyle(.ls(.solid, size: .sm, icon: true, radius: 999))
                .accessibilityLabel("Stop generating")
                .accessibilityIdentifier("chat-stop")
            } else {
                LSIconButton(systemImage: "arrow.up", label: "Send message", variant: .brand, size: .sm, radius: 999, isLoading: chat.isLoading) {
                    send()
                }
                .disabled(!canSend)
                .accessibilityIdentifier("chat-send")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(focused ? Color.white : Theme.Colors.gray50)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.xxl, style: .continuous)
                .strokeBorder(focused ? Theme.Colors.brand300 : Theme.Colors.gray200, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xxl, style: .continuous))
        .animation(.easeOut(duration: 0.2), value: focused)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(Color.white)
    }

    private func send() {
        guard canSend else { return }
        onSend()
    }
}

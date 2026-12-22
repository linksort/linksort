import XCTest
@testable import LinksortKit

final class MessageGroupingTests: XCTestCase {
    func testGroupMessagesMergesAssistantAndToolUse() throws {
        let conv = try APIClient.decoder.decode(ConversationEnvelope.self, from: Fixtures.data("conversation.json")).conversation
        let bubbles = MessageGrouping.groupMessages(conv.messages)
        XCTAssertEqual(bubbles.count, 2)
        XCTAssertEqual(bubbles[0].role, .user)
        XCTAssertEqual(bubbles[0].content, [.text("Organize my links")])
        XCTAssertEqual(bubbles[1].role, .assistant)
        XCTAssertEqual(bubbles[1].id, "m2")
        XCTAssertEqual(bubbles[1].content, [
            .text("Sure, let me look."),
            .toolUse(ToolUseChip(id: "t1", name: "get_links", status: .success)),
            .text("Done!"),
        ])
    }

    func testGroupMessagesStartsNewGroupAfterUser() {
        let msgs = [
            Message(id: "1", role: .assistant, text: "A"),
            Message(id: "2", role: .user, text: "Q"),
            Message(id: "3", role: .assistant, text: "B"),
            Message(id: "4", role: .assistant, text: "C"),
        ]
        let bubbles = MessageGrouping.groupMessages(msgs)
        XCTAssertEqual(bubbles.map(\.role), [.assistant, .user, .assistant])
        XCTAssertEqual(bubbles[2].content, [.text("B"), .text("C")])
    }

    func testProcessToolUsePairs() {
        let pairs = [
            ToolUse(id: "a", name: "get_links", type: .request),
            ToolUse(id: "b", name: "create_folder", type: .request),
            ToolUse(id: "a", name: "get_links", type: .response, response: .init(status: "error")),
            ToolUse(id: "b", name: "create_folder", type: .response, response: .init(status: nil)),
            ToolUse(id: "c", name: "orphan", type: .response, response: .init(status: "success")),
        ]
        let chips = MessageGrouping.processToolUsePairs(pairs)
        XCTAssertEqual(chips.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(chips[0].status, .error)
        XCTAssertEqual(chips[1].status, .success)
        XCTAssertEqual(chips[2].status, .success)

        let pendingOnly = MessageGrouping.processToolUsePairs([ToolUse(id: "p", name: "get_link", type: .request)])
        XCTAssertEqual(pendingOnly.first?.status, .pending)
    }

    func testStreamingAccumulatorOrdersTextAndTools() {
        var acc = StreamingResponse()
        acc.apply(ConverseEvent(textDelta: "Hel"))
        acc.apply(ConverseEvent(textDelta: "lo"))
        acc.apply(ConverseEvent(toolUseDelta: ToolUseDelta(id: "t", name: "get_links", type: .request)))
        XCTAssertEqual(acc.content, [.text("Hello"), .toolUse(.init(id: "t", name: "get_links", status: .pending))])
        acc.apply(ConverseEvent(toolUseDelta: ToolUseDelta(id: "t", name: "get_links", type: .response, status: "success")))
        acc.apply(ConverseEvent(textDelta: "Bye"))
        XCTAssertEqual(acc.content, [.text("Hello"), .toolUse(.init(id: "t", name: "get_links", status: .success)), .text("Bye")])
        XCTAssertEqual(acc.text, "HelloBye")
    }

    func testConvertToMessagesRoundTripsThroughGrouping() {
        let content: [ChatContent] = [.text("Hi"), .toolUse(.init(id: "t", name: "summarize_link", status: .success)), .text("Done")]
        let messages = MessageGrouping.convertToMessages(content)
        XCTAssertEqual(messages.count, 3)
        XCTAssertEqual(messages[1].role, .user)
        XCTAssertTrue(messages[1].isToolUse)
        XCTAssertEqual(messages[1].toolUse?.count, 2)
        let regrouped = MessageGrouping.groupMessages([Message(id: "u", role: .user, text: "Q")] + messages)
        XCTAssertEqual(regrouped.count, 2)
        XCTAssertEqual(regrouped[1].content, content)
    }

    func testAssistantToolSets() {
        XCTAssertTrue(AssistantTool.userInvalidating.contains("create_folder"))
        XCTAssertTrue(AssistantTool.linksInvalidating.contains("summarize_link"))
        XCTAssertFalse(AssistantTool.userInvalidating.contains("get_links"))
    }

    // MARK: `collapseToolRuns()` / `ToolActivity.jsx`

    func testCollapseToolRunsMergesConsecutiveToolUses() {
        let a = ToolUseChip(id: "a", name: "get_links", status: .success)
        let b = ToolUseChip(id: "b", name: "create_folder", status: .pending)
        let c = ToolUseChip(id: "c", name: "add_link_to_folder", status: .error)
        let blocks = MessageGrouping.collapseToolRuns([.text("Sure."), .toolUse(a), .toolUse(b), .text("  "), .text("Now…"), .toolUse(c)])
        XCTAssertEqual(blocks, [.text("Sure."), .activity([a, b]), .text("Now…"), .activity([c])])
        let bubble = ChatBubble(id: "x", role: .assistant, content: [.toolUse(a), .text("Done\n\n```choices\nYes\nNo\n```")])
        XCTAssertEqual(bubble.blocks, [.activity([a]), .text("Done")])
        XCTAssertEqual(bubble.choices, ["Yes", "No"])
    }

    func testToolActivityCopy() {
        XCTAssertEqual(ToolActivity.label(for: "get_links", done: false), "Looking through your links")
        XCTAssertEqual(ToolActivity.label(for: "get_links", done: true), "Looked through your links")
        XCTAssertEqual(ToolActivity.label(for: "add_link_to_folder", done: true), "Filed a link")
        XCTAssertEqual(ToolActivity.label(for: "brand_new_tool", done: true), "Brand new tool")
        XCTAssertEqual(ToolActivity.label(for: "", done: true), "")

        let ok = ToolUseChip(id: "1", name: "get_links", status: .success)
        let pending = ToolUseChip(id: "2", name: "create_folder", status: .pending)
        let failed = ToolUseChip(id: "3", name: "delete_folder", status: .error)
        XCTAssertEqual(ToolActivity.title(for: [ok]), "Done")
        XCTAssertEqual(ToolActivity.title(for: [ok, ok, ok]), "3 steps done")
        XCTAssertEqual(ToolActivity.title(for: [ok, pending]), "Working on it")
        XCTAssertEqual(ToolActivity.title(for: [ok, failed]), "One step didn't go through")
        XCTAssertEqual(ToolActivity.title(for: [failed, failed]), "2 steps didn't go through")
        XCTAssertTrue(ToolActivity.isWorking([ok, pending]))
        XCTAssertFalse(ToolActivity.isWorking([ok, failed]))
        XCTAssertTrue(ToolActivity.hasFailure([ok, failed]))
    }
}

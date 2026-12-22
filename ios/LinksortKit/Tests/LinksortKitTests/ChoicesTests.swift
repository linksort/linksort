import XCTest
@testable import LinksortKit

/// Port of `frontend/src/utils/__tests__/choices.test.js`.
final class ChoicesTests: XCTestCase {
    func testReturnsTextUnchangedWithoutBlock() {
        let text = "Hello! How can I help you today?"
        XCTAssertEqual(Choices.split(text), .init(body: text))
    }

    func testHandlesEmptyAndNilInput() {
        XCTAssertEqual(Choices.split(""), .init(body: ""))
        XCTAssertEqual(Choices.split(nil), .init(body: ""))
    }

    func testParsesTrailingChoicesBlock() {
        let text = "Want me to create a \"Couch Options\" folder?\n\n```choices\nYes, do it\nNo thanks\nShow me the links first\n```"
        XCTAssertEqual(Choices.split(text), .init(
            body: "Want me to create a \"Couch Options\" folder?",
            choices: ["Yes, do it", "No thanks", "Show me the links first"]
        ))
    }

    func testToleratesTrailingWhitespaceAfterBlock() {
        let text = "Proceed?\n\n```choices\nYes\nNo\n```\n  \n"
        XCTAssertEqual(Choices.split(text), .init(body: "Proceed?", choices: ["Yes", "No"]))
    }

    func testIgnoresBlankLinesAndTrimsOptions() {
        let text = "Pick one.\n\n```choices\n  Option A  \n\nOption B\n```"
        XCTAssertEqual(Choices.split(text).choices, ["Option A", "Option B"])
    }

    func testSingleOptionBlockIsStrippedButYieldsNoChoices() {
        let text = "Proceed?\n\n```choices\nYes\n```"
        XCTAssertEqual(Choices.split(text), .init(body: "Proceed?"))
    }

    func testCapsAtFiveOptions() {
        let text = "Pick.\n\n```choices\nA\nB\nC\nD\nE\nF\nG\n```"
        XCTAssertEqual(Choices.split(text).choices, ["A", "B", "C", "D", "E"])
    }

    func testDoesNotParseBlockThatIsNotAtEnd() {
        let text = "Before\n\n```choices\nYes\nNo\n```\n\nAnd some text after."
        XCTAssertEqual(Choices.split(text), .init(body: text))
    }

    func testLeavesNonChoicesCodeBlocksAlone() {
        let text = "Here is code:\n\n```js\nconsole.log(1)\n```"
        XCTAssertEqual(Choices.split(text), .init(body: text))
    }

    func testUsesLastChoicesBlockWithSeveralFences() {
        let text = "```js\nx\n```\n\nProceed?\n\n```choices\nYes\nNo\n```"
        XCTAssertEqual(Choices.split(text), .init(body: "```js\nx\n```\n\nProceed?", choices: ["Yes", "No"]))
    }

    func testHidesPartialFenceWhileStreaming() {
        XCTAssertEqual(Choices.split("Proceed?\n\n``"), .init(body: "Proceed?\n\n``"))
        XCTAssertEqual(Choices.split("Proceed?\n\n```"), .init(body: "Proceed?", partial: true))
        XCTAssertEqual(Choices.split("Proceed?\n\n```cho"), .init(body: "Proceed?", partial: true))
        XCTAssertEqual(Choices.split("Proceed?\n\n```choices\nYes, do"), .init(body: "Proceed?", partial: true))
    }

    func testDoesNotHidePartialFenceThatCannotBeChoices() {
        let text = "Here:\n\n```json\n{"
        XCTAssertEqual(Choices.split(text), .init(body: text))
    }

    // MARK: - Bubble integration

    func testBubbleExposesChoicesAndStrippedContent() {
        let bubble = ChatBubble(id: "b", role: .assistant, content: [
            .text("Looking…"),
            .toolUse(ToolUseChip(id: "t", name: "get_links", status: .success)),
            .text("Create the folder?\n\n```choices\nYes\nNo\n```"),
        ])
        XCTAssertEqual(bubble.choices, ["Yes", "No"])
        XCTAssertEqual(bubble.displayContent, [
            .text("Looking…"),
            .toolUse(ToolUseChip(id: "t", name: "get_links", status: .success)),
            .text("Create the folder?"),
        ])
    }

    func testStreamingAndUserBubblesHaveNoChoices() {
        let text = "Create the folder?\n\n```choices\nYes\nNo\n```"
        XCTAssertNil(ChatBubble(id: "s", role: .assistant, content: [.text(text)], isStreaming: true).choices)
        XCTAssertNil(ChatBubble(id: "u", role: .user, content: [.text(text)]).choices)
        XCTAssertEqual(ChatBubble(id: "u", role: .user, content: [.text(text)]).displayContent, [.text(text)])
        // Partial block mid-stream is hidden from the rendered text.
        XCTAssertEqual(ChatBubble(id: "s", role: .assistant, content: [.text("Proceed?\n\n```cho")], isStreaming: true).displayContent, [.text("Proceed?")])
    }

    func testGroupMessagesHidesLinkReviewTrigger() {
        let msgs = [
            Message(id: "1", role: .user, text: "{\"links\":[]}", kind: Message.kindLinkReviewTrigger),
            Message(id: "2", role: .assistant, text: "You saved 3 links."),
        ]
        let bubbles = MessageGrouping.groupMessages(msgs)
        XCTAssertEqual(bubbles.count, 1)
        XCTAssertEqual(bubbles[0].role, .assistant)
    }

    func testConverseRequestEncodesTriggerOrMessage() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        let trigger = try enc.encode(ConverseRequest(trigger: ConverseRequest.linkReviewTrigger, pageContext: PageContext(route: "/")))
        XCTAssertEqual(String(decoding: trigger, as: UTF8.self), #"{"pageContext":{"query":{},"route":"\/"},"trigger":"link_review"}"#)
        let message = try enc.encode(ConverseRequest(message: "hi"))
        XCTAssertEqual(String(decoding: message, as: UTF8.self), #"{"message":"hi"}"#)
    }

    func testDecodesKindsAndLastLinkReviewAt() throws {
        let json = """
        {"conversation":{"id":"c","kind":"link_review","createdAt":"2024-09-04T18:21:07Z","updatedAt":"2024-09-04T18:21:07Z","length":1,
          "messages":[{"id":"m","role":"user","text":"x","kind":"link_review_trigger","createdAt":"2024-09-04T18:21:07Z","sequenceNumber":0,"isToolUse":false}]},
         "newLinkCount":4}
        """
        let review = try APIClient.decoder.decode(LinkReview.self, from: Data(json.utf8))
        XCTAssertEqual(review.conversation.kind, Conversation.kindLinkReview)
        XCTAssertEqual(review.newLinkCount, 4)
        XCTAssertTrue(review.conversation.messages[0].isHidden)

        let never = try APIClient.decoder.decode(UserEnvelope.self, from: Data(#"{"user":{"id":"u","lastLinkReviewAt":"0001-01-01T00:00:00Z"}}"#.utf8)).user
        XCTAssertNil(never.lastLinkReviewAt)
        let stamped = try APIClient.decoder.decode(UserEnvelope.self, from: Data(#"{"user":{"id":"u","lastLinkReviewAt":"2024-09-04T18:21:07Z"}}"#.utf8)).user
        XCTAssertNotNil(stamped.lastLinkReviewAt)
    }
}

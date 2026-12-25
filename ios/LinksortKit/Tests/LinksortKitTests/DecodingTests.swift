import XCTest
@testable import LinksortKit

final class DecodingTests: XCTestCase {
    func testDecodeUser() throws {
        let env = try APIClient.decoder.decode(UserEnvelope.self, from: Fixtures.data("user.json"))
        let user = env.user
        XCTAssertEqual(user.id, "u1")
        XCTAssertEqual(user.email, "alex@example.com")
        XCTAssertEqual(user.token, "test-token")
        XCTAssertFalse(user.hasSeenWelcomeTour)
        XCTAssertEqual(user.folderTree.children.count, 1)
        XCTAssertEqual(user.folderTree.children[0].name, "Long Reads")
        XCTAssertEqual(user.folderTree.children[0].children[0].name, "Essays")
        XCTAssertEqual(user.tagTree.children[0].path, "Food & Drink")
        XCTAssertEqual(user.tagTree.children[0].children[0].path, "Food & Drink/Cooking & Recipes")
        XCTAssertEqual(user.userTags["to-read"], 7)
        XCTAssertEqual(user.sortedUserTags, ["recipes", "to-read"])
        XCTAssertEqual(user.plan, "plus")
        XCTAssertEqual(user.features, .all)

        // Fractional seconds with 3 and 9 digits both parse.
        let cal = Calendar(identifier: .gregorian)
        var comps = cal.dateComponents(in: TimeZone(identifier: "UTC")!, from: user.createdAt)
        XCTAssertEqual(comps.hour, 18)
        XCTAssertEqual(comps.minute, 21)
        comps = cal.dateComponents(in: TimeZone(identifier: "UTC")!, from: user.updatedAt)
        XCTAssertEqual(comps.second, 7)
    }

    private func decodeUser(_ fields: String) throws -> User {
        let json = #"{"user":{"id":"u2","email":"someone@example.com""# + fields + "}}"
        return try APIClient.decoder.decode(UserEnvelope.self, from: Data(json.utf8)).user
    }

    func testDecodeUserPlanAndFeatures() throws {
        let freeUser = try decodeUser(#","plan":"free","features":{"assistant":false,"autoTags":false,"summaries":false}"#)
        XCTAssertEqual(freeUser.plan, "free")
        XCTAssertEqual(freeUser.features, .none)

        // A present features object defaults omitted keys to false.
        let partialUser = try decodeUser(#","plan":"free","features":{"summaries":true}"#)
        XCTAssertFalse(partialUser.features.assistant)
        XCTAssertFalse(partialUser.features.autoTags)
        XCTAssertTrue(partialUser.features.summaries)

        // Absent (older server): Plus with every feature.
        let legacyUser = try decodeUser("")
        XCTAssertEqual(legacyUser.plan, "plus")
        XCTAssertEqual(legacyUser.features, .all)

        // The server's computed billing object is ignored.
        let billed = try decodeUser(#","plan":"plus","billing":{"status":"canceled","canManage":false}"#)
        XCTAssertEqual(billed.plan, "plus")
    }

    /// What an account can do comes from `features`, never from the plan.
    func testHasFollowsFeaturesAndNotThePlan() throws {
        let free = try decodeUser(#","plan":"free","features":{"assistant":false,"autoTags":false,"summaries":false}"#)
        let partial = try decodeUser(#","plan":"free","features":{"assistant":true,"autoTags":false,"summaries":true}"#)
        let plusWithout = try decodeUser(#","plan":"plus","features":{"assistant":false,"autoTags":true,"summaries":false}"#)
        // Billing off: every feature is on. An older server sends no features.
        let billingOff = try decodeUser(#","plan":"free","features":{"assistant":true,"autoTags":true,"summaries":true},"billing":{"enabled":false}"#)
        let older = try decodeUser("")

        XCTAssertEqual(UserFeature.allCases.filter(free.has), [])
        XCTAssertEqual(UserFeature.allCases.filter(partial.has), [.assistant, .summaries])
        XCTAssertEqual(UserFeature.allCases.filter(plusWithout.has), [.autoTags])
        XCTAssertEqual(UserFeature.allCases.filter(billingOff.has), UserFeature.allCases)
        XCTAssertEqual(UserFeature.allCases.filter(older.has), UserFeature.allCases)
    }

    func testDecodeLinkAndUser() throws {
        let env = try APIClient.decoder.decode(LinkAndUserEnvelope.self, from: Fixtures.data("link.json"))
        let link = env.link
        XCTAssertEqual(link.id, "l1")
        XCTAssertEqual(link.site, "NYT Cooking")
        XCTAssertEqual(link.userTags, ["recipes"])
        XCTAssertEqual(link.tagPaths.count, 2)
        XCTAssertEqual(link.tagDetails[0].filterPath, "Food & Drink/Cooking & Recipes")
        XCTAssertEqual(link.tagDetails[0].displayLabel, "Food & Drink -> Cooking & Recipes")
        XCTAssertEqual(link.primaryTagGroup, "Food & Drink")
        XCTAssertTrue(link.isSummarized)
        XCTAssertFalse(link.isInFolder)
        XCTAssertNotNil(env.user)
        XCTAssertEqual(env.user?.hasSeenWelcomeTour, true)
    }

    func testDecodeLinkWithMissingOptionalFields() throws {
        let json = #"{"link":{"id":"x","url":"https://a.b"}}"#.data(using: .utf8)!
        let env = try APIClient.decoder.decode(LinkEnvelope.self, from: json)
        XCTAssertEqual(env.link.folderId, "root")
        XCTAssertEqual(env.link.tagDetails, [])
        XCTAssertEqual(env.link.displayTitle, "https://a.b")
    }

    func testDecodeConversation() throws {
        let env = try APIClient.decoder.decode(ConversationEnvelope.self, from: Fixtures.data("conversation.json"))
        let conv = env.conversation
        XCTAssertEqual(conv.id, "c1")
        XCTAssertEqual(conv.messages.count, 5)
        XCTAssertEqual(conv.messages[0].role, .user)
        XCTAssertEqual(conv.messages[0].pageContext?.route, "/")
        XCTAssertEqual(conv.messages[0].pageContext?.query["folder"], "root")
        XCTAssertNil(conv.messages[2].text)
        XCTAssertTrue(conv.messages[2].isToolUse)
        XCTAssertEqual(conv.messages[2].toolUse?.first?.type, .request)
        XCTAssertEqual(conv.messages[3].toolUse?.first?.responseStatus, .success)
    }

    func testDecodeConverseEvents() throws {
        let events = NDJSONParser.parseConverseEvents(try Fixtures.data("stream.ndjson"))
        XCTAssertEqual(events.count, 5)
        XCTAssertEqual(events[0].textDelta, "Let me ")
        XCTAssertEqual(events[2].toolUseDelta?.type, .request)
        XCTAssertEqual(events[3].toolUseDelta?.resolvedStatus, .success)
    }

    func testDecodeTheLineThatEndsAFailedReply() {
        for end in ["", "\n"] {
            let events = NDJSONParser.parseConverseEvents(Data((#"{"textDelta":"Half"}"# + "\n" + #"{"error":true}"# + end).utf8))
            XCTAssertEqual(events, [ConverseEvent(textDelta: "Half"), ConverseEvent(error: true)])
        }
    }

    func testEncodeUpdateLinkRequestOmitsNils() throws {
        let data = try APIClient.encoder.encode(UpdateLinkRequest(isFavorite: true))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj.count, 1)
        XCTAssertEqual(obj["isFavorite"] as? Bool, true)

        let tags = try APIClient.encoder.encode(UpdateLinkRequest(userTags: []))
        let obj2 = try XCTUnwrap(JSONSerialization.jsonObject(with: tags) as? [String: Any])
        XCTAssertEqual((obj2["userTags"] as? [String])?.count, 0)
    }

    func testEncodeCreateLinkRequestOmitsEmptyStrings() throws {
        let data = try APIClient.encoder.encode(CreateLinkRequest(url: "https://a.b", title: "", favicon: nil, description: "d"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(obj.keys), ["url", "description", "noAI"])
    }

    /// The server takes silence for a yes, so a save says `noAI` unless told
    /// that the account allowed AI.
    func testASaveSaysNoAIUnlessItIsAllowed() throws {
        func body(_ r: CreateLinkRequest) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: APIClient.encoder.encode(r)) as? [String: Any])
        }
        XCTAssertEqual(try body(CreateLinkRequest(url: "https://a.b"))["noAI"] as? Bool, true)
        XCTAssertNil(try body(CreateLinkRequest(url: "https://a.b", allowsAI: true))["noAI"])
    }

    func testEncodeCreateFolderRequestDropsRootParent() throws {
        let data = try APIClient.encoder.encode(CreateFolderRequest(name: "A", parentId: "root"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(obj.keys), ["name"])
    }

    func testLinkQueryItems() {
        let q = LinkQuery(page: 2, size: 1000, sort: .oldestFirst, search: "cat", favorite: true, annotated: false, folderId: "f1", tagPath: "Food & Drink/Cooking & Recipes", userTag: "")
        let dict = Dictionary(uniqueKeysWithValues: q.queryItems.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(dict["page"], "2")
        XCTAssertEqual(dict["size"], "1000")
        XCTAssertEqual(dict["sort"], "1")
        XCTAssertEqual(dict["favorite"], "1")
        XCTAssertEqual(dict["annotated"], "0")
        XCTAssertEqual(dict["folder"], "f1")
        XCTAssertEqual(dict["tag"], "Food & Drink/Cooking & Recipes")
        XCTAssertEqual(q.pageContextQuery, ["page": "2", "search": "cat", "favorite": "1", "folder": "f1", "tag": "Food & Drink/Cooking & Recipes"])
        XCTAssertEqual(q.contextIndex, "f1Food & Drink/Cooking & Recipes")
    }

    func testMakeURLEscapesAmpersandsInTagPaths() {
        let client = makeClient()
        let url = client.makeURL("/api/links", query: LinkQuery(tagPath: "Food & Drink/Cooking & Recipes").queryItems)
        let s = url.absoluteString
        XCTAssertTrue(s.contains("tag=Food%20%26%20Drink/Cooking%20%26%20Recipes") || s.contains("tag=Food%20&%20Drink") == false)
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(comps.queryItems?.first(where: { $0.name == "tag" })?.value, "Food & Drink/Cooking & Recipes")
    }
}

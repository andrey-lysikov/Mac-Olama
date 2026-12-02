//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class AnswerTextTests: XCTestCase {
    func testVisibleRemovesReasoningAndKeepsAnswer() {
        XCTAssertEqual(AnswerText.visible("before<think>private</think>after"), "beforeafter")
        XCTAssertEqual(AnswerText.visible("private</think>public"), "public")
        XCTAssertEqual(AnswerText.reasoning("<think>one</think><think>two</think>answer"), "one\n\ntwo")
    }

    func testUnclosedReasoningIsHiddenWhileStreaming() {
        XCTAssertEqual(AnswerText.visible("visible<reasoning>still private"), "visible")
        XCTAssertEqual(AnswerText.reasoning("visible<reasoning>still private"), "still private")
    }

    func testToolPayloadsAndWrappersDoNotLeakIntoAnswer() {
        let raw = "<response>Hello<tool_call>{\"x\":1}</tool_call><tool_response>secret</tool_response></response>"
        XCTAssertEqual(AnswerText.visible(raw), "Hello")
    }

    func testPrivateAndFinalChannelsAreSeparated() {
        let raw = "<|channel|>analysis<|message|>hidden<|channel|>final<|message|>shown"
        XCTAssertEqual(AnswerText.visible(raw), "shown")
        XCTAssertEqual(AnswerText.reasoning(raw), "hidden")
    }

    func testControlTagsInsideMarkdownCodeStayLiteral() {
        let raw = "Before `<think>example</think>` after"
        XCTAssertEqual(AnswerText.visible(raw), raw)
        XCTAssertEqual(AnswerText.reasoning(raw), "")
    }

    func testTitleUsesFirstLineAndLimitsLength() {
        XCTAssertEqual(ConversationService.makeTitle(from: "  First line\nSecond line"), "First line")
        let title = ConversationService.makeTitle(from: String(repeating: "a", count: 140))
        XCTAssertEqual(title.count, 118)
        XCTAssertEqual(title.dropLast().count, 117)
        XCTAssertTrue(title.hasSuffix("…"))
    }

    func testReplyAndCloudBudgetsAreBounded() {
        XCTAssertEqual(ConversationService.replyBudget(context: 4096, atLeast: 1024), 1024)
        XCTAssertEqual(ConversationService.replyBudget(context: 65536, atLeast: 1024), 16384)
        XCTAssertEqual(ConversationService.replyBudget(context: 1_000_000, atLeast: 1024), 32768)
        XCTAssertEqual(ConversationService.cloudOutputBudget(configured: 1), 1024)
        XCTAssertEqual(ConversationService.cloudOutputBudget(configured: 100_000), 32768)
        XCTAssertEqual(ConversationService.cloudOutputBudget(configured: nil), 8192)
    }

    func testToolActivityUsesSafeDisplayValues() {
        let search = ToolCall(id: "1", name: "web_search", argumentsJSON: #"{"query":"  hello\n world  "}"#)
        let searchActivity = AnswerText.activity(for: search, searchProvider: "google")
        XCTAssertEqual(searchActivity.symbol, "magnifyingglass")
        XCTAssertTrue(searchActivity.text.contains("Google"))
        XCTAssertTrue(searchActivity.text.contains("hello world"))
        let file = ToolCall(id: "2", name: "read_file", argumentsJSON: #"{"path":"/tmp/example.txt"}"#)
        let fileActivity = AnswerText.activity(for: file, searchProvider: "")
        XCTAssertEqual(fileActivity.symbol, "doc.text")
        XCTAssertTrue(fileActivity.text.contains("example.txt"))
    }
}

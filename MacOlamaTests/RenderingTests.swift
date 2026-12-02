//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import XCTest
@testable import MacOlama

final class RenderingTests: XCTestCase {
    func testMarkdownParserRecognizesStructuralBlocks() {
        let blocks = MarkdownBlocks.parse("# Heading\n\n- one\n- two\n\n> quote\n\n```swift\nlet x = 1\n```\n\n---")
        XCTAssertEqual(blocks.count, 6)
        guard case .header(let level) = blocks[0].kind else { return XCTFail("Expected heading") }
        XCTAssertEqual(level, 1)
        guard case .listItem(let firstMarker) = blocks[1].kind, case .listItem(let secondMarker) = blocks[2].kind else {
            return XCTFail("Expected list items")
        }
        XCTAssertEqual(firstMarker, "•")
        XCTAssertEqual(secondMarker, "•")
        XCTAssertEqual(blocks[3].quoteDepth, 1)
        guard case .codeBlock(let language) = blocks[4].kind else { return XCTFail("Expected code") }
        XCTAssertEqual(language, "swift")
        XCTAssertEqual(String(blocks[4].text.characters), "let x = 1\n")
        guard case .thematicBreak = blocks[5].kind else { return XCTFail("Expected thematic break") }
    }

    func testMarkdownInlineStylesAndLinksSurviveParsing() {
        let blocks = MarkdownBlocks.parse("**bold** `code` [site](https://example.com)")
        let text = try! XCTUnwrap(blocks.first?.text)
        let intents = text.runs.map { $0.inlinePresentationIntent ?? [] }
        XCTAssertTrue(intents.contains { $0.contains(.stronglyEmphasized) })
        XCTAssertTrue(intents.contains { $0.contains(.code) })
        XCTAssertEqual(text.runs.compactMap(\.link), [URL(string: "https://example.com")!])
    }

    func testAutolinkingAddsURLAttribute() {
        let text = MarkdownBlocks.autolinked("Open https://example.com now")
        XCTAssertEqual(text.runs.compactMap(\.link), [URL(string: "https://example.com")!])
        XCTAssertEqual(String(text.characters), "Open https://example.com now")
    }

    func testMarkdownStreamingSeparatesStableParagraphsFromTail() {
        let split = MarkdownStreamSplit.split("First paragraph\n\nSecond paragraph\n\nunfinished")
        XCTAssertEqual(split.stable, "First paragraph\n\nSecond paragraph\n\n")
        XCTAssertEqual(split.tail, "unfinished")
        XCTAssertEqual(MarkdownStreamSplit.tailKind(of: split.tail), .prose)
        XCTAssertEqual(MarkdownStreamSplit.tailKind(of: "# Heading"), .markup)
    }

    func testMarkdownStreamingKeepsOpenCodeFenceInTail() {
        let text = "Before\n\n```swift\nlet value = 1\n"
        let split = MarkdownStreamSplit.split(text)
        XCTAssertEqual(split.stable, "Before\n\n")
        XCTAssertEqual(split.tail, "```swift\nlet value = 1\n")
        XCTAssertEqual(MarkdownStreamSplit.tailKind(of: split.tail), .code)
    }

    func testReasoningTaggerWrapsRemoteReasoningAndClosesBeforeContent() async throws {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: GenerationEvent.self)
        var tagger = ReasoningTagger()
        tagger.reasoning("think", into: continuation)
        tagger.reasoning(" more", into: continuation)
        tagger.content("answer", into: continuation)
        tagger.content(" again", into: continuation)
        continuation.finish()
        var tokens: [String] = []
        for try await event in stream {
            if case .token(let token) = event { tokens.append(token) }
        }
        XCTAssertEqual(tokens, ["<think>", "think", " more", "</think>", "answer", " again"])
    }

    @MainActor
    func testChatExportSanitizesFileNamesAndEscapesHTML() {
        let chat = Chat(title: " A/B:C\\D\nE ", origin: .window)
        XCTAssertEqual(ChatExport.fileName(for: chat), "A B C D E")
        let entry = ChatExport.Entry(isUser: true, author: "<You>", date: Date(timeIntervalSince1970: 0), text: "<script>&\"")
        let html = ChatExport.html(chat: chat, entries: [entry])
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertTrue(html.contains("&lt;script&gt;&amp;&quot;"))
        XCTAssertTrue(html.contains("&lt;You&gt;"))
        let markdown = ChatExport.markdown(chat: chat, entries: [entry])
        XCTAssertTrue(markdown.hasPrefix("# A B C D E\n"))
        XCTAssertTrue(markdown.contains("<script>&\""))
    }

    func testDocumentExtractorReadsTextAndClipsLargeInput() throws {
        let extracted = DocumentExtractor.extract(data: Data("hello".utf8), name: "note.txt", type: nil)
        guard case .document(let document)? = extracted else { return XCTFail("Expected document") }
        XCTAssertEqual(document, DocumentInput(name: "note.txt", text: "hello"))
        let clipped = DocumentExtractor.clip(String(repeating: "x", count: DocumentExtractor.maxCharacters + 10))
        XCTAssertTrue(clipped.hasSuffix("…[truncated]"))
        XCTAssertGreaterThan(clipped.count, DocumentExtractor.maxCharacters)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("file body".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        guard case .document(let fromFile)? = DocumentExtractor.extract(url: url) else { return XCTFail("Expected file document") }
        XCTAssertEqual(fromFile.text, "file body")
    }

    @MainActor
    func testPasteboardAttachmentsReadsTextAndWebURL() {
        let pasteboard = NSPasteboard(name: .init("MacOlamaTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("plain text", forType: .string)
        guard case .text(let text)? = PasteboardAttachments.read(from: pasteboard) else { return XCTFail("Expected text") }
        XCTAssertEqual(text, "plain text")
        pasteboard.clearContents()
        pasteboard.setString("https://example.com", forType: .URL)
        guard case .webURL(let url)? = PasteboardAttachments.read(from: pasteboard) else { return XCTFail("Expected URL") }
        XCTAssertEqual(url.absoluteString, "https://example.com")
    }
}

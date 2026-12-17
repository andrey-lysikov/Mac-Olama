//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import XCTest
@testable import MacOlama

final class ParserTests: XCTestCase {
    func testDuckDuckGoParserUnwrapsLinksCollectsSnippetsAndAppliesLimit() throws {
        let html = """
            <a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fpath&amp;x=1">First</a>
            <a class="result__snippet">First snippet</a>
            <a class="result__a" href="https://second.example">Second</a>
            <a class="result__snippet">Second snippet</a>
            """
        let results = try DuckDuckGoProvider.parse(html: html, limit: 1)
        XCTAssertEqual(results, [SearchResult(title: "First", url: "https://example.com/path", snippet: "First snippet")])
    }

    func testGoogleParserExtractsExternalResults() throws {
        let html = """
            <a href="/url?q=https://example.com/article"><h3>Example article</h3></a><div>Article snippet</div>
            <a href="/url?q=https://google.com/internal"><h3>Internal</h3></a>
            """
        let results = try GoogleProvider.parse(html: html, limit: 10)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].title, "Example article")
        XCTAssertEqual(results[0].url, "https://example.com/article")
        XCTAssertTrue(results[0].snippet.contains("Article snippet"))
    }

    func testHTMLExtractionRemovesChromeAndProducesMarkdown() throws {
        let html = """
            <html><head><title>Example page</title><script>bad()</script></head>
            <body><nav>Navigation</nav><main><h1>Heading</h1><p>Hello <strong>world</strong></p>
            <p><a href="/relative">Link</a></p><pre><code class="language-swift">let x = 1</code></pre></main></body></html>
            """
        let page = try PageExtractor.extract(html: html, url: URL(string: "https://example.com/root/"), maxCharacters: 5000)
        XCTAssertEqual(page.title, "Example page")
        XCTAssertTrue(page.markdown.contains("# Heading"))
        XCTAssertTrue(page.markdown.contains("Hello **world**"))
        XCTAssertTrue(page.markdown.contains("[Link](https://example.com/relative)"))
        XCTAssertTrue(page.markdown.contains("```swift\nlet x = 1\n```"))
        XCTAssertFalse(page.markdown.contains("Navigation"))
        XCTAssertFalse(page.markdown.contains("bad()"))
        XCTAssertEqual(HTMLText.plainText("<p>Hello <b>world</b></p>"), "Hello world")
    }

    func testModelScopeSearchParsesModelMetadata() throws {
        let json = """
            {"Data":{"Model":{"Models":[{"Path":"org","Name":"model","Tags":["mlx"],"Libraries":[],"Downloads":12,
            "LastUpdatedTime":1700000000,"StorageSize":4096,"BaseModel":["base/model"],"ModelType":["text"]}]}}}
            """
        let models = try ModelScopeClient.parseSearch(Data(json.utf8))
        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models[0].id, "org/model")
        XCTAssertEqual(models[0].displayName, "model")
        XCTAssertTrue(models[0].isMLX)
        XCTAssertEqual(models[0].downloads, 12)
        XCTAssertEqual(models[0].storageSize, 4096)
        XCTAssertEqual(models[0].baseModel, "base/model")
        XCTAssertEqual(models[0].lastUpdated, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertThrowsError(try ModelScopeClient.parseSearch(Data("{}".utf8)))
    }

    func testModelScopeFilesKeepOnlyBlobsAndNormalizeHashes() {
        let json = """
            {"Data":{"Files":[{"Type":"blob","Path":"config.json","Size":12,"Sha256":""},
            {"Type":"tree","Path":"folder","Size":0},{"Type":"blob","Path":"model.safetensors","Size":42,"Sha256":"abc"}]}}
            """
        let files = ModelScopeClient.parseFiles(Data(json.utf8))
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files[0], RepoFile(path: "config.json", size: 12, sha256: nil))
        XCTAssertEqual(files[1], RepoFile(path: "model.safetensors", size: 42, sha256: "abc"))
    }

    func testMathExtractionHandlesInlineDisplayAndProtectedCode() {
        let source = "Inline $x+1$ and $$y^2$$ with `$code$`\n```text\n$fenced$\n```"
        let extracted = MathText.extract(source)
        XCTAssertEqual(extracted.formulas, [Formula(latex: "x+1", display: false), Formula(latex: "y^2", display: true)])
        XCTAssertTrue(extracted.source.contains("`$code$`"))
        XCTAssertTrue(extracted.source.contains("$fenced$"))
        XCTAssertFalse(extracted.source.contains("$x+1$"))
        XCTAssertEqual(extracted.source.filter { $0 == MathText.tokenStart }.count, 2)
    }

    func testMathUnicodeRendersSymbolsScriptsAndFractions() {
        XCTAssertEqual(MathText.unicode("x^2 + y_1"), "x² + y₁")
        XCTAssertEqual(MathText.unicode(#"\alpha \times \infty"#), "α × ∞")
        XCTAssertEqual(MathText.unicode(#"\frac{a+b}{2}"#), "(a+b)/2")
        XCTAssertEqual(MathText.unicode(#"\sqrt{x}"#), "√x")
    }

    func testCodeHighlighterPreservesSourceAndMarksTokens() {
        let source = "let value = 42 // comment"
        let highlighted = CodeHighlighter.highlight(source, language: "swift")
        XCTAssertEqual(String(highlighted.characters), source)
        XCTAssertGreaterThan(highlighted.runs.count, 1)
        let pieces = highlighted.runs.map { String(highlighted[$0.range].characters) }
        XCTAssertTrue(pieces.contains("let"))
        XCTAssertTrue(pieces.contains("42"))
        XCTAssertTrue(pieces.contains("// comment"))
        let multiline = "/* comment */ \"text\""
        XCTAssertEqual(String(CodeHighlighter.highlight(multiline, language: "javascript").characters), multiline)
    }

    func testDiffHighlighterColorsChangedLinesAndPreservesHeaders() throws {
        let source = "--- a/file.swift\n+++ b/file.swift\n-let old = 1\n+let new = 2\n let unchanged = 3\n"
        let highlighted = CodeHighlighter.highlight(source, language: "diff")
        XCTAssertEqual(String(highlighted.characters), source)
        func color(of line: String) throws -> NSColor? {
            let run = try XCTUnwrap(highlighted.runs.first { String(highlighted[$0.range].characters).contains(line) })
            return run.foregroundColor.map(NSColor.init)
        }
        XCTAssertEqual(try color(of: "-let old = 1\n"), .systemRed)
        XCTAssertEqual(try color(of: "+let new = 2\n"), .systemGreen)
        XCTAssertNil(try color(of: "--- a/file.swift\n"))
        XCTAssertNil(try color(of: "+++ b/file.swift\n"))
        XCTAssertNil(try color(of: " let unchanged = 3\n"))
    }

    func testWeatherPlaceParserReadsCoordinatesAndMetadata() throws {
        let json = #"{"results":[{"name":"Moscow","admin1":"Moscow","country":"Russia","latitude":55.75,"longitude":37.61,"timezone":"Europe/Moscow"}]}"#
        let place = try XCTUnwrap(WeatherToolProvider.parsePlace(Data(json.utf8)))
        XCTAssertEqual(place.name, "Moscow")
        XCTAssertEqual(place.region, "Moscow")
        XCTAssertEqual(place.country, "Russia")
        XCTAssertEqual(place.latitude, 55.75)
        XCTAssertEqual(place.longitude, 37.61)
        XCTAssertEqual(place.timeZone, "Europe/Moscow")
        XCTAssertNil(try WeatherToolProvider.parsePlace(Data(#"{"results":[]}"#.utf8)))
    }

    @MainActor
    func testTranscriptMapsAttachToolMapsToFollowingAnswer() {
        let chatID = UUID()
        let map = TranscriptMap(kind: .places, points: [.init(lat: 1, lon: 2)])
        let user = Message(chatID: chatID, role: .user, text: "Question")
        let tool = Message(chatID: chatID, role: .tool, text: ToolMapNote.append(map, to: "Place"))
        let answer = Message(chatID: chatID, role: .assistant, text: "Answer")
        let ignoredTool = Message(chatID: chatID, role: .tool, text: ToolMapNote.append(map, to: "Old"))
        let emptyToolCallAnswer = Message(
            chatID: chatID, role: .assistant, text: "", toolCalls: [ToolCall(id: "1", name: "tool", argumentsJSON: "{}")])
        let mapped = TranscriptMaps.byAnswer([ignoredTool, emptyToolCallAnswer, user, tool, answer])
        XCTAssertEqual(mapped, [answer.id: [map]])
    }
}

//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class ToolAndMapTests: XCTestCase {
    func testToolArgumentsHandleMalformedAndTypedValues() {
        let args = ToolArguments(#"{"string":"value","int":4,"double":"2.5","bool":true,"strings":["a","b"]}"#)
        XCTAssertEqual(args.string("string"), "value")
        XCTAssertEqual(args.int("int"), 4)
        XCTAssertEqual(args.double("double"), 2.5)
        XCTAssertEqual(args.bool("bool"), true)
        XCTAssertEqual(args.strings("strings"), ["a", "b"])
        XCTAssertNil(ToolArguments("bad").string("string"))
    }

    func testStringClippingOnlyAffectsLongValues() {
        XCTAssertEqual("short".clipped(to: 10), "short")
        XCTAssertEqual("123456789".clipped(to: 4), "1234\n…[truncated]")
    }

    func testApprovalRecordBackwardCompatibilityAndRoundTrip() throws {
        let legacy = #"{"request":{"id":"00000000-0000-0000-0000-000000000001","chatID":"00000000-0000-0000-0000-000000000002","title":"Title","detail":"Detail","isDiff":false},"allowed":true,"decidedAt":0}"#
        let decoded = try JSONDecoder().decode(ToolApprovalRecord.self, from: Data(legacy.utf8))
        XCTAssertFalse(decoded.automatic)
        XCTAssertEqual(decoded.request.category, .other)
        let message = try XCTUnwrap(ToolApprovalRecord.message(for: decoded))
        XCTAssertTrue(ToolApprovalRecord.isApproval(message))
        XCTAssertEqual(ToolApprovalRecord.record(from: message)?.request.id, decoded.request.id)
    }

    func testMapNoteRoundTripAndStripping() {
        let map = TranscriptMap(kind: .places, points: [.init(lat: 55.75, lon: 37.61, name: "Moscow")])
        let text = ToolMapNote.append(map, to: "Result")
        XCTAssertEqual(ToolMapNote.map(in: text), map)
        XCTAssertEqual(ToolMapNote.strip(text), "Result")
        XCTAssertNil(ToolMapNote.map(in: "broken <mac-olama-map>json</mac-olama-map>"))
    }

    func testMapURLsUseCorrectCoordinateOrderAndTravelMode() throws {
        let route = TranscriptMap(
            kind: .route, mode: "walking",
            points: [.init(lat: 55.75, lon: 37.61), .init(lat: 59.93, lon: 30.33)])
        let routeComponents = URLComponents(url: try XCTUnwrap(route.yandexURL), resolvingAgainstBaseURL: false)
        let routeItems = try XCTUnwrap(routeComponents?.queryItems)
        XCTAssertEqual(routeItems.first(where: { $0.name == "rtext" })?.value, "55.75,37.61~59.93,30.33")
        XCTAssertEqual(routeItems.first(where: { $0.name == "rtt" })?.value, "pd")

        let place = TranscriptMap(kind: .places, points: [.init(lat: 55.75, lon: 37.61)])
        let placeComponents = URLComponents(url: try XCTUnwrap(place.yandexURL), resolvingAgainstBaseURL: false)
        let placeItems = try XCTUnwrap(placeComponents?.queryItems)
        XCTAssertEqual(placeItems.first(where: { $0.name == "pt" })?.value, "37.61,55.75")
        XCTAssertEqual(placeItems.first(where: { $0.name == "z" })?.value, "15")
    }

    func testJavaScriptEvaluationReturnsResultsLogsAndErrors() async throws {
        let provider = JavaScriptToolProvider()
        let calculation = try await provider.execute(ToolCall(id: "1", name: "run_javascript", argumentsJSON: #"{"code":"console.log('working'); 6 * 7"}"#))
        XCTAssertEqual(calculation, "working\nResult: 42")
        let failure = try await provider.execute(ToolCall(id: "2", name: "run_javascript", argumentsJSON: #"{"code":"missing()"}"#))
        XCTAssertTrue(failure.contains("error:"))
        let missing = try await provider.execute(ToolCall(id: "3", name: "run_javascript", argumentsJSON: "{}"))
        XCTAssertEqual(missing, "error: missing code")
    }

    func testCompositeProviderRoutesByToolName() async throws {
        let provider = CompositeToolProvider([JavaScriptToolProvider()])
        XCTAssertEqual(provider.specs.map(\.name), ["run_javascript"])
        let result = try await provider.execute(ToolCall(id: "1", name: "run_javascript", argumentsJSON: #"{"code":"2+2"}"#))
        XCTAssertEqual(result, "Result: 4")
        do {
            _ = try await provider.execute(ToolCall(id: "2", name: "unknown", argumentsJSON: "{}"))
            XCTFail("Expected unknownTool")
        } catch {
            XCTAssertEqual(error as? ConversationError, .unknownTool("unknown"))
        }
    }
}

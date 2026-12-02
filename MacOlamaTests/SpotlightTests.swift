//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class SpotlightTests: XCTestCase {
    func testCalculatorAndPercentIntents() {
        guard case .calculation(let expression, let value)? = SpotlightInterpreter.interpret("2 + 2 * 3", features: .init()) else {
            return XCTFail("Expected calculation")
        }
        XCTAssertEqual(expression, "2 + 2 * 3")
        XCTAssertEqual(Double(value), 8)
        guard case .calculation(_, let percent)? = SpotlightInterpreter.interpret("15% of 200", features: .init()) else {
            return XCTFail("Expected percentage")
        }
        XCTAssertEqual(Double(percent), 30)
    }

    func testUnitConversionAndCurrencyIntents() {
        guard case .unitConversion(let amount, _, let to, let value)? = SpotlightInterpreter.interpret("10 km in miles", features: .init()) else {
            return XCTFail("Expected unit conversion")
        }
        XCTAssertEqual(amount, 10)
        XCTAssertFalse(to.isEmpty)
        XCTAssertEqual(value, 6.213711922373339, accuracy: 0.0001)
        guard case .conversion(let currencyAmount, let from, let target)? = SpotlightInterpreter.interpret("100usd in eur", features: .init()) else {
            return XCTFail("Expected currency conversion")
        }
        XCTAssertEqual(currencyAmount, 100)
        XCTAssertEqual(from, "USD")
        XCTAssertEqual(target, "EUR")
    }

    func testApplicationAndActionIntents() {
        XCTAssertEqual(SpotlightInterpreter.applicationQuery("Safari"), "Safari")
        XCTAssertNil(SpotlightInterpreter.applicationQuery("what is Safari"))
        guard case .copyText(let text)? = SpotlightInterpreter.interpret("copy hello", features: .init()) else {
            return XCTFail("Expected copy action")
        }
        XCTAssertEqual(text, "hello")
        guard case .systemCommand(let command)? = SpotlightInterpreter.interpret("volume 25", features: .init()) else {
            return XCTFail("Expected system command")
        }
        XCTAssertEqual(command, "volume:25")
    }

    func testDisabledFeaturesDoNotProduceTheirIntents() {
        var features = SpotlightInterpreter.Features()
        features.calculator = false
        features.applications = false
        features.actions = false
        XCTAssertNil(SpotlightInterpreter.interpret("2+2", features: features))
        XCTAssertNil(SpotlightInterpreter.interpret("copy hello", features: features))
    }

    func testMathGrammarRejectsCodeAndIncompleteExpressions() {
        XCTAssertNil(SpotlightInterpreter.mathExpression("2+"))
        XCTAssertNil(SpotlightInterpreter.mathExpression("(2+2"))
        XCTAssertNil(SpotlightInterpreter.mathExpression("globalThis.process"))
        XCTAssertEqual(SpotlightInterpreter.mathExpression("2^3"), "2**3")
    }
}

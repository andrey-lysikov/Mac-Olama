//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Synchronization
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
        assertUnitConversion("10 km in miles", amount: 10, symbol: UnitLength.miles.symbol, value: 6.213711922373339)
        guard case .conversion(let currencyAmount, let from, let target)? = SpotlightInterpreter.interpret("100usd in eur", features: .init()) else {
            return XCTFail("Expected currency conversion")
        }
        XCTAssertEqual(currencyAmount, 100)
        XCTAssertEqual(from, "USD")
        XCTAssertEqual(target, "EUR")
    }

    func testMassAndDurationConversionsInBothDirections() {
        assertUnitConversion("2,5 кг в граммы", amount: 2.5, symbol: "g", value: 2_500)
        assertUnitConversion("1500 g in kg", amount: 1_500, symbol: "kg", value: 1.5)
        assertUnitConversion("2 секунды в миллисекунды", amount: 2, symbol: "ms", value: 2_000)
        assertUnitConversion("2500 ms in s", amount: 2_500, symbol: "s", value: 2.5)
        assertUnitConversion("90 min in hours", amount: 90, symbol: UnitDuration.hours.symbol, value: 1.5)
        assertUnitConversion("2 days in hours", amount: 2, symbol: UnitDuration.hours.symbol, value: 48)
    }

    func testAdditionalConversionsDefaultsAndValidation() {
        assertUnitConversion("5 miles in km", amount: 5, symbol: "km", value: 8.04672)
        assertUnitConversion("1 g in kg", amount: 1, symbol: "kg", value: 0.001)
        assertUnitConversion("2 с", amount: 2, symbol: "ms", value: 2_000)
        assertUnitConversion("2500 мс", amount: 2_500, symbol: "s", value: 2.5)
        assertUnitConversion("-40 c in f", amount: -40, symbol: "°F", value: -40)
        assertUnitConversion("1 bar in kpa", amount: 1, symbol: "kPa", value: 100)
        assertUnitConversion("1 kwh in kj", amount: 1, symbol: "kJ", value: 3_600)
        assertUnitConversion("1 hp in kw", amount: 1, symbol: "kW", value: 0.7457)
        XCTAssertNil(SpotlightInterpreter.interpret("1 kg in km", features: .init()))
        XCTAssertNil(SpotlightInterpreter.interpret("1 second in kg", features: .init()))
    }

    private func assertUnitConversion(
        _ input: String, amount: Double, symbol: String, value: Double,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let intent = SpotlightInterpreter.interpret(input, features: .init())
        guard case .unitConversion(let actualAmount, _, let actualSymbol, let actualValue)? = intent else {
            return XCTFail("Expected unit conversion for \(input), got \(String(describing: intent))", file: file, line: line)
        }
        XCTAssertEqual(actualAmount, amount, accuracy: 0.000000001, file: file, line: line)
        XCTAssertEqual(actualSymbol, symbol, file: file, line: line)
        XCTAssertEqual(actualValue, value, accuracy: 0.000000001, file: file, line: line)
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
        features.converters = false
        XCTAssertNil(SpotlightInterpreter.interpret("2+2", features: features))
        XCTAssertNil(SpotlightInterpreter.interpret("copy hello", features: features))
        XCTAssertNil(SpotlightInterpreter.interpret("1 kg in g", features: features))
    }

    func testMathGrammarRejectsCodeAndIncompleteExpressions() {
        XCTAssertNil(SpotlightInterpreter.mathExpression("2+"))
        XCTAssertNil(SpotlightInterpreter.mathExpression("(2+2"))
        XCTAssertNil(SpotlightInterpreter.mathExpression("globalThis.process"))
        XCTAssertEqual(SpotlightInterpreter.mathExpression("2^3"), "2**3")
    }

    func testShellParserKeepsQuotedArgumentsAndDetectsShellSyntax() {
        let direct = SpotlightShellParser.parse(#"nslookup "ya.ru" 'other host'"#)
        XCTAssertEqual(direct?.tokens, ["nslookup", "ya.ru", "other host"])
        XCTAssertEqual(direct?.requiresShell, false)

        let pipeline = SpotlightShellParser.parse(#"printf 'a|b' | cat"#)
        XCTAssertEqual(pipeline?.tokens, ["printf", "a|b", "|", "cat"])
        XCTAssertEqual(pipeline?.requiresShell, true)
        XCTAssertEqual(SpotlightShellParser.parse(#"printenv '$HOME'"#)?.requiresShell, false)
        XCTAssertEqual(SpotlightShellParser.parse("printenv $HOME")?.requiresShell, true)
        XCTAssertNil(SpotlightShellParser.parse("printf 'unfinished"))
    }

    func testCommandPolicyUsesArgumentsAndAliases() {
        XCTAssertEqual(SpotlightCommandPolicy.mode(name: "nslookup", arguments: ["ya.ru"], alias: nil), .inline)
        XCTAssertEqual(SpotlightCommandPolicy.mode(name: "nslookup", arguments: [], alias: nil), .terminal)
        XCTAssertEqual(SpotlightCommandPolicy.mode(name: "python3", arguments: ["script.py"], alias: nil), .inline)
        XCTAssertEqual(SpotlightCommandPolicy.mode(name: "python3", arguments: [], alias: nil), .terminal)
        XCTAssertEqual(SpotlightCommandPolicy.mode(name: "ssh", arguments: ["root@host"], alias: nil), .terminal)
        XCTAssertEqual(SpotlightCommandPolicy.mode(name: "ll", arguments: [], alias: "ls -l"), .inline)
        XCTAssertEqual(SpotlightCommandPolicy.mode(name: "unknown-cli", arguments: [], alias: nil), .terminal)
    }

    func testCommandOutputSanitizerHandlesANSIAndCarriageReturns() {
        var ansi = SpotlightOutputSanitizer()
        XCTAssertEqual(ansi.append("\u{1B}[31mred\u{1B}[0m"), "red")
        var progress = SpotlightOutputSanitizer()
        XCTAssertEqual(progress.append("10%\r"), "10%")
        XCTAssertEqual(progress.append("20%\rdone\n"), "done\n")
        var plain = SpotlightOutputSanitizer()
        XCTAssertEqual(plain.append("plain\ntext\n"), "plain\ntext\n")
        var splitEscape = SpotlightOutputSanitizer()
        XCTAssertEqual(splitEscape.append("\u{1B}["), "")
        XCTAssertEqual(splitEscape.append("32mgreen"), "green")
    }

    func testCommandProcessStreamsOutputAndAcceptsInput() async throws {
        let finished = expectation(description: "process finished")
        let output = Mutex("")
        let status = Mutex(Int32?.none)
        let process = SpotlightCommandProcess(
            binary: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", #"IFS= read -r line; printf 'reply:%s\n' "$line""#],
            environment: ProcessInfo.processInfo.environment,
            directory: FileManager.default.temporaryDirectory)
        defer { process.terminate() }
        try process.start(
            onOutput: { chunk in output.withLock { $0.append(chunk) } },
            onFinish: { code in
                status.withLock { $0 = code }
                finished.fulfill()
            })
        process.send("hello\n")
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(output.withLock { $0 }, "reply:hello\n")
        XCTAssertEqual(status.withLock { $0 }, 0)
    }
}

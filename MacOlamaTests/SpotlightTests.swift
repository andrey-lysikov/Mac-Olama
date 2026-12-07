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

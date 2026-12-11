//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import XCTest
@testable import MacOlama

final class MacOlamaTests: XCTestCase {
    func testProjectLoads() {
        XCTAssertEqual(ModelDescriptor.directoryName(forRepo: "org/model"), "org--model")
    }

    @MainActor
    func testQuickPanelShortcutsUsePhysicalKeysInAnotherLayout() throws {
        let panel = QuickPanel()
        var clearCount = 0
        var sentCount = 0
        panel.onClear = { clearCount += 1; return true }
        panel.onSendFirstQueued = { sentCount += 1; return true }

        let clear = try XCTUnwrap(Self.keyEvent(keyCode: 40, modifiers: .command, characters: "л"))
        let send = try XCTUnwrap(Self.keyEvent(keyCode: 1, modifiers: .control, characters: "ы"))
        XCTAssertTrue(panel.performKeyEquivalent(with: clear))
        XCTAssertTrue(panel.performKeyEquivalent(with: send))
        XCTAssertEqual(clearCount, 1)
        XCTAssertEqual(sentCount, 1)
    }

    @MainActor
    func testQuickPanelShortcutsKeepTheirModifierAndDisabledState() throws {
        let panel = QuickPanel()
        panel.onClear = { false }
        panel.onSendFirstQueued = { false }
        let wrongModifier = try XCTUnwrap(Self.keyEvent(keyCode: 40, modifiers: [.command, .option], characters: "л"))
        let disabledClear = try XCTUnwrap(Self.keyEvent(keyCode: 40, modifiers: .command, characters: "л"))
        let emptyQueue = try XCTUnwrap(Self.keyEvent(keyCode: 1, modifiers: .control, characters: "ы"))
        XCTAssertFalse(panel.performKeyEquivalent(with: wrongModifier))
        XCTAssertFalse(panel.performKeyEquivalent(with: disabledClear))
        XCTAssertFalse(panel.performKeyEquivalent(with: emptyQueue))
    }

    private static func keyEvent(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
    }
}

//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class SettingsTests: XCTestCase {
    @MainActor
    func testSettingsRoundTripAndFallbacks() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.register(defaults: SettingsDefaults.registration)
        let settings = AppSettings(defaults: defaults)
        let chatID = UUID()
        settings.activeChatID = chatID
        settings.activeModelID = "model"
        settings.modelContextTokens = ["model": 4096]
        settings.modelTemperatures = ["model": 0.25]
        settings.allowedFolders = ["/tmp"]
        XCTAssertEqual(settings.activeChatID, chatID)
        XCTAssertEqual(settings.activeModelID, "model")
        XCTAssertEqual(settings.modelContextTokens, ["model": 4096])
        XCTAssertEqual(settings.modelTemperatures, ["model": 0.25])
        XCTAssertEqual(settings.apiBindHost, "127.0.0.1")
        XCTAssertEqual(settings.toolIterations, 50)
    }

    @MainActor
    func testFontSizeAndPermissionPolicies() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.chatFontSize = 100
        XCTAssertEqual(settings.chatFontSize, 24)
        settings.chatFontSize = 1
        XCTAssertEqual(settings.chatFontSize, 9)

        XCTAssertFalse(PermissionMode.ask.allowsAutomatically(.fileEdit))
        XCTAssertTrue(PermissionMode.acceptEdits.allowsAutomatically(.fileEdit))
        XCTAssertTrue(PermissionMode.acceptEdits.allowsAutomatically(.command))
        XCTAssertFalse(PermissionMode.acceptEdits.allowsAutomatically(.fileDelete))
        XCTAssertTrue(PermissionMode.bypass.allowsAutomatically(.fileDelete))
    }

    @MainActor
    func testPerChatSettingsAreIndependentAndSorted() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let first = UUID(), second = UUID()
        settings.setPermissionMode(.bypass, for: first)
        XCTAssertEqual(settings.permissionMode(for: first), .bypass)
        XCTAssertEqual(settings.permissionMode(for: second), .ask)
        settings.setCompactionPromptDisabled(true, for: second)
        settings.setCompactionPromptDisabled(true, for: first)
        XCTAssertTrue(settings.compactionPromptDisabled(for: second))
        XCTAssertEqual(settings.compactionPromptOptOuts, Set(settings.compactionPromptOptOuts).sorted())
        settings.setCompactionPromptDisabled(false, for: second)
        XCTAssertFalse(settings.compactionPromptDisabled(for: second))
    }

    func testAppPathsCreateEveryRequiredDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        try paths.createAll()
        for directory in [paths.models, paths.downloads, paths.database, paths.attachments, paths.logs, paths.icons, paths.coding] {
            var isDirectory: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory))
            XCTAssertTrue(isDirectory.boolValue)
        }
    }

    @MainActor
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "MacOlamaTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }
}

//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import Carbon
import XCTest

@MainActor
class MacOlamaUITestCase: XCTestCase {
    var app: XCUIApplication!
    private var testRoot: URL!
    private var defaultsSuite: String!
    private var clipboard: [[NSPasteboard.PasteboardType: Data]] = []
    private var previousKeyboardInputSource: TISInputSource?

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        let currentInputSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        previousKeyboardInputSource = currentInputSource
        if let currentInputSource,
            let english = TISCopyInputSourceForLanguage("en" as CFString)?.takeRetainedValue(),
            inputSourceID(currentInputSource) != inputSourceID(english)
        {
            TISSelectInputSource(english)
        }
        testRoot = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("MacOlamaUITests-\(UUID().uuidString)", isDirectory: true)
        defaultsSuite = "ru.lysnet.macolama.UITests.\(UUID().uuidString)"
        clipboard = NSPasteboard.general.pasteboardItems?.map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        } ?? []
    }

    override func tearDown() async throws {
        app?.terminate()
        app = nil
        if let testRoot { try? FileManager.default.removeItem(at: testRoot) }
        testRoot = nil
        if let defaultsSuite {
            UserDefaults(suiteName: defaultsSuite)?.removePersistentDomain(forName: defaultsSuite)
        }
        defaultsSuite = nil
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let items = clipboard.map { values -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in values { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
        clipboard = []
        if let previousKeyboardInputSource { TISSelectInputSource(previousKeyboardInputSource) }
        previousKeyboardInputSource = nil
        try await super.tearDown()
    }

    private func inputSourceID(_ source: TISInputSource) -> String? {
        guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    @discardableResult
    func launch(
        panel: Bool = false, emptyModels: Bool = false, multipleModels: Bool = false, visionModel: Bool = false
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US_POSIX"]
        if panel { app.launchArguments.append("--ui-testing-panel") }
        if emptyModels { app.launchArguments.append("--ui-testing-empty-models") }
        if multipleModels { app.launchArguments.append("--ui-testing-multiple-models") }
        if visionModel { app.launchArguments.append("--ui-testing-vision-model") }
        app.launchEnvironment = [
            "MAC_OLAMA_UI_TEST_ROOT": testRoot.path,
            "MAC_OLAMA_UI_TEST_DEFAULTS_SUITE": defaultsSuite,
        ]
        app.launch()
        self.app = app
        let window = panel ? app.dialogs["quickPanel"] : app.windows["chats"]
        require(window, "Application window did not open", timeout: 30)
        return app
    }

    func beginSending(_ question: String) {
        let composer = app.textViews["chat.composer"]
        require(composer, "Composer is missing")
        composer.click()
        composer.typeText(question)
        composer.typeText("\n")
    }

    func waitForAnswer(_ question: String) {
        require(app.staticTexts["Test answer: \(question)"], "Answer did not appear", timeout: 20)
        requireEnabled(app.menuButtons["chat.modelPicker"], "Model picker stayed disabled after the answer")
    }

    func send(_ question: String) {
        beginSending(question)
        waitForAnswer(question)
    }

    func require(_ element: XCUIElement, _ message: String, timeout: TimeInterval = 10) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(message)\n\(app?.debugDescription ?? "")")
    }

    func requireDisappearance(_ element: XCUIElement, _ message: String, timeout: TimeInterval = 10) {
        XCTAssertTrue(element.waitForNonExistence(timeout: timeout), message)
    }

    func requireEnabled(_ element: XCUIElement, _ message: String, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.isEnabled { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail(message)
    }

    func waitForValue(_ expected: String, element: XCUIElement, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.value as? String == expected { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("Expected value \(expected), got \(String(describing: element.value))")
    }

    var chatList: XCUIElement {
        app.descendants(matching: .any)["chat.list"]
    }

    func chatRow(_ title: String) -> XCUIElement {
        chatList.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    func stopChat(_ title: String) {
        chatRow(title).rightClick()
        let stop = app.menuItems["Stop"]
        require(stop, "Stop action is missing")
        stop.click()
        requireEnabled(app.menuButtons["chat.modelPicker"], "Generation did not stop")
    }

    func chooseModel(_ name: String) {
        let picker = app.menuButtons["chat.modelPicker"]
        require(picker, "Model picker is missing")
        requireEnabled(picker, "Model picker is disabled")
        picker.click()
        let item = app.menuItems[name]
        require(item, "Model menu item \(name) is missing")
        item.click()
        XCTAssertEqual(picker.title, name)
    }

    func requireText(containing text: String) {
        let element = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
        require(element, "Missing text containing \(text)")
    }
}

@MainActor
final class ChatWindowUITests: MacOlamaUITestCase {
    func testSendMessageCreatesChatAndDisplaysAnswer() {
        launch()
        send("Hello from the window")
        require(app.staticTexts["Hello from the window"].firstMatch, "Question is missing")
        require(chatRow("Hello from the window"), "Chat was not added to the list")
        app.buttons["chat.new"].click()
        requireDisappearance(app.staticTexts["Test answer: Hello from the window"], "New chat did not open")
        XCTAssertEqual(app.textViews["chat.composer"].value as? String, "")
    }

    func testChatListSearchSelectionAndDeletion() {
        launch()
        send("Alpha unique chat")
        app.buttons["chat.new"].click()
        send("Beta unique chat")

        let search = app.searchFields.firstMatch
        require(search, "Chat search is missing")
        search.click()
        search.typeText("Alpha")
        require(chatRow("Alpha unique chat"), "Matching chat was not filtered in")
        requireDisappearance(chatRow("Beta unique chat"), "Non-matching chat stayed in the list")

        chatRow("Alpha unique chat").click()
        require(app.staticTexts["Test answer: Alpha unique chat"], "Selecting a chat did not load its transcript")
        search.click()
        search.typeKey("a", modifierFlags: .command)
        search.typeKey(.delete, modifierFlags: [])
        require(chatRow("Beta unique chat"), "Clearing search did not restore the list")

        chatRow("Alpha unique chat").rightClick()
        require(app.menuItems["Delete"], "Chat context menu is missing")
        app.menuItems["Delete"].click()
        requireDisappearance(chatRow("Alpha unique chat"), "Chat was not deleted")
        require(chatRow("Beta unique chat"), "Deleting one chat removed another")
    }

    func testChatListSearchFindsAnswerContent() {
        launch()
        send("Shown title")
        let search = app.searchFields.firstMatch
        require(search, "Chat search is missing")
        search.click()
        search.typeText("Test answer")
        require(chatRow("Shown title"), "Search did not find a chat by its answer text")
        search.click()
        search.typeKey("a", modifierFlags: .command)
        search.typeText("no matching content")
        requireDisappearance(chatRow("Shown title"), "Chat without a match stayed visible")
    }

    func testDraftsRemainAttachedToTheirChats() {
        launch()
        send("Alpha draft chat")
        app.buttons["chat.new"].click()
        send("Beta draft chat")
        let composer = app.textViews["chat.composer"]
        composer.click()
        composer.typeText("Unsaved beta draft")

        chatRow("Alpha draft chat").click()
        require(app.staticTexts["Test answer: Alpha draft chat"], "Alpha chat did not open")
        composer.click()
        composer.typeText("Unsaved alpha draft")
        chatRow("Beta draft chat").click()
        require(app.staticTexts["Test answer: Beta draft chat"], "Beta chat did not open")
        XCTAssertEqual(composer.value as? String, "Unsaved beta draft")
        chatRow("Alpha draft chat").click()
        require(app.staticTexts["Test answer: Alpha draft chat"], "Alpha chat did not reopen")
        XCTAssertEqual(composer.value as? String, "Unsaved alpha draft")
    }

    func testModelSwitchIsKeptPerChat() {
        launch(multipleModels: true)
        chooseModel("second-model")
        send("Window model switch")
        app.buttons["chat.new"].click()
        chooseModel("test-model")
        send("First model chat")

        chatRow("Window model switch").click()
        require(app.staticTexts["Test answer: Window model switch"], "Second model chat did not open")
        XCTAssertEqual(app.menuButtons["chat.modelPicker"].title, "second-model")
        chatRow("First model chat").click()
        require(app.staticTexts["Test answer: First model chat"], "First model chat did not open")
        XCTAssertEqual(app.menuButtons["chat.modelPicker"].title, "test-model")
    }
}

@MainActor
final class GenerationControlUITests: MacOlamaUITestCase {
    func testStopKeepsPartialAnswer() {
        launch()
        beginSending("Slow answer")
        require(app.staticTexts["Partial answer"], "Partial answer did not start", timeout: 20)
        stopChat("Slow answer")
        require(app.staticTexts["Partial answer"], "Stopped answer was not kept")
    }

    func testQueuedQuestionCanBeRemoved() {
        launch()
        beginSending("Slow answer")
        require(app.staticTexts["Partial answer"], "Partial answer did not start", timeout: 20)
        beginSending("Discard queued")
        let queued = app.staticTexts["Discard queued"]
        require(queued, "Question was not queued")
        app.buttons["queue.remove"].click()
        requireDisappearance(queued, "Queued question was not removed")
        stopChat("Slow answer")
        XCTAssertFalse(app.staticTexts["Test answer: Discard queued"].exists)
    }

    func testQueuedQuestionCanBeSentNow() {
        launch()
        beginSending("Slow answer")
        require(app.staticTexts["Partial answer"], "Partial answer did not start", timeout: 20)
        beginSending("Second answer")
        require(app.staticTexts["Second answer"], "Question was not queued")
        app.buttons["queue.sendNow"].click()
        waitForAnswer("Second answer")
        require(app.staticTexts["Partial answer"], "Interrupted answer was not kept")
    }
}

@MainActor
final class ApprovalUITests: MacOlamaUITestCase {
    func testAllowProtectedModelAction() {
        launch()
        beginSending("Needs permission")
        require(app.buttons["approval.allow"], "Approval request is missing", timeout: 20)
        app.buttons["approval.allow"].click()
        waitForAnswer("Needs permission")
        requireText(containing: "Allowed")
    }

    func testDenyProtectedModelAction() {
        launch()
        beginSending("Needs permission")
        require(app.buttons["approval.deny"], "Approval request is missing", timeout: 20)
        app.buttons["approval.deny"].click()
        waitForAnswer("Needs permission")
        requireText(containing: "Denied")
    }

    func testBindChatToCodingProject() {
        launch()
        beginSending("Bind coding project")
        require(app.buttons["approval.allow"], "Project access request is missing", timeout: 20)
        app.buttons["approval.allow"].click()
        waitForAnswer("Bind coding project")
        let row = chatList.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "CodingProject:")).firstMatch
        require(row, "Chat was not associated with the coding project")
    }
}

@MainActor
final class PopoverUITests: MacOlamaUITestCase {
    func testContextDetailsAndPermissionMenu() {
        launch()
        send("Context tips")
        let control = app.buttons["chat.contextControl"]
        require(control, "Context control is missing")
        XCTAssertTrue(control.label.contains("test-model"))
        control.click()
        let automatic = app.menuItems["Routine Automatically"]
        require(automatic, "Permission menu did not open")
        let compact = app.menuItems["Compact Chat"]
        require(compact, "Compact action is missing")
        XCTAssertTrue(compact.isEnabled)
        automatic.click()
        waitForValue("Routine Automatically", element: control)
    }

    func testDocumentPreviewPopoverOpensClosesAndRemovesAttachment() {
        launch()
        let text = "Popover body " + String(repeating: "Long pasted document content. ", count: 10)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let composer = app.textViews["chat.composer"]
        composer.click()
        composer.typeKey("v", modifierFlags: .command)

        let preview = app.buttons["document.preview"]
        require(preview, "Pasted document chip is missing")
        preview.click()
        let popover = app.descendants(matching: .any)["document.previewPopover"]
        require(popover, "Document preview popover did not open")
        requireText(containing: "Popover body")
        app.buttons["Close"].click()
        requireDisappearance(popover, "Document preview popover did not close")
        app.buttons["Remove"].click()
        requireDisappearance(preview, "Document attachment was not removed")
    }

    func testCompactChatAndContinueConversation() {
        launch()
        send("Compact me")
        let control = app.buttons["chat.contextControl"]
        control.click()
        let compact = app.menuItems["Compact Chat"]
        require(compact, "Compact action is missing")
        compact.click()
        // "Compacting" is transient: on a fast machine compaction may already be over.
        waitForValue("Ask", element: control, timeout: 20)
        send("After compact")
        require(app.staticTexts["Compacted"], "Compaction divider is missing")
    }

    func testRegenerateDoesNotDuplicateQuestion() {
        launch()
        send("Repeat answer")
        let regenerate = app.buttons["chat.regenerate"]
        require(regenerate, "Regenerate action is missing")
        regenerate.click()
        require(app.buttons["chat.regenerate"], "Regeneration did not finish", timeout: 20)
        let questions = app.staticTexts.matching(
            NSPredicate(format: "identifier == %@ AND value == %@", "chat.userMessage", "Repeat answer")).count
        XCTAssertEqual(questions, 1)
    }

    func testImageAttachmentPreviewAndRemove() {
        launch(visionModel: true)
        let image = NSImage(size: NSSize(width: 32, height: 32))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 32, height: 32)).fill()
        image.unlockFocus()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        let composer = app.textViews["chat.composer"]
        composer.click()
        composer.typeKey("v", modifierFlags: .command)

        let remove = app.buttons["image.remove"]
        require(remove, "Pasted image attachment is missing")
        remove.hover()
        let preview = app.buttons["image.preview"]
        require(preview, "Image preview action is missing")
        preview.click()
        let popover = app.images["image.previewPopover"]
        require(popover, "Image preview popover did not open")
        popover.doubleClick()
        requireDisappearance(popover, "Image preview popover did not close")
        remove.click()
        requireDisappearance(remove, "Image attachment was not removed")
    }
}

@MainActor
final class ModelAndSettingsUITests: MacOlamaUITestCase {
    func testAddAndDeleteAPIModel() {
        launch(emptyModels: true)
        app.buttons["sidebar.apiModels"].click()
        let name = app.textFields["model.api.name"]
        let address = app.textFields["model.api.address"]
        require(name, "Model name field is missing")
        require(address, "Server address field is missing")
        name.click()
        name.typeText("UI-Remote")
        address.click()
        address.typeKey("a", modifierFlags: .command)
        address.typeText("http://localhost:9999")
        app.buttons["model.api.connect"].click()

        let delete = app.buttons["model.delete.remote--localhost_9999--UI-Remote"]
        require(delete, "Connected model did not appear", timeout: 20)
        require(app.staticTexts["UI-Remote"].firstMatch, "Connected model title is missing")
        delete.click()
        requireDisappearance(delete, "Model was not deleted")
        require(app.staticTexts["No API models yet. Connect one above by name or add a server by link."], "Empty model state is missing")
    }

    func testDeleteInstalledLocalModel() {
        launch()
        app.buttons["sidebar.models"].click()
        let delete = app.buttons["model.delete.test--Test-Model"]
        require(delete, "Installed local model is missing")
        delete.click()
        requireDisappearance(delete, "Local model was not deleted")
        require(
            app.staticTexts["No models yet. Click the empty search field to see recommended models, or search a hub."],
            "Local model library did not return to its empty state")
    }

    func testSettingsSwitchesAndThemeMenu() {
        launch()
        app.buttons["sidebar.settings"].click()
        require(app.staticTexts["General Settings"], "Settings did not open")
        let microphone = app.checkBoxes["Microphone button"]
        require(microphone, "Microphone setting is missing")
        XCTAssertEqual((microphone.value as? NSNumber)?.stringValue ?? microphone.value as? String, "0")
        microphone.click()
        XCTAssertEqual((microphone.value as? NSNumber)?.stringValue ?? microphone.value as? String, "1")
        microphone.click()
        XCTAssertEqual((microphone.value as? NSNumber)?.stringValue ?? microphone.value as? String, "0")

        let spotlight = app.checkBoxes["Spotlight mode"]
        require(spotlight, "Spotlight setting is missing")
        spotlight.click()
        XCTAssertEqual((spotlight.value as? NSNumber)?.stringValue ?? spotlight.value as? String, "0")
        app.buttons["Theme"].click()
        require(app.menuItems["Dark"], "Theme menu did not open")
        app.menuItems["Dark"].click()
        waitForValue("Dark", element: app.buttons["Theme"])
    }

    func testModelContextAndTemperatureMenus() {
        launch()
        app.buttons["sidebar.models"].click()
        let context = app.menuButtons["model.context"]
        require(context, "Context menu is missing")
        context.click()
        app.menuItems["4k"].click()
        XCTAssertEqual(context.title, "4k")
        let temperature = app.menuButtons["model.temperature"]
        require(temperature, "Temperature menu is missing")
        temperature.click()
        app.menuItems["0.2"].click()
        XCTAssertEqual(temperature.title, "0.2t")
    }
}

@MainActor
final class QuickPanelAndSpotlightUITests: MacOlamaUITestCase {
    func testQuickPanelSendsAnswerAndClosesWithEscape() {
        launch(panel: true)
        send("Hello from the panel")
        let composer = app.textViews["chat.composer"]
        composer.typeKey(.escape, modifierFlags: [])
        requireDisappearance(app.dialogs["quickPanel"], "Panel did not close with Escape")
    }

    func testSpotlightCalculatesAndCopiesResult() {
        launch(panel: true)
        let composer = app.textViews["chat.composer"]
        require(composer, "Panel composer is missing")
        composer.click()
        composer.typeText("2+2*3")
        require(app.staticTexts["8"], "Spotlight calculation is missing")
        require(app.descendants(matching: .any)["spotlight.result"], "Spotlight result card is missing")
        composer.typeText("\n")
        require(app.staticTexts["Copied"], "Spotlight result was not copied")
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "8")
    }

    func testPanelNewChatClearsTranscriptAndComposer() {
        launch(panel: true)
        send("Panel chat to clear")
        app.buttons["panel.new"].click()
        requireDisappearance(app.staticTexts["Test answer: Panel chat to clear"], "Panel transcript was not cleared")
        XCTAssertEqual(app.textViews["chat.composer"].value as? String, "")
        require(app.dialogs["quickPanel"], "Creating a chat closed the panel")
    }

    func testSpotlightConversionCanBeDismissedWithoutClosingPanel() {
        launch(panel: true)
        let composer = app.textViews["chat.composer"]
        require(composer, "Panel composer is missing")
        composer.click()
        composer.typeText("10 km in miles")
        require(app.staticTexts["10.00 km"], "Spotlight conversion amount is missing")
        let result = app.descendants(matching: .any)["spotlight.result"]
        require(result, "Spotlight conversion card is missing")
        composer.typeKey(.escape, modifierFlags: [])
        requireDisappearance(result, "Spotlight result did not dismiss")
        require(app.dialogs["quickPanel"], "Dismissing Spotlight closed the panel")
        composer.typeKey("a", modifierFlags: .command)
        composer.typeText("2+2")
        require(app.staticTexts["4"], "Spotlight did not resume after a dismissed result")
    }

    func testPanelModelSwitch() {
        launch(panel: true, multipleModels: true)
        chooseModel("second-model")
        send("Panel model switch")
        chooseModel("test-model")
        require(app.staticTexts["Test answer: Panel model switch"], "Panel answer disappeared after switching model")
    }
}

@MainActor
final class ContentAndSidebarUITests: MacOlamaUITestCase {
    func testCopyAnswer() {
        launch()
        send("Copy answer")
        app.buttons["chat.copyAnswer"].click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Test answer: Copy answer")
    }

    func testCopyCodeBlock() {
        launch()
        send("Markdown copy")
        app.buttons["markdown.copyCode"].click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "let value = 42")
    }

    func testCopyTable() {
        launch()
        send("Markdown copy")
        app.buttons["markdown.copyTable"].click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Name\tValue\nA\t1\nB\t2")
    }

    func testHideAndRestoreChatSidebar() {
        launch()
        send("Sidebar chat")
        require(chatList, "Chat sidebar is missing")
        app.buttons["Hide Sidebar"].click()
        requireDisappearance(chatList, "Chat sidebar did not hide")
        app.buttons["Show Sidebar"].click()
        require(chatList, "Chat sidebar did not reopen")
    }

    func testCollapseAndExpandUnusedModelSections() {
        launch()
        let toggle = app.buttons["Models"]
        require(toggle, "Models section toggle is missing")
        XCTAssertFalse(app.buttons["sidebar.apiModels"].exists)
        toggle.click()
        require(app.buttons["sidebar.apiModels"], "Model sections did not expand")
        toggle.click()
        requireDisappearance(app.buttons["sidebar.apiModels"], "Unused model sections did not collapse")
    }
}

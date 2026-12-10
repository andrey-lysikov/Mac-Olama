//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit

// AppKit lifecycle, LSUIElement app: menu bar, quick panel and the chats window.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var container: AppContainer!
    private var statusItem: StatusItemController!
    private var panel: QuickPanelController!
    private var servicesProvider: ServicesProvider!

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted unit tests: keep the app inert.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
#if DEBUG
        let uiTesting = ProcessInfo.processInfo.arguments.contains("--ui-testing")
        if !uiTesting { replaceRunningInstances() }
#else
        replaceRunningInstances()
#endif
        UserDefaults.standard.register(defaults: SettingsDefaults.registration)
        let defaults: UserDefaults
#if DEBUG
        if uiTesting {
            let suite = ProcessInfo.processInfo.environment["MAC_OLAMA_UI_TEST_DEFAULTS_SUITE"]
                ?? "ru.lysnet.macolama.UITests"
            defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.register(defaults: SettingsDefaults.registration)
        } else {
            defaults = .standard
            // Remove an old custom tooltip delay; use the system one.
            UserDefaults.standard.removeObject(forKey: "NSInitialToolTipDelay")
        }
#else
        defaults = .standard
        // Remove an old custom tooltip delay; use the system one.
        UserDefaults.standard.removeObject(forKey: "NSInitialToolTipDelay")
#endif
        NSApp.setActivationPolicy(.accessory)  // No Dock icon; windows are raised manually
        installMainMenu()
#if DEBUG
        if uiTesting {
            let fallbackRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("MacOlamaUITests-\(UUID().uuidString)", isDirectory: true).path
            let root = ProcessInfo.processInfo.environment["MAC_OLAMA_UI_TEST_ROOT"] ?? fallbackRoot
            container = AppContainer(
                paths: AppPaths(root: URL(fileURLWithPath: root, isDirectory: true)), defaults: defaults,
                engine: UITestEngine(), chatStore: InMemoryChatStore())
        } else {
            container = AppContainer()
        }
#else
        container = AppContainer()
#endif

        WindowManager.shared.configure(container: container)
        WindowManager.shared.applyAppearance()
        // The panel's shortcut: registered now and again whenever the settings change it.
        container.hotkeyChanged = { [weak self] in self?.applyHotkey() }
        NotificationService.shared.configure(container: container)
        panel = QuickPanelController(container: container)
        WindowPresenter.shared.configure(container: container, panel: panel)
        container.panelIsVisible = { [weak panel] in panel?.isVisible == true }
        WindowManager.shared.hidePanel = { [weak panel] in panel?.hide() }

#if DEBUG
        if uiTesting {
            container.settings.apiServerEnabled = false
            container.settings.voiceInputEnabled = false
            container.settings.spotlightModeEnabled = true
            container.settings.spotlightAppsEnabled = false
            let project = container.paths.root.appendingPathComponent("CodingProject", isDirectory: true)
            try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let projectPath = project.standardizedFileURL.resolvingSymlinksInPath().path
            container.settings.allowedFolders = [projectPath]
            let coding = CodingToolProvider(configuration: .init(
                enabled: [.codingFiles], allowedFolders: [projectPath], projects: container.codingProjects,
                snapshots: container.codingSnapshots, tasks: container.codingTasks,
                confirmation: NotificationService.shared))
            let testTools: any ToolProvider = ApprovedToolProvider(
                provider: CompositeToolProvider([UITestToolProvider(), coding]), confirmation: NotificationService.shared)
            container.toolSpecs = testTools.specs
            Task { await container.conversation.setTools(testTools) }
            container.applyConversationConfiguration()
            Task { @MainActor in
                if !ProcessInfo.processInfo.arguments.contains("--ui-testing-empty-models") {
                    let repositories = ["test/Test-Model"]
                        + (ProcessInfo.processInfo.arguments.contains("--ui-testing-multiple-models") ? ["test/Second-Model"] : [])
                    for repository in repositories {
                        let directory = container.paths.models.appendingPathComponent(
                            ModelDescriptor.directoryName(forRepo: repository), isDirectory: true)
                        do {
                            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                            let kind: ModelKind = ProcessInfo.processInfo.arguments.contains("--ui-testing-vision-model")
                                && repository == "test/Test-Model" ? .vlm : .llm
                            try ModelManifest(
                                repoID: repository, kind: kind, files: [], contextLength: 8192
                            ).save(to: directory)
                            try Data("tools".utf8).write(to: directory.appendingPathComponent("chat_template.jinja"))
                        } catch {
                            print("UI test model fixture failed at \(directory.path): \(error)")
                        }
                    }
                    await container.refreshModels()
                    container.setActiveModel(container.models.first { $0.id == "test--Test-Model" } ?? container.models.first)
                }
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-panel") {
                    self.panel.show()
                } else {
                    WindowPresenter.shared.present(.chats)
                }
            }
            return
        }
#endif

        statusItem = StatusItemController(container: container, panel: panel)
        servicesProvider = ServicesProvider(panel: panel)
        NSApp.servicesProvider = servicesProvider
        applyHotkey()

        LaunchAtLogin.sync(enabled: container.settings.launchAtLogin)
        container.start()
    }

    private func replaceRunningInstances() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0 != .current }
        guard !others.isEmpty else { return }
        // `isTerminated` changes on the run loop, so the wait has to turn it.
        func wait(_ seconds: TimeInterval) {
            let deadline = Date(timeIntervalSinceNow: seconds)
            while others.contains(where: { !$0.isTerminated }), Date() < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            }
        }
        others.forEach { $0.terminate() }
        wait(5)
        others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        wait(2)
    }

    @objc private func closeWindowOrQuit() {
        if let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }) {
            window.performClose(nil)
        } else {
            NSApp.terminate(nil)
        }
    }

    private func applyHotkey() {
        GlobalHotkey.shared.register(container.hotkey) { [weak self] in self?.panel.toggle() }
        GlobalHotkey.shared.register(container.chatsHotkey, id: 2) { WindowPresenter.shared.present(.chats) }
    }

    private func installMainMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach { menu.addItem($0) }
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String, shift: Bool = false) -> NSMenuItem {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
            if shift { mi.keyEquivalentModifierMask = [.command, .shift] }
            return mi
        }
        let quit = item(String(localized: "Close Window", table: "App"), #selector(closeWindowOrQuit), "q")
        quit.target = self
        add("Mac-Olama", [quit])
        add(String(localized: "File", table: "App"), [item(String(localized: "Close Window", table: "App"), #selector(NSWindow.performClose(_:)), "w")])
        add(
            String(localized: "Edit", table: "App"),
            [
                item(String(localized: "Undo", table: "App"), Selector(("undo:")), "z"),
                item(String(localized: "Redo", table: "App"), Selector(("redo:")), "z", shift: true),
                .separator(),
                item(String(localized: "Cut", table: "App"), #selector(NSText.cut(_:)), "x"),
                item(String(localized: "Copy", table: "App"), #selector(NSText.copy(_:)), "c"),
                item(String(localized: "Paste", table: "App"), #selector(NSText.paste(_:)), "v"),
                item(String(localized: "Select All", table: "App"), #selector(NSText.selectAll(_:)), "a"),
            ])
        NSApp.mainMenu = main
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if WindowManager.shared.isOpen(.chats) {
            panel?.hide()
            WindowPresenter.shared.present(.chats)
        } else {
            panel?.show()
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Both are nil when the app only hosts unit tests.
        panel?.shutdown()
        container?.shutdown()
    }
}

#if DEBUG
private actor UITestEngine: InferenceEngine {
    private(set) var loadedModel: ModelDescriptor?
    private var currents: [UUID: GenerationTaskBox] = [:]

    func load(_ model: ModelDescriptor, progress: @Sendable @escaping (Double) -> Void) async throws {
        loadedModel = model
        progress(1)
    }

    func unload() async { loadedModel = nil }

    func generate(_ request: GenerationRequest, model: ModelDescriptor) -> AsyncThrowingStream<GenerationEvent, Error> {
        let box = GenerationTaskBox()
        if let chatID = request.chatID { currents[chatID] = box }
        let root = ProcessInfo.processInfo.environment["MAC_OLAMA_UI_TEST_ROOT"] ?? "/tmp"
        let projectPath = root + "/CodingProject"
        return .engine(current: box) { continuation in
            let question = request.messages.last { $0.role == .user }?.content ?? ""
            let hasToolResult = request.messages.contains { $0.role == .tool }
            if request.messages.contains(where: { $0.role == .system && $0.content.hasPrefix("Name the chat") }) {
                let firstLine = question.split(whereSeparator: \.isNewline).first.map(String.init) ?? question
                continuation.yield(.token(firstLine.replacingOccurrences(of: "Current title: ", with: "")))
            } else if question == "Markdown copy" {
                continuation.yield(.token("""
                    Test answer: Markdown copy

                    ```swift
                    let value = 42
                    ```

                    | Name | Value |
                    | --- | --- |
                    | A | 1 |
                    | B | 2 |
                    """))
            } else if question == "Slow answer" {
                continuation.yield(.token("Partial answer"))
                continuation.yield(.generated(1))
                try await Task.sleep(for: .seconds(30))
                try Task.checkCancellation()
            } else if question.hasPrefix("Compress the conversation so far") {
                // Long enough for the "Compacting" state to be observable by UI tests.
                try await Task.sleep(for: .seconds(1))
                continuation.yield(.token("Summary"))
            } else if question == "Needs permission", !hasToolResult {
                continuation.yield(.toolCall(ToolCall(
                    id: "ui-permission", name: "run_shortcut", argumentsJSON: #"{"name":"UI test only"}"#)))
                continuation.yield(.finished(.toolCalls))
                return
            } else if question == "Bind coding project", !hasToolResult {
                let arguments = JSON.object(["path": .string(projectPath)]).jsonString()
                continuation.yield(.toolCall(ToolCall(
                    id: "ui-project-bind", name: "project_bind", argumentsJSON: arguments)))
                continuation.yield(.finished(.toolCalls))
                return
            } else {
                continuation.yield(.token("Test answer: \(question)"))
            }
            continuation.yield(.generated(1))
            continuation.yield(.usage(GenerationUsage(promptTokens: 1, completionTokens: 1, tokensPerSecond: 1)))
            continuation.yield(.finished(.stop))
        }
    }

    func cancel(chatID: UUID) async {
        currents[chatID]?.cancel()
        currents[chatID] = nil
    }

    func cancelCurrent() async {
        for box in currents.values { box.cancel() }
        currents.removeAll()
    }
}

private struct UITestToolProvider: ToolProvider {
    var specs: [ToolSpec] {
        [ToolSpec(
            name: "run_shortcut", description: "UI test permission fixture",
            parametersJSONSchema: #"{"type":"object","properties":{"name":{"type":"string"}}}"#)]
    }

    func execute(_ call: ToolCall) async throws -> String { "Protected action completed" }
}
#endif

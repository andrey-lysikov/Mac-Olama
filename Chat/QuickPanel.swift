//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import EventKit
import NaturalLanguage
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// QuickPanelController

@MainActor
final class QuickPanelController: NSObject, NSWindowDelegate {
    private let container: AppContainer
    private let viewModel: QuickPanelViewModel
    private var panel: QuickPanel!
    var panelWindow: NSWindow? { panel }
    private var focusObserver: Any?
    private var screenObserver: Any?
    private var overlayObservers: [Any] = []
    private var fontShortcutMonitor: Any?

    // Plain constants: `PanelPlacement` and the tests read them outside the main actor.
    nonisolated static let defaultWidth: CGFloat = 680
    nonisolated static let minWidth: CGFloat = 420
    nonisolated static let minHeight: CGFloat = 48  // below the one-line field
    private var contentHeight: CGFloat = minHeight
    private var isApplyingFrame = false
    private var fitScheduled = false
    private var dragWatch: Task<Void, Never>?
    private var opening: Task<Void, Never>?

    init(container: AppContainer) {
        self.container = container
        self.viewModel = QuickPanelViewModel(container: container)
        super.init()
        makePanel()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenParametersDidChange() }
        }
        observeOverlays()
        observeFontShortcuts()
    }

    // ⌘+ / ⌘− scale the transcript text in both the panel and the chats window.
    private func observeFontShortcuts() {
        fontShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, let characters = event.charactersIgnoringModifiers?.lowercased() else { return event }
            let step: Double? = switch characters {
            case "+", "=": 1  // "+" needs Shift on most layouts; "=" is its unshifted key
            case "-", "_": -1
            default: nil
            }
            guard let step else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                // Only when a chat surface is in front; elsewhere the keys keep their usual meaning.
                let panelVisible = self.panel.isVisible
                let chatsKey = NSApp.keyWindow?.identifier?.rawValue == WindowManager.ID.chats.rawValue
                guard panelVisible || chatsKey else { return false }
                let size = self.container.settings.chatFontSize + step
                guard size != self.container.settings.chatFontSize else { return true }  // at the limit: swallow the key
                self.container.settings.chatFontSize = size
                return true
            }
            return handled ? nil : event
        }
    }

    // Lift tooltips and popovers above the panel's level as they appear.
    private func observeOverlays() {
        // No visibility notification exists; didUpdate on every flush catches overlays cheaply.
        for name in [NSWindow.didUpdateNotification, NSWindow.didChangeOcclusionStateNotification] {
            overlayObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                    let window = note.object as? NSWindow
                    MainActor.assumeIsolated { Self.lift(window) }
                })
        }
    }

    private static func lift(_ window: NSWindow?) {
        guard let window else { return }
        let kind = String(describing: type(of: window))
        guard kind.contains("ToolTip") || kind.contains("Tooltip") || kind.contains("Popover") else { return }
        let above = NSWindow.Level.screenSaver.rawValue + 1
        guard window.level.rawValue < above else { return }
        window.level = NSWindow.Level(rawValue: above)
        if window.isVisible { window.orderFrontRegardless() }
    }

    private func makePanel() {
        panel = QuickPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.defaultWidth, height: Self.minHeight),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .resizable],
            backing: .buffered, defer: false
        )
        panel.delegate = self
        panel.identifier = NSUserInterfaceItemIdentifier("quickPanel")
        panel.setAccessibilityIdentifier("quickPanel")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = false  // let text selection win; the background has its own drag gesture
        // Screen-saver level: above floating palettes and full-screen windows.
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // No show/hide animation: it flickered with glass.
        panel.animationBehavior = .none
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.minSize = NSSize(width: Self.minWidth, height: Self.minHeight)
        panel.onEscape = { [weak self] in self?.hide() }
        panel.onPasteAttachment = { [weak self] in self?.viewModel.pasteFromClipboard() ?? false }
        panel.onNewChat = { [weak self] in self?.viewModel.clear() }
        panel.onClear = { [weak self] in
            guard let self else { return false }
            guard !self.viewModel.messages.isEmpty || self.viewModel.isGenerating || !self.viewModel.input.isEmpty else { return false }
            self.viewModel.clear()
            return true
        }
        panel.onSendFirstQueued = { [weak self] in
            guard let first = self?.viewModel.queuedQuestions.first else { return false }
            self?.viewModel.sendQueuedNow(first.id)
            return true
        }

        let root = QuickPanelView(
            viewModel: viewModel, onClose: { [weak self] in self?.hide() },
            onHeightChange: { [weak self] height in self?.scheduleFit(contentHeight: height) },
            onMakeKey: { [weak self] in self?.panel.makeKey() },
            onChooseFiles: { [weak self] in self?.chooseFiles() }
        )
        let hosting = NSHostingView(rootView: root.environment(container))
        viewModel.onSpotlightLaunch = { [weak self] in self?.hide() }
        viewModel.onSpotlightLaunchFailed = { [weak self] in self?.show() }
        hosting.sizingOptions = []  // sized by `fit(contentHeight:)`
        // Drop the hidden title bar's safe area, which SwiftUI could not ignore.
        hosting.safeAreaRegions = []
        panel.contentView = hosting
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        isVisible || opening != nil ? hide() : show()
    }

    weak var statusItemWindow: NSWindow?

    private func isStatusItemClick(_ event: NSEvent?) -> Bool {
        guard let event, let window = statusItemWindow else { return false }
        return [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp].contains(event.type) && event.window === window
    }

    func show(prefill: String? = nil) {
        container.checkModelAvailability(force: true)
        if let prefill { viewModel.input = prefill }
        // Already on screen: stay where it is, just take the keyboard again (no hide-and-show).
        if panel.isVisible {
            panel.orderFrontRegardless()
            panel.makeKey()
            viewModel.panelDidAppear()
            return
        }
        guard opening == nil else { return }
        // Load the chat first so the panel opens at the right height.
        opening = Task { [weak self] in
            await self?.viewModel.prepareForOpening()
            guard let self, !Task.isCancelled else { return }
            opening = nil
            position()
            // Size the panel before showing it to avoid a resize flash.
            panel.contentView?.layoutSubtreeIfNeeded()
            fit(contentHeight: contentHeight)
            // Order front regardless; the non-activating panel takes the keyboard.
            panel.orderFrontRegardless()
            panel.makeKey()
            // A status menu item dismisses its menu only after its action returns; repeat once it has.
            Task { @MainActor [panel] in panel?.orderFrontRegardless() }
            viewModel.panelDidAppear()
            installFocusObserver()
        }
    }

    func hide() {
        opening?.cancel()
        opening = nil
        panel.orderOut(nil)
        viewModel.panelDidHide()
        removeFocusObserver()
    }

    func shutdown() {
        opening?.cancel()
        viewModel.shutdown()
    }

    private func chooseFiles() {
        removeFocusObserver()
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = AttachableTypes.documents + (viewModel.canAttachImages ? [.image] : [])
        dialog.allowsMultipleSelection = true
        dialog.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        NSApp.activate()
        dialog.begin { [weak self] response in
            guard let self else { return }
            if response == .OK { dialog.urls.forEach { self.viewModel.attach(fileURL: $0) } }
            guard panel.isVisible else { return }
            panel.makeKey()
            installFocusObserver()
            // Hand the keyboard back to the composer so typing continues right away.
            self.viewModel.panelDidAppear()
        }
        dialog.orderFrontRegardless()
        dialog.makeKey()  // VERIFY(mac): dialog gets the keyboard while accessory
    }

    // Geometry: draggable and resizable; width and height limit are remembered.

    private func scheduleFit(contentHeight: CGFloat) {
        self.contentHeight = contentHeight
        guard !fitScheduled else { return }  // coalesce reports into one resize
        fitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            fitScheduled = false
            fit(contentHeight: self.contentHeight)
        }
    }

    private func fit(contentHeight: CGFloat) {
        self.contentHeight = contentHeight
        guard !panel.inLiveResize else { return }
        var frame = panel.frame
        let screenTop = (panel.screen ?? NSScreen.main)?.visibleFrame.maxY ?? .greatestFiniteMagnitude
        viewModel.heightLimit = max(min(viewModel.maxPanelHeight, screenTop - frame.minY), Self.minHeight)
        let height = max(min(contentHeight.rounded(.up), viewModel.heightLimit), Self.minHeight)
        guard abs(frame.height - height) >= 1 else { return }
        frame.size.height = height
        isApplyingFrame = true
        panel.setFrame(frame, display: true)
        isApplyingFrame = false
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        viewModel.maxPanelHeight = max(panel.frame.height, 160)
        saveGeometry()
        fit(contentHeight: contentHeight)
    }

    func windowDidMove(_ notification: Notification) {
        guard !isApplyingFrame, panel.isVisible else { return }
        saveGeometry()
        // Refit after the drag ends.
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return fit(contentHeight: contentHeight) }
        guard dragWatch == nil else { return }
        dragWatch = Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 { try? await Task.sleep(for: .milliseconds(100)) }
            guard let self else { return }
            dragWatch = nil
            fit(contentHeight: contentHeight)
        }
    }

    private func saveGeometry() {
        let frame = panel.frame
        container.settings.panelGeometry = [frame.minX, frame.minY, frame.width, viewModel.maxPanelHeight, 1].map(Double.init)
    }

    private func position() {
        let mouse = NSEvent.mouseLocation
        // No screens: skip showing.
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        else { return }
        let placed = PanelPlacement.resolve(
            saved: container.settings.panelGeometry, panelHeight: panel.frame.height,
            visible: screen.visibleFrame, screens: NSScreen.screens.map(\.visibleFrame))
        viewModel.maxPanelHeight = placed.maxHeight
        isApplyingFrame = true
        panel.setFrame(placed.frame, display: false)
        isApplyingFrame = false
        fit(contentHeight: contentHeight)
    }

    private func screenParametersDidChange() {
        guard panel.isVisible, !NSScreen.screens.contains(where: { $0.visibleFrame.contains(panel.frame) }) else { return }
        position()
        fit(contentHeight: contentHeight)
        saveGeometry()
    }

    private func installFocusObserver() {
        removeFocusObserver()
        focusObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                // A click on our status item decides, not the auto-close.
                guard let self, !self.isStatusItemClick(NSApp.currentEvent) else { return }
                self.hide()
            }
        }
    }

    private func removeFocusObserver() {
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
        focusObserver = nil
    }
}

enum PanelPlacement {
    static func resolve(
        saved: [Double], panelHeight: CGFloat, visible: NSRect, screens: [NSRect]
    ) -> (frame: NSRect, maxHeight: CGFloat) {
        let hasSaved = saved.count == 4 || saved.count == 5
        let width =
            hasSaved ? min(max(CGFloat(saved[2]), QuickPanelController.minWidth), visible.width) : QuickPanelController.defaultWidth
        let maxHeight = hasSaved ? min(max(CGFloat(saved[3]), 160), visible.height) : visible.height / 2
        // Default: centred, field a quarter of the screen above the bottom.
        var frame = NSRect(x: visible.midX - width / 2, y: visible.minY + visible.height / 4, width: width, height: panelHeight)
        if hasSaved {
            let bottom = saved.count == 5 ? CGFloat(saved[1]) : CGFloat(saved[1]) - panelHeight
            let remembered = NSRect(x: CGFloat(saved[0]), y: bottom, width: width, height: panelHeight)
            // Off-screen: use the default place.
            if screens.contains(where: { $0.contains(remembered) }) { frame = remembered }
        }
        return (frame, maxHeight)
    }
}

@MainActor
final class QuickPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onPasteAttachment: (() -> Bool)?
    var onNewChat: (() -> Void)?
    var onClear: (() -> Bool)?
    var onSendFirstQueued: (() -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    @objc(_hasActiveAppearance) dynamic func hasActiveAppearance() -> Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // SwiftUI handles its own layout first; these key codes cover the other layouts.
        if event.keyCode == 40, flags == .command { return onClear?() ?? false }  // K
        if event.keyCode == 1, flags == .control { return onSendFirstQueued?() ?? false }  // S
        guard flags.subtracting(.shift) == .command else { return false }
        let action: Selector? =
            switch event.keyCode {
            case 0: #selector(NSText.selectAll(_:))  // A
            case 8: #selector(NSText.copy(_:))  // C
            case 9: #selector(NSText.paste(_:))  // V
            case 7: #selector(NSText.cut(_:))  // X
            case 6: flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))  // Z
            default: nil
            }
        if event.keyCode == 45, flags == .command {  // N: a new chat, as in the chats window
            onNewChat?()
            return true
        }
        guard let action else { return false }
        if event.keyCode == 9, onPasteAttachment?() == true { return true }
        return NSApp.sendAction(action, to: nil, from: self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?(); return }  // Esc
        super.keyDown(with: event)
    }
}

// QuickPanelViewModel

@MainActor
@Observable
final class QuickPanelViewModel: ConversationStreamDelegate, ConversationStreamHosting {
    typealias PendingImage = ConversationStreamCoordinator.PendingImage

    private let container: AppContainer
    let stream: ConversationStreamCoordinator

    var maxPanelHeight: CGFloat = 480
    var heightLimit: CGFloat = 480
    private(set) var chat: Chat? {
        didSet {
            if chat?.id != oldValue?.id {
                compactionSuggestionChatID = nil
                contextSuggestion = nil
            }
            stream.display(chatID: chat?.id)
        }
    }
    private(set) var compactionSuggestionChatID: UUID?
    private(set) var contextSuggestion: ChatSession.ContextAction?
    private(set) var transcriptToken = 0
    private var storeTask: Task<Void, Never>?
    private var spotlightTask: Task<Void, Never>?
    private var spotlightDismissedInput: String?
    private(set) var spotlightCopied = false
    private(set) var spotlightFailure: String?
    var onSpotlightLaunch: (() -> Void)?
    var onSpotlightLaunchFailed: (() -> Void)?
    private(set) var spotlightApplication: SpotlightApplication?
    private(set) var spotlightCommand: SpotlightCommandInvocation?
    private(set) var commandRun: SpotlightCommandRun?
    private var commandProcess: SpotlightCommandProcess?
    private var commandSanitizer = SpotlightOutputSanitizer()
    private(set) var spotlightCompletion = ""
    private(set) var spotlightAmount: String?
    private(set) var spotlightResult: String?
    private(set) var spotlightSource: String?
    private(set) var spotlightIsLoading = false
    // An app launch is in flight: the panel hides at once and reopens only if it failed.
    private(set) var spotlightIsLaunching = false

    // Show steps of a reply the chats window writes into the panel's chat.
    var progress: GenerationProgress? { stream.progress ?? chat.flatMap { container.liveProgress[$0.id] } }

    var activeModel: ModelDescriptor? {
        if let id = chat?.modelID, let m = container.models.first(where: { $0.id == id }) { return m }
        return container.activeModel
    }
    var canAttachImages: Bool { activeModel?.kind == .vlm }
    var quotaBlocked: Bool { activeModel.map { container.isQuotaExhausted($0) } ?? false }
    private(set) var compacting = false
    private(set) var isLoadingChat = false
    var contextLimit: Int? { activeModel.flatMap { container.contextTokens(for: $0) } }
    var contextUsed: Int { stream.contextUsed(chat: chat, model: activeModel) }
    private var shouldSuggestCompaction: Bool {
        contextSuggestion != nil && compactionSuggestionChatID == chat?.id
    }

    func evaluateContextSuggestion(chatID: UUID?) async {
        guard let chatID, !isGenerating else { return }
        // The chats window's compaction is invisible to the panel's own flag; use shared state.
        let compactingElsewhere = await container.conversation.isCompacting(chatID: chatID)
        if compacting || compactingElsewhere {
            guard chatID == chat?.id else { return }
            contextSuggestion = nil
            compactionSuggestionChatID = nil
            return
        }
        let action = await container.session.contextAction(chatID: chatID, messageCount: messages.count, shownModel: activeModel)
        guard chatID == chat?.id else { return }
        contextSuggestion = action
        compactionSuggestionChatID = action == nil ? nil : chatID
    }
    var engineState: EngineState { container.engineState }

    init(container: AppContainer) {
        self.container = container
        self.stream = ConversationStreamCoordinator(container: container)
        stream.delegate = self
        observeStore()
    }

    isolated deinit {
        storeTask?.cancel()
        spotlightTask?.cancel()
        commandProcess?.terminate()
    }

    // ConversationStreamDelegate

    func chatIDForSending(question: QueuedQuestion) async -> UUID? {
        if chat == nil {
            guard let newChat = try? await container.session.newChat(origin: .panel) else { return nil }
            await loadChat(newChat.id)
        }
        return chat?.id
    }

    func modelIDForSending() -> String? { container.activeModel?.id }

    func displaysChat(_ chatID: UUID) -> Bool { chat?.id == chatID }

    var acceptsImages: Bool { canAttachImages }

    private(set) var focusToken = 0

    func panelDidAppear() {
        focusToken += 1
        if let chat { container.markChatReadIfVisible(chat.id) }
        if commandRun?.isRunning == false, commandRun?.completedWhileHidden == true {
            commandRun?.completedWhileHidden = false
        }
        container.spotlightIndexes.panelDidAppear()
        refreshSpotlight()
    }

    func panelDidHide() {
        if commandRun?.isRunning == false, commandRun?.completedWhileHidden == false {
            commandRun = nil
        }
    }

    var input: String {
        get { stream.input }
        set {
            stream.input = newValue
            refreshSpotlight()
        }
    }

    var hasSpotlightResult: Bool {
        spotlightApplication != nil || spotlightCommand != nil || spotlightResult != nil || spotlightIsLoading || spotlightFailure != nil
    }

    var commandIsRunning: Bool { commandRun?.isRunning == true }

    var showsSpotlightCopied: Bool { spotlightCopied }

    func refreshSpotlight() {
        spotlightTask?.cancel()
        spotlightCopied = false
        spotlightFailure = nil
        spotlightApplication = nil
        spotlightCommand = nil
        spotlightCompletion = ""
        spotlightAmount = nil
        spotlightResult = nil
        spotlightSource = nil
        spotlightIsLoading = false
        spotlightIntent = nil
        let settings = container.settings
        guard settings.spotlightModeEnabled, spotlightDismissedInput != input, !commandIsRunning else { return }
        let intent = SpotlightInterpreter.interpret(
            input,
            features: SpotlightInterpreter.Features(
                applications: settings.spotlightAppsEnabled,
                calculator: settings.spotlightCalculatorEnabled,
                converters: settings.spotlightConvertersEnabled,
                time: settings.spotlightTimeEnabled,
                files: settings.spotlightFilesEnabled,
                actions: settings.spotlightActionsEnabled,
                targetCurrency: settings.spotlightCurrency
            )
        )
        // "open Safari" opens applications; an unmatched name may be an executable or alias.
        if case .application(let query) = intent, let match = container.spotlightApps.match(query) {
            spotlightIntent = intent
            spotlightApplication = match.application
            spotlightCompletion = match.completion
            return
        }
        if settings.spotlightCommandsEnabled, let match = container.spotlightCommands.match(input) {
            spotlightCommand = match
            return
        }
        guard let intent else { return }
        spotlightIntent = intent
        switch intent {
        case .application:
            return
        case .calculation(let expression, let value):
            spotlightAmount = expression
            spotlightResult = value
        case .conversion(let amount, let from, let to):
            spotlightAmount = Self.spotlightNumber(amount) + " " + from
            spotlightIsLoading = true
            spotlightTask = Task {
                if let converted = await SpotlightRates.shared.convert(amount: amount, from: from, to: to) {
                    guard !Task.isCancelled else { return }
                    self.spotlightResult = Self.spotlightNumber(converted.value) + " " + to
                    self.spotlightSource = String(localized: "Bank of Russia rate for \(converted.date)", table: "Chat")
                    self.spotlightIsLoading = false
                } else {
                    guard !Task.isCancelled else { return }
                    self.spotlightFailure = String(localized: "Rates unavailable. Check the connection and try again.", table: "Chat")
                    self.spotlightIsLoading = false
                }
            }
        case .unitConversion(let amount, let from, let to, let value):
            spotlightAmount = Self.spotlightUnitNumber(amount) + " " + from
            spotlightResult = Self.spotlightUnitNumber(value) + " " + to
        case .worldClock(let zone):
            spotlightAmount = String(localized: "Time in \(zone)", table: "Chat")
            spotlightResult = Self.worldClockString(zone: zone)
        case .dateAnswer(let answer):
            spotlightResult = answer
        case .timer(let minutes):
            spotlightAmount = String(localized: "Timer", table: "Chat")
            spotlightResult = String(localized: "Enter to set a \(Self.formatMinutes(minutes)) timer", table: "Chat")
            spotlightSource = String(localized: "Notification when it ends", table: "Chat")
        case .fileSearch(let query):
            spotlightAmount = String(localized: "Files", table: "App")
            spotlightResult = String(localized: "Enter to search “\(query)”", table: "Chat")
            spotlightSource = String(localized: "Opens the first result; ⌘Enter shows in Finder", table: "Chat")
        case .openWebsite(let url):
            spotlightAmount = String(localized: "Website", table: "Chat")
            spotlightResult = url
            spotlightSource = String(localized: "Enter to open in the browser", table: "Chat")
        case .openSystemSettings(_):
            spotlightAmount = String(localized: "System Settings", table: "Chat")
            spotlightResult = String(localized: "Enter to open", table: "Chat")
        case .copyText(let payload):
            spotlightAmount = String(localized: "Copy", table: "App")
            spotlightResult = payload.count > 60 ? String(payload.prefix(60)) + "…" : payload
            spotlightSource = String(localized: "Enter to copy to the clipboard", table: "Chat")
        case .reminder(let title, let due):
            spotlightAmount = String(localized: "Reminder", table: "App")
            spotlightResult = title
            spotlightSource = due.map { String(localized: "Due \($0)", table: "Chat") } ?? String(localized: "No due date", table: "Chat")
        case .systemCommand(let command):
            spotlightAmount = String(localized: "System", table: "Chat")
            spotlightResult = Self.systemCommandLabel(command)
        }
    }

    private static func worldClockString(zone: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = TimeZone(identifier: zone)
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: .now)
    }

    private static func formatMinutes(_ minutes: Double) -> String {
        if minutes == minutes.rounded() {
            return "\(Int(minutes)) min"
        }
        return String(format: "%.1f min", minutes)
    }

    private static func systemCommandLabel(_ command: String) -> String {
        switch command {
        case "shutdown": return String(localized: "Shut down", table: "Chat")
        case "restart": return String(localized: "Restart", table: "Chat")
        case "sleep": return String(localized: "Sleep", table: "Chat")
        case "lock": return String(localized: "Lock screen", table: "Chat")
        case "mute": return String(localized: "Mute", table: "Chat")
        case "volume:up": return String(localized: "Volume up", table: "Chat")
        case "volume:down": return String(localized: "Volume down", table: "Chat")
        case let v where v.hasPrefix("volume:"): return String(localized: "Volume \(v.dropFirst(7))", table: "Chat")
        default: return command
        }
    }

    func dismissSpotlight() {
        guard hasSpotlightResult else { return }
        spotlightDismissedInput = input
        refreshSpotlight()
    }

    func acceptSpotlightCompletion() {
        guard let spotlightApplication, !spotlightCompletion.isEmpty else { return }
        input = spotlightApplication.name
        focusToken += 1
    }

    func performSpotlight() -> Bool {
        let settings = container.settings
        guard settings.spotlightModeEnabled else { return false }
        if let spotlightCommand {
            runSpotlightCommand(spotlightCommand)
            return true
        }
        if let spotlightApplication {
            guard settings.spotlightAppsEnabled else { refreshSpotlight(); return false }
            guard !spotlightIsLaunching else { return true }  // Enter twice must not launch twice
            let query = input
            // Instant feedback: spinner and hide right away, not after the launch callback.
            spotlightIsLaunching = true
            onSpotlightLaunch?()
            container.spotlightApps.launch(spotlightApplication) { [weak self] success in
                guard let self else { return }
                self.spotlightIsLaunching = false
                if success {
                    self.input = ""
                    self.spotlightDismissedInput = nil
                } else {
                    // Bring the panel back with the query restored and the reason shown.
                    self.spotlightDismissedInput = nil
                    self.input = query
                    self.spotlightFailure = String(localized: "The application could not be opened.", table: "Chat")
                    self.onSpotlightLaunchFailed?()
                }
            }
            return true
        }
        // Actions that run immediately on Enter, without copying a result.
        if let intent = spotlightIntent {
            switch intent {
            case .timer(let minutes):
                setSpotlightTimer(minutes: minutes)
                return true
            case .reminder(let title, let due):
                addSpotlightReminder(title: title, due: due)
                return true
            case .fileSearch(let query):
                searchFiles(query)
                return true
            case .openWebsite(let url):
                openWebsite(url)
                return true
            case .openSystemSettings(let url):
                if let url = URL(string: url) { NSWorkspace.shared.open(url) }
                onSpotlightLaunch?()
                return true
            case .copyText(let payload):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(payload, forType: .string)
                spotlightCopied = true
                return true
            case .systemCommand(let command):
                runSystemCommand(command)
                return true
            default:
                break
            }
        }
        guard let value = spotlightResult else { return false }
        let featureEnabled: Bool
        switch spotlightIntent {
        case .calculation: featureEnabled = settings.spotlightCalculatorEnabled
        case .conversion: featureEnabled = settings.spotlightConvertersEnabled && settings.spotlightCurrencyEnabled
        case .unitConversion: featureEnabled = settings.spotlightConvertersEnabled
        case .worldClock, .dateAnswer: featureEnabled = settings.spotlightTimeEnabled
        default: featureEnabled = true
        }
        guard featureEnabled else { refreshSpotlight(); return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        spotlightCopied = true
        return true
    }

    private func runSpotlightCommand(_ invocation: SpotlightCommandInvocation) {
        guard !spotlightIsLaunching else { return }
        switch invocation.mode {
        case .terminal:
            spotlightIsLaunching = true
            Task {
                do {
                    try await SpotlightTerminalLauncher.launch(invocation.input)
                    spotlightIsLaunching = false
                    commandRun = nil
                    spotlightDismissedInput = nil
                    input = ""
                    onSpotlightLaunch?()
                } catch {
                    spotlightIsLaunching = false
                    spotlightFailure = error.localizedDescription
                }
            }
        case .inline:
            let binary = invocation.requiresShell ? URL(fileURLWithPath: "/bin/zsh") : invocation.command.url
            guard let binary else { return }
            let arguments = invocation.requiresShell ? ["-lic", invocation.input] : invocation.arguments
            var environment = ProcessInfo.processInfo.environment
            if !container.spotlightCommands.searchPath.isEmpty {
                environment["PATH"] = container.spotlightCommands.searchPath
            }
            let process = SpotlightCommandProcess(
                binary: binary, arguments: arguments, environment: environment,
                directory: FileManager.default.homeDirectoryForCurrentUser)
            let id = UUID()
            commandSanitizer = SpotlightOutputSanitizer()
            commandRun = SpotlightCommandRun(id: id, command: invocation.input)
            commandProcess = process
            spotlightCommand = nil
            spotlightDismissedInput = nil
            input = ""
            do {
                try process.start(
                    onOutput: { [weak self] chunk in
                        Task { @MainActor in
                            guard let self, self.commandRun?.id == id else { return }
                            let cleaned = self.commandSanitizer.append(chunk)
                            self.commandRun?.output = cleaned
                        }
                    },
                    onFinish: { [weak self] status in
                        Task { @MainActor in
                            guard let self, self.commandRun?.id == id else { return }
                            let completedWhileHidden = !self.container.panelIsVisible()
                            self.commandRun?.status = .finished(status)
                            self.commandRun?.completedWhileHidden = completedWhileHidden
                            self.commandProcess = nil
                        }
                    })
            } catch {
                commandRun?.status = .failed(error.localizedDescription)
                commandProcess = nil
            }
        }
    }

    func stopSpotlightCommand() {
        commandProcess?.terminate()
    }

    func dismissSpotlightCommand() {
        guard !commandIsRunning else { return }
        commandRun = nil
    }

    func shutdown() {
        commandProcess?.terminate()
    }

    // The intent of the current input, kept for performSpotlight.
    private var spotlightIntent: SpotlightIntent?

    private func setSpotlightTimer(minutes: Double) {
        let center = UNUserNotificationCenter.current()
        Task {
            guard await NotificationService.shared.ensureAllowed() else {
                self.spotlightFailure = String(localized: "Notifications are off. Allow them in System Settings.", table: "Chat")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Timer", table: "Chat")
            content.body = String(localized: "\(Self.formatMinutes(minutes)) is up", table: "Chat")
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: minutes * 60, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "timer-\(UUID().uuidString)", content: content, trigger: trigger))
            self.spotlightCopied = false
            self.spotlightResult = String(localized: "Timer set", table: "Chat")
            self.spotlightSource = String(localized: "Notification in \(Self.formatMinutes(minutes))", table: "Chat")
        }
    }

    private func addSpotlightReminder(title: String, due: String?) {
        Task {
            guard await CalendarAccess.allowed(.reminder) else {
                self.spotlightFailure = String(localized: "No access to Reminders. Allow it in System Settings.", table: "Chat")
                return
            }
            let reminder = EKReminder(eventStore: CalendarAccess.store)
            reminder.title = title
            reminder.calendar = CalendarAccess.store.defaultCalendarForNewReminders()
            if let due, let date = Self.parseDateTime(due) {
                reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                reminder.addAlarm(EKAlarm(absoluteDate: date))
            }
            do {
                try CalendarAccess.store.save(reminder, commit: true)
                self.spotlightResult = String(localized: "Reminder added", table: "Chat")
                self.spotlightSource = title
            } catch {
                self.spotlightFailure = String(localized: "The reminder could not be saved.", table: "Chat")
            }
        }
    }

    private func searchFiles(_ query: String) {
        let script = """
            tell application "Finder"
                activate
                set w to make new Finder window
                set target of w to home
                set search of w to "\(query.replacingOccurrences(of: "\"", with: "\\\""))"
            end tell
            """
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        if error == nil { onSpotlightLaunch?() }
    }

    private func openWebsite(_ urlString: String) {
        var url = urlString
        if !url.hasPrefix("http") { url = "https://" + url }
        if let url = URL(string: url) {
            NSWorkspace.shared.open(url)
            onSpotlightLaunch?()
        }
    }

    private func runSystemCommand(_ command: String) {
        switch command {
        case "shutdown":
            NSAppleScript(source: "tell application \"System Events\" to shut down")?.executeAndReturnError(nil)
        case "restart":
            NSAppleScript(source: "tell application \"System Events\" to restart")?.executeAndReturnError(nil)
        case "sleep":
            NSAppleScript(source: "tell application \"System Events\" to sleep")?.executeAndReturnError(nil)
        case "lock":
            // The documented way to lock the screen: CGSession -suspend.
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession")
            task.arguments = ["-suspend"]
            try? task.run()
        case "mute":
            NSAppleScript(source: "set volume output muted true")?.executeAndReturnError(nil)
        case "volume:up":
            NSAppleScript(source: "set volume output volume (output volume of (get volume settings) + 10)")?.executeAndReturnError(nil)
        case "volume:down":
            NSAppleScript(source: "set volume output volume (output volume of (get volume settings) - 10)")?.executeAndReturnError(nil)
        case let v where v.hasPrefix("volume:"):
            if let level = Int(v.dropFirst(7)) {
                NSAppleScript(source: "set volume output volume \(level)")?.executeAndReturnError(nil)
            }
        default: break
        }
        onSpotlightLaunch?()
    }

    private static func parseDateTime(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text)
    }

    private static func spotlightNumber(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = .current
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static func spotlightUnitNumber(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = .current
        formatter.maximumFractionDigits = 12
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    // Chat

    func prepareForOpening() async {
        isLoadingChat = true
        defer { isLoadingChat = false }
        let chats = (try? await container.chatStore.allChats(includeArchived: false)) ?? []
        let generating = await container.conversation.generatingChatIDs
        let activeChatID = container.session.currentChatID
        let target = chats.first(where: \.isUnread)
            ?? chats.first(where: { $0.id == activeChatID && generating.contains($0.id) })
            ?? chats.first(where: { generating.contains($0.id) })
        guard let target else {
            clearPanelChat()
            return
        }
        await loadChat(target.id)
    }

    func revealChatFromKeyboard() -> Bool {
        guard chat == nil, !isLoadingChat else { return false }
        Task { await revealActiveChat() }
        return true
    }

    private func revealActiveChat() async {
        isLoadingChat = true
        defer { isLoadingChat = false }
        await container.session.open(origin: .panel)
        if let id = container.session.currentChatID {
            await loadChat(id)
        } else {
            clearPanelChat()
        }
    }

    private func loadActiveChat() async {
        guard let id = chat?.id else { return }
        isLoadingChat = true
        defer { isLoadingChat = false }
        await loadChat(id)
    }

    private func loadChat(_ id: UUID) async {
        await container.session.select(chatID: id, origin: .panel)
        guard let chat = try? await container.chatStore.chat(id: id) else {
            if self.chat?.id == id { clearPanelChat() }
            return
        }
        self.chat = chat
        container.setActiveChat(chat.id)
        stream.setMessages((try? await container.chatStore.messages(chatID: chat.id)) ?? [])
        await stream.refreshContext(chatID: chat.id)
        transcriptToken += 1
        container.markChatReadIfVisible(chat.id)
        await evaluateContextSuggestion(chatID: id)
    }

    private func clearPanelChat() {
        container.session.clearDisplay(origin: .panel)
        chat = nil
        stream.setMessages([])
        stream.errorMessage = nil
    }

    func clear() {
        spotlightDismissedInput = nil
        if !commandIsRunning { commandRun = nil }
        stream.reset()
        refreshSpotlight()
        Task {
            let chat = try? await container.session.newChat(origin: .panel)
            self.chat = chat
        }
    }

    func compact() { compact(sendAfter: false) }

    private func compact(sendAfter: Bool) {
        guard let chat, !isGenerating, !compacting else { return }
        compacting = true
        Task {
            var succeeded = false
            do {
                // Compact with the model shown in the composer, not a stale chat model.
                try await container.conversation.compact(chatID: chat.id, modelID: activeModel?.id)
                await loadActiveChat()
                succeeded = true
            } catch {
                stream.errorMessage = ConversationService.describe(error)
            }
            compacting = false
            if sendAfter, succeeded { sendNow() }
        }
    }

    func compactSuggestedChat() {
        guard compactionSuggestionChatID != nil, !isGenerating, !compacting else { return }
        compactionSuggestionChatID = nil
        contextSuggestion = nil
        compact(sendAfter: true)
    }

    func dismissCompactionSuggestion(permanently: Bool = false) {
        guard let chatID = compactionSuggestionChatID else { return }
        if permanently { container.settings.setCompactionPromptDisabled(true, for: chatID) }
        compactionSuggestionChatID = nil
        contextSuggestion = nil
        sendNow()
    }

    func retryFailed() {
        guard let chat else { return }
        // A failure before the run started already returned the question to the composer.
        if stream.messages.last?.role == .assistant {
            stream.regenerate(chatID: chat.id)
        } else if !stream.input.isEmpty {
            send()
        }
    }

    func send() {
        if commandIsRunning {
            let line = input
            input = ""
            commandProcess?.send(line + "\n")
            return
        }
        if commandRun != nil, input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dismissSpotlightCommand()
            return
        }
        // Local actions need no model; while rates load or fail, Enter must not reach the model.
        if hasSpotlightResult { _ = performSpotlight(); return }
        if performSpotlight() { return }
        guard !quotaBlocked, !compacting else { return }
        guard container.activeModel != nil else {
            stream.errorMessage = String(localized: "No model selected. Download one from the menu.", table: "Chat")
            return
        }
        if shouldSuggestCompaction { return }  // Banner already visible; user must choose.
        Task {
            await evaluateContextSuggestion(chatID: chat?.id)
            if !shouldSuggestCompaction { sendNow() }
        }
    }

    private func sendNow() {
        guard !quotaBlocked, !compacting, container.activeModel != nil else { return }
        commandRun = nil
        stream.send(chatID: chat?.id)
        spotlightDismissedInput = nil
        refreshSpotlight()
        transcriptToken += 1
    }

    // Store sync (the reply may have finished while the panel was closed)

    private func observeStore() {
        storeTask = stream.observeStoreChanges(
            onChats: { [weak self] in
                // Chat-level edits (e.g. the compaction mark) refresh the chat without touching a live stream.
                guard let self, let current = self.chat, !self.isGenerating else { return }
                self.chat = try? await self.container.chatStore.chat(id: current.id)
            },
            onUnreadChanged: { [weak self] chatID, isUnread in
                guard let self, self.chat?.id == chatID else { return }
                self.chat?.isUnread = isUnread
            },
            onMessages: { [weak self] chatID in
                guard let self, let chat = self.chat, chatID == chat.id, !self.isGenerating else { return }
                self.stream.setMessages((try? await self.container.chatStore.messages(chatID: chat.id)) ?? self.messages)
            },
            onChatDeleted: { [weak self] chatID in
                guard let self, chatID == self.chat?.id else { return }
                self.clearPanelChat()
            })
    }
}

//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    enum ID: String { case chats }

    static let shared = WindowManager()
    private var windows: [ID: NSWindow] = [:]
    private var toolbarObservations: [ID: NSKeyValueObservation] = [:]
    private var container: AppContainer?
    var hidePanel: (() -> Void)?

    func configure(container: AppContainer) {
        self.container = container
    }

    // Theme: "system" follows macOS, "light" and "dark" force it everywhere.
    // `NSApp.appearance` covers every window at once, including the panel.
    func applyAppearance() {
        switch container?.settings.appearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    func openModels() {
        container?.section = .models
        open(.chats)
    }

    func openSettings() {
        container?.section = .settings
        open(.chats)
    }

    func openAbout() {
        container?.section = .about
        open(.chats)
    }

    func isOpen(_ id: ID) -> Bool {
        guard let window = windows[id] else { return false }
        return window.isVisible || window.isMiniaturized
    }

    func isOnScreen(_ id: ID) -> Bool {
        guard let window = windows[id] else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    func window(_ id: ID) -> NSWindow? {
        windows[id]
    }

    func open(_ id: ID) {
        NSApp.setActivationPolicy(.regular)
        let window: NSWindow
        if let existing = windows[id] {
            window = existing
        } else {
            guard let container else { return }
            switch id {
            case .chats:
                window = makeWindow(
                    id: id, title: String(localized: "Chats"), size: NSSize(width: 1000, height: 660),
                    root: AnyView(ChatsWindowView().environment(container)))
            }
            window.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
            window.setAccessibilityIdentifier(id.rawValue)
            windows[id] = window
        }
        hidePanel?()
        if window.isMiniaturized { window.deminiaturize(nil) }
        // A window left over from a full-screen session would reappear stretched to
        // the screen without being in full screen; bring it back to a normal frame.
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        window.orderFrontRegardless()
        DispatchQueue.main.async {
            // Activate after the status menu has closed, once and only for a window that accepts key status.
            NSApp.activate(ignoringOtherApps: true)
            if window.canBecomeKey { window.makeKeyAndOrderFront(nil) }
        }
    }

    private func makeWindow(id: ID, title: String, size: NSSize, root: AnyView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            // Sidebar window with content under the toolbar.
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = title  // shown in the toolbar
        // AppKit ignores SwiftUI's minimum frame; avoid clipping.
        window.contentMinSize = NSSize(width: 560, height: 400)
        window.isReleasedWhenClosed = false
        // Normal window level; the status item brings it front.
        window.level = .normal
        // The green button gives the chat window a real full-screen space:
        // `.primary` lets it own the space instead of only joining one.
        window.collectionBehavior = [.fullScreenPrimary, .participatesInCycle, .managed]
        // Full-screen menu and window-menu entries stay available; the app is
        // an accessory, so the system needs an explicit hint that this window
        // supports a full-screen space.
        window.tabbingMode = .disallowed
        let hosting = NSHostingView(rootView: root)
        hosting.sceneBridgingOptions = [.toolbars]  // SwiftUI toolbar goes into this window
        hosting.sizingOptions = []  // keep the saved size
        window.contentView = hosting
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = false
        window.titlebarSeparatorStyle = .automatic
        window.delegate = self
        // Frame saved by window ID; drop other stale saved frames.
        let name = "MacOlama.\(id.rawValue)"
        window.layoutIfNeeded()  // first layout before restoring the frame
        // No toolbar display-mode menu; reapplied whenever SwiftUI sets the toolbar.
        toolbarObservations[id] = window.observe(\.toolbar, options: [.initial, .new]) { window, _ in
            MainActor.assumeIsolated {
                window.toolbar?.allowsDisplayModeCustomization = false
                window.toolbar?.allowsUserCustomization = false
                window.toolbar?.displayMode = .iconOnly
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            window.center()
        } else {
            let restored = window.setFrameUsingName(name) || window.setFrameUsingName("MacOlama.\(title)")
            if !restored || frameLooksFullScreen(window.frame) {
                // A frame saved while the window was full screen would come back as a
                // giant normal window; fall back to the default size, centered.
                if restored { window.setContentSize(size) }
                window.center()
            }
            window.setFrameAutosaveName(name)
            let defaults = UserDefaults.standard
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("NSWindow Frame MacOlama.") {
                if key != "NSWindow Frame \(name)" { defaults.removeObject(forKey: key) }
            }
        }
        return window
    }

    // A restored frame that fills a whole screen almost certainly came from a
    // full-screen session, not from a deliberately stretched window.
    private func frameLooksFullScreen(_ frame: NSRect) -> Bool {
        NSScreen.screens.contains { screen in
            let visible = screen.visibleFrame
            return frame.width >= visible.width && frame.height >= visible.height
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing a full-screen window would leave it in its full-screen space with a
        // screen-sized frame; the next open would show it stretched but not full screen.
        // Leave full screen first, hide after the animation settles.
        if sender.styleMask.contains(.fullScreen) {
            sender.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self, weak sender] in
                guard let sender else { return }
                sender.orderOut(nil)
                self?.dropActivationPolicyIfIdle(except: sender)
            }
            return false
        }
        sender.orderOut(nil)
        dropActivationPolicyIfIdle(except: sender)
        return false
    }

    // Back to accessory mode when the last regular window goes, so no Dock icon lingers.
    private func dropActivationPolicyIfIdle(except closing: NSWindow) {
        let others = NSApp.windows.filter { $0 !== closing && $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled) }
        if others.isEmpty {
            DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        }
    }

    // A window closed while in full screen saves the screen-sized frame under its
    // autosave name, and the next open restores that giant frame as a *normal*
    // window. Suspend autosaving while full screen so the last normal frame survives.
    func windowWillEnterFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let name = window.frameAutosaveName
        guard !name.isEmpty else { return }
        suspendedAutosave[ObjectIdentifier(window)] = name
        window.setFrameAutosaveName("")
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
            let name = suspendedAutosave.removeValue(forKey: ObjectIdentifier(window))
        else { return }
        window.setFrameAutosaveName(name)
    }

    private var suspendedAutosave: [ObjectIdentifier: NSWindow.FrameAutosaveName] = [:]
}

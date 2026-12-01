//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

// Single entry point for showing any app surface and raising it above other windows.
// Replaces the three separate show paths (WindowManager.open, QuickPanelController.show,
// the section shortcuts) with one idempotent call.
@MainActor
final class WindowPresenter {
    enum Surface {
        case chats
        case models
        case settings
        case about
        case panel
    }

    static let shared = WindowPresenter()
    private var container: AppContainer?
    // The panel is not a singleton: it belongs to the app delegate.
    private var panelController: QuickPanelController?

    func configure(container: AppContainer, panel: QuickPanelController? = nil) {
        self.container = container
        self.panelController = panel
    }

    // Shows the surface and brings it to the front.
    // A second call on an already-visible, already-key surface does nothing:
    // no reload, no flicker, no duplicate work.
    func present(_ surface: Surface, prefill: String? = nil) {
        guard let container else { return }
        // The section surfaces all live in the same chats window.
        switch surface {
        case .models: container.section = .models
        case .settings: container.section = .settings
        case .about: container.section = .about
        default: break
        }
        if surface == .panel {
            presentPanel(prefill: prefill)
        } else {
            presentChats()
        }
    }

    func togglePanel(prefill: String? = nil) {
        if panelController?.panelWindow?.isKeyWindow == true {
            panelController?.hide()
        } else {
            present(.panel, prefill: prefill)
        }
    }

    private func presentChats() {
        NSApp.setActivationPolicy(.regular)
        let window: NSWindow
        if let existing = WindowManager.shared.window(.chats) {
            window = existing
        } else {
            WindowManager.shared.open(.chats)
            return  // open() creates and shows; nothing more to do
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        if !window.isKeyWindow {
            NSApp.activate(ignoringOtherApps: true)
            if window.canBecomeKey { window.makeKeyAndOrderFront(nil) }
        }
    }

    private func presentPanel(prefill: String?) {
        guard let controller = panelController else { return }
        if let prefill, let container {
            // Prefill always lands in the current chat's draft, never in another chat's.
            if let id = container.session.currentChatID {
                container.draft(for: id).input = prefill
            } else {
                container.activeDraft.input = prefill
            }
        }
        if controller.panelWindow?.isVisible == true {
            // Already on screen: just make it key. Do not reload the chat.
            controller.panelWindow?.makeKey()
            return
        }
        controller.show()
    }
}

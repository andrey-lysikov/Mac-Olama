//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

// SpotlightComposer

/// AppKit draws the grey suffix above the real editor. The suffix is never part
/// of `text`, so it cannot accidentally be sent to a model or a chat.
struct SpotlightComposer: NSViewRepresentable {
    @Binding var text: String
    var completion: String
    var fontSize: CGFloat
    var isEnabled: Bool
    var focusToken: Int
    var onSubmit: () -> Void
    var onAcceptCompletion: () -> Void
    var onDismiss: () -> Void
    var onRevealChat: () -> Bool = { false }
    var onHeightChange: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero

        let field = SpotlightComposerTextView()
        field.setAccessibilityIdentifier("chat.composer")
        field.delegate = context.coordinator
        field.font = .systemFont(ofSize: fontSize)
        field.drawsBackground = false
        field.isRichText = false
        // Programmatic NSTextView does not always get undo wired up; make Cmd+Z work.
        field.allowsUndo = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.textContainerInset = NSSize(width: 2, height: 0)
        field.minSize = .zero
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.autoresizingMask = [.width]
        field.textContainer?.widthTracksTextView = true
        field.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        field.textContainer?.lineFragmentPadding = 0
        field.onSubmit = onSubmit
        field.onAcceptCompletion = onAcceptCompletion
        field.onDismiss = onDismiss
        field.onRevealChat = onRevealChat
        field.completion = completion
        field.string = text
        scroll.documentView = field
        DispatchQueue.main.async {
            context.coordinator.reportHeight(field)
            field.window?.makeFirstResponder(field)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let field = scroll.documentView as? SpotlightComposerTextView else { return }
        context.coordinator.parent = self
        if field.string != text {
            // External change (voice input, draft restore, clear after send). Assigning
            // `string` directly would drop the undo stack; go through the undo-aware
            // edit path instead, and keep the caret at the end.
            let range = NSRange(location: 0, length: (field.string as NSString).length)
            if field.shouldChangeText(in: range, replacementString: text) {
                field.textStorage?.replaceCharacters(in: range, with: text)
                field.didChangeText()
            }
            field.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        field.font = .systemFont(ofSize: fontSize)
        field.typingAttributes[.font] = field.font as Any
        field.completion = completion
        field.isEditable = isEnabled
        field.isSelectable = true
        field.onSubmit = onSubmit
        field.onAcceptCompletion = onAcceptCompletion
        field.onDismiss = onDismiss
        field.onRevealChat = onRevealChat
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
                field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
            }
        }
        context.coordinator.reportHeight(field)
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SpotlightComposer
        var focusToken: Int
        private var reportedHeight: CGFloat = 0

        init(_ parent: SpotlightComposer) {
            self.parent = parent
            self.focusToken = parent.focusToken
        }

        func textDidChange(_ notification: Notification) {
            guard let field = notification.object as? SpotlightComposerTextView else { return }
            parent.text = field.string
            field.needsDisplay = true
            reportHeight(field)
        }

        func reportHeight(_ field: SpotlightComposerTextView) {
            guard let layout = field.layoutManager, let container = field.textContainer else { return }
            layout.ensureLayout(for: container)
            let line = (field.font?.pointSize ?? 15) * 1.35
            let measured = ceil(layout.usedRect(for: container).height + field.textContainerInset.height * 2)
            // Six lines, as in the former SwiftUI field; the scroll view handles the rest.
            let height = min(max(measured, ceil(line)), ceil(line * 6))
            guard abs(height - reportedHeight) > 0.5 else { return }
            reportedHeight = height
            let callback = parent.onHeightChange
            DispatchQueue.main.async { callback(height) }
        }
    }
}

final class SpotlightComposerTextView: NSTextView {
    var completion = "" { didSet { needsDisplay = true } }
    var onSubmit: () -> Void = {}
    var onAcceptCompletion: () -> Void = {}
    var onDismiss: () -> Void = {}
    var onRevealChat: () -> Bool = { false }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !hasMarkedText(), [36, 76].contains(event.keyCode), flags.contains(.option) {
            insertNewline(nil)
            return
        }
        if !hasMarkedText(), [36, 76].contains(event.keyCode), !flags.contains(.shift) {
            onSubmit()
            return
        }
        if event.keyCode == 48, !completion.isEmpty {
            onAcceptCompletion()
            return
        }
        if event.keyCode == 124, !completion.isEmpty, selectedRange().location == (string as NSString).length {
            onAcceptCompletion()
            return
        }
        if event.keyCode == 126, flags.intersection([.command, .option, .control, .shift]).isEmpty, onRevealChat() {
            return
        }
        if event.keyCode == 53 {
            onDismiss()
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !string.isEmpty, !completion.isEmpty, let layout = layoutManager, let container = textContainer else { return }
        layout.ensureLayout(for: container)
        let characterIndex = (string as NSString).length
        let glyphIndex = layout.glyphIndexForCharacter(at: characterIndex)
        guard glyphIndex <= layout.numberOfGlyphs, layout.numberOfGlyphs > 0 else { return }
        let point: NSPoint
        if glyphIndex < layout.numberOfGlyphs {
            let location = layout.location(forGlyphAt: glyphIndex)
            let line = layout.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            point = NSPoint(
                x: line.origin.x + location.x + textContainerInset.width,
                y: line.origin.y + textContainerInset.height
            )
        } else {
            // The insertion point after the last glyph is not itself a glyph.
            // Using the last glyph's rectangle avoids an out-of-bounds AppKit call.
            let last = layout.boundingRect(
                forGlyphRange: NSRange(location: layout.numberOfGlyphs - 1, length: 1), in: container)
            point = NSPoint(x: last.maxX + textContainerInset.width, y: last.minY + textContainerInset.height)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font as Any, .foregroundColor: NSColor.placeholderTextColor,
        ]
        (completion as NSString).draw(at: point, withAttributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SymbolButton: View {
    let symbol: String
    let help: String
    var role: ButtonRole?
    var size: CGFloat = 14
    var style = AnyShapeStyle(.secondary)
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(style)
        .accessibilityLabel(help)
    }
}

struct ContextPermissionControl: View {
    let used: Int
    let limit: Int?
    let modelName: String
    let mode: PermissionMode
    let compacting: Bool
    let canCompact: Bool
    let isEnabled: Bool
    let onMode: (PermissionMode) -> Void
    let onCompact: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Fast tooltip: a hover popover instead of the system's multi-second .help delay.
    @State private var hovering = false
    @State private var showTip = false
    @State private var tipTask: Task<Void, Never>?

    private var fraction: Double {
        guard let limit, limit > 0 else { return 0 }
        return min(max(Double(used) / Double(limit), 0), 1)
    }

    private var percentage: Int { Int((fraction * 100).rounded()) }

    private var color: AnyShapeStyle {
        if let limit, used >= limit { return AnyShapeStyle(.red) }
        if fraction >= 0.9 { return AnyShapeStyle(.orange) }
        return AnyShapeStyle(Color.accentColor)
    }

    // Totals over the chat's assistant messages, shown in the tooltip.
    struct TokenTotals: Sendable, Equatable {
        var read = 0, written = 0, cached = 0, requests = 0
        var isEmpty: Bool { read == 0 && written == 0 && cached == 0 }

        init() {}

        init(messages: [Message]) {
            for message in messages where message.role == .assistant {
                guard let prompt = message.promptTokens else { continue }
                read += prompt
                cached += min(message.cachedTokens ?? 0, prompt)
                written += message.outputTokens ?? message.completionTokens ?? 0
                requests += 1
            }
        }
    }
    let totals: TokenTotals

    private var details: String {
        var lines = [String(localized: "Model: \(modelName)", table: "Chat"), String(localized: "Context used: \(used.formatted()) tokens", table: "Chat")]
        if let limit {
            lines.append(String(localized: "Context size: \(limit.formatted()) tokens", table: "Chat"))
            lines.append(String(localized: "Context left: \(max(limit - used, 0).formatted()) tokens", table: "Chat"))
        } else {
            lines.append(String(localized: "Context size is unknown", table: "Chat"))
        }
        if !totals.isEmpty {
            let fresh = totals.read - totals.cached
            lines.append("")
            lines.append(String(localized: "Chat totals (\(totals.requests) requests):", table: "Chat"))
            lines.append(String(localized: "Read: \(ChatMessageView.compact(fresh)) tokens", table: "Chat"))
            lines.append(String(localized: "Written: \(ChatMessageView.compact(totals.written)) tokens", table: "Chat"))
            lines.append(String(localized: "From cache: \(ChatMessageView.compact(totals.cached)) tokens", table: "Chat"))
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        Button(action: openMenu) {
            Group {
                if compacting {
                    WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                        .accessibilityIdentifier("chat.compacting")
                } else {
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 4)
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .butt))
                            .rotationEffect(.degrees(-90))
                            Text(verbatim: percentage == 100 ? "XX" : "\(percentage)")
                            .font(.system(size: 7, weight: .medium)).monospacedDigit()
                            .frame(width: 14)
                    }
                }
            }
            .frame(width: 19, height: 19)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 24, height: 24)
        .fixedSize()
        .overlay { ContextMenuRightClick(action: openMenu) }
        .onHover { inside in
            hovering = inside
            tipTask?.cancel()
            if inside {
                // 0.25 s instead of the ~2 s the system tooltip makes you wait.
                tipTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, hovering else { return }
                    showTip = true
                }
            } else {
                showTip = false
            }
        }
        .popover(isPresented: $showTip, arrowEdge: .bottom) {
            Text(details).font(.callout).foregroundStyle(.primary)
                .padding(10).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 280)
                .accessibilityIdentifier("chat.contextTooltip")
        }
        .accessibilityLabel(details)
        .accessibilityValue(compacting ? "Compacting" : mode.title)
        .accessibilityIdentifier("chat.contextControl")
    }

    private func openMenu() {
        let target = ContextPermissionMenuTarget(onMode: onMode, onCompact: onCompact)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in PermissionMode.allCases {
            let entry = NSMenuItem(title: item.title, action: #selector(ContextPermissionMenuTarget.chooseMode(_:)), keyEquivalent: "")
            entry.target = target
            entry.representedObject = item.rawValue
            entry.state = item == mode ? .on : .off
            entry.isEnabled = isEnabled
            entry.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.title)
            if #available(macOS 27.0, *) { entry.preferredImageVisibility = .visible }
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let compactItem = NSMenuItem(
            title: String(localized: "Compact Chat", table: "Chat"), action: #selector(ContextPermissionMenuTarget.compactChat), keyEquivalent: "")
        compactItem.target = target
        compactItem.isEnabled = canCompact
        compactItem.image = NSImage(systemSymbolName: "rectangle.compress.vertical", accessibilityDescription: compactItem.title)
        if #available(macOS 27.0, *) { compactItem.preferredImageVisibility = .visible }
        menu.addItem(compactItem)
        guard let event = NSApp.currentEvent, let view = event.window?.contentView else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
}

private struct ContextMenuRightClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> ClickView {
        let view = ClickView()
        view.action = action
        return view
    }

    func updateNSView(_ view: ClickView, context: Context) {
        view.action = action
    }

    final class ClickView: NSView {
        var action: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            switch NSApp.currentEvent?.type {
            case .rightMouseDown, .mouseMoved, .mouseEntered: self
            default: nil
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            MainActor.assumeIsolated { action?() }
        }
    }
}

@MainActor
private final class ContextPermissionMenuTarget: NSObject {
    let onMode: (PermissionMode) -> Void
    let onCompact: () -> Void

    init(onMode: @escaping (PermissionMode) -> Void, onCompact: @escaping () -> Void) {
        self.onMode = onMode
        self.onCompact = onCompact
    }

    @objc func chooseMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PermissionMode(rawValue: raw) else { return }
        onMode(mode)
    }

    @objc func compactChat() { onCompact() }
}

struct CompactionSuggestionView: View {
    // Context fill fraction at which compaction is suggested; also shown in the message.
    static let threshold: Double = 0.4

    private var thresholdText: String {
        Self.threshold.formatted(.percent.precision(.fractionLength(0)))
    }

    // True when even a compacted summary would not fit: compacting is not offered.
    var tooBigToCompact = false
    let onCompact: () -> Void
    let onNewChat: () -> Void
    let onDismiss: () -> Void
    let onDisable: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(
                tooBigToCompact
                    ? String(localized: "This conversation no longer fits the chosen model, even compacted. Start a new chat?", table: "Chat")
                    : String(localized: "Context is at least \(thresholdText) full. Compact it before sending?", table: "Chat"),
                systemImage: "rectangle.compress.vertical")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    primaryActions
                    Spacer(minLength: 0)
                    disableButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        primaryActions
                        Spacer(minLength: 0)
                    }
                    disableButton
                }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 14)
    }

    @ViewBuilder
    private var primaryActions: some View {
        if !tooBigToCompact {
            Button(String(localized: "Compact", table: "Chat"), action: onCompact)
                .buttonStyle(.glass)
        }
        Button(String(localized: "New Chat", table: "Chat"), action: onNewChat)
            .buttonStyle(.glass)
        Button(String(localized: "Not Now", table: "Chat"), action: onDismiss)
            .buttonStyle(.glass)
    }

    private var disableButton: some View {
        Button(String(localized: "Don't Ask Again for This Chat", table: "Chat"), action: onDisable)
            .buttonStyle(.glass)
    }
}

// CopyButton

struct CopyButton: View {
    let text: String

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } label: {
            Image(systemName: "doc.on.doc")
        }
    }
}

// Attachment chips

struct DocumentChip: View {
    let name: String
    var onPreview: (() -> Void)?
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Label(name, systemImage: "doc.text").lineLimit(1)
            if let onPreview {
                Button(action: onPreview) {
                    Image(systemName: "eye")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Preview", table: "Chat"))
                .accessibilityIdentifier("document.preview")
            }
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Remove", table: "Chat"))
            }
        }
        .font(.caption).padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct AttachmentThumbnail: View {
    let image: NSImage
    let side: CGFloat
    var onPreview: (() -> Void)?
    var onRemove: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(nsImage: image).resizable().scaledToFill()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            // The eye sits in the center and opens the preview.
            if let onPreview, hovering {
                Button(action: onPreview) {
                    Image(systemName: "eye").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white).padding(6).background(.black.opacity(0.55), in: Circle())
                }
                .buttonStyle(.plain)
                .frame(width: side, height: side)
                .accessibilityLabel(String(localized: "Preview", table: "Chat"))
                .accessibilityIdentifier("image.preview")
            }
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(.plain).offset(x: 4, y: -4)
                .accessibilityLabel(String(localized: "Remove", table: "Chat"))
                .accessibilityIdentifier("image.remove")
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

// Pending attachment previews (the composer row)

struct ImagePreviewPopover: View {
    let image: NSImage
    @Binding var isPresented: Bool

    var body: some View {
        Image(nsImage: image).resizable().scaledToFit()
            .frame(width: size.width, height: size.height)
            .accessibilityIdentifier("image.previewPopover")
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { isPresented = false }
            .contextMenu {
                Button(String(localized: "Copy Image", table: "Chat")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                }
            }
            .onDrag { NSItemProvider(object: image) }
            .padding(8)
    }

    private var size: CGSize {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        guard image.size.width > 0, image.size.height > 0 else { return CGSize(width: 320, height: 320) }
        let scale = min(1, screen.width * 0.6 / image.size.width, screen.height * 0.7 / image.size.height)
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }
}

struct DocumentPreviewPopover: View {
    let document: DocumentInput
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(document.name, systemImage: "doc.text").font(.headline).lineLimit(1)
                Spacer()
                Button { isPresented = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Close", table: "Chat"))
            }
            Divider()
            ScrollView {
                Text(document.text.isEmpty ? String(localized: "The document is empty.", table: "Chat") : document.text)
                    .font(.system(size: 12)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 420, height: 360)
        .accessibilityIdentifier("document.previewPopover")
    }
}

// ZoomableThumbnail

struct ZoomableThumbnail: View {
    let image: NSImage
    let side: CGFloat
    @State private var hovering = false
    @State private var zoomed = false

    var body: some View {
        AttachmentThumbnail(image: image, side: side)
            .overlay(alignment: .bottomTrailing) {
                if hovering {
                    Button {
                        zoomed = true
                    } label: {
                        Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white).padding(5).background(.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(.plain).padding(4)
                    .accessibilityLabel(String(localized: "Enlarge", table: "Chat"))
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(count: 2) { zoomed = true }
            .contextMenu { copyButton }
            .onDrag { NSItemProvider(object: image) }
            .popover(isPresented: $zoomed) {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(width: zoomedSize.width, height: zoomedSize.height)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { zoomed = false }
                    .contextMenu { copyButton }
                    .onDrag { NSItemProvider(object: image) }
                    .padding(8)
            }
    }

    private var copyButton: some View {
        Button(String(localized: "Copy Image", table: "Chat")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
        }
    }

    private var zoomedSize: CGSize {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        let size = image.size
        guard size.width > 0, size.height > 0 else { return CGSize(width: 320, height: 320) }
        let scale = min(1, screen.width * 0.6 / size.width, screen.height * 0.7 / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

// ChoiceMenu

struct ChoiceMenu<Item: Hashable, Row: View, Footer: View, MenuLabel: View>: View {
    let items: [Item]
    let choose: (Item) -> Void
    let isEnabled: (Item) -> Bool
    let row: (Item) -> Row
    let footer: Footer
    let label: MenuLabel

    init(
        items: [Item], choose: @escaping (Item) -> Void,
        isEnabled: @escaping (Item) -> Bool = { _ in true },
        @ViewBuilder row: @escaping (Item) -> Row, @ViewBuilder footer: () -> Footer,
        @ViewBuilder label: () -> MenuLabel
    ) {
        self.items = items
        self.choose = choose
        self.isEnabled = isEnabled
        self.row = row
        self.footer = footer()
        self.label = label()
    }

    var body: some View {
        Menu {
            ForEach(items, id: \.self) { item in
                Button { choose(item) } label: { row(item) }
                    .disabled(!isEnabled(item))
            }
            footer
        } label: {
            HStack(spacing: 6) {
                label
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .glassMenu()
        }
        .menuStyle(.borderlessButton)
        .buttonStyle(.plain)
        .controlSize(.small)
    }
}

extension ChoiceMenu where Footer == EmptyView {
    init(
        items: [Item], choose: @escaping (Item) -> Void,
        isEnabled: @escaping (Item) -> Bool = { _ in true },
        @ViewBuilder row: @escaping (Item) -> Row, @ViewBuilder label: () -> MenuLabel
    ) {
        self.init(items: items, choose: choose, isEnabled: isEnabled, row: row, footer: { EmptyView() }, label: label)
    }
}

@MainActor
enum AttachmentPreviewBindings {
    static func image(
        _ image: ConversationStreamCoordinator.PendingImage,
        selection: Binding<ConversationStreamCoordinator.PendingImage?>
    ) -> Binding<Bool> {
        Binding(
            get: { selection.wrappedValue?.id == image.id },
            set: { if !$0, selection.wrappedValue?.id == image.id { selection.wrappedValue = nil } })
    }

    static func document(_ document: DocumentInput, selection: Binding<DocumentInput?>) -> Binding<Bool> {
        Binding(
            get: { selection.wrappedValue?.name == document.name },
            set: { if !$0, selection.wrappedValue?.name == document.name { selection.wrappedValue = nil } })
    }
}

// Attachment drop

enum AttachableTypes {
    static let documents: [UTType] = [.pdf, .text, .sourceCode, .json, .rtf]
}

private struct AttachmentDropModifier: ViewModifier {
    var acceptsImages = true
    let onFile: @MainActor (URL) -> Void
    let onWeb: @MainActor (URL) -> Void
    let onImage: @MainActor (NSImage) -> Void

    func body(content: Content) -> some View {
        content.onDrop(of: [.fileURL, .url, .image], isTargeted: nil) { providers in
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                        guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                        Task { @MainActor in onFile(url) }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                        guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isWebURL
                        else { return }
                        Task { @MainActor in onWeb(url) }
                    }
                } else if acceptsImages, provider.canLoadObject(ofClass: NSImage.self) {
                    _ = provider.loadObject(ofClass: NSImage.self) { image, _ in
                        guard let image = image as? NSImage else { return }
                        Task { @MainActor in onImage(image) }
                    }
                }
            }
            return true
        }
    }
}

extension View {
    func attachmentDrop(
        acceptsImages: Bool = true,
        onFile: @escaping @MainActor (URL) -> Void,
        onWeb: @escaping @MainActor (URL) -> Void,
        onImage: @escaping @MainActor (NSImage) -> Void
    ) -> some View {
        modifier(AttachmentDropModifier(acceptsImages: acceptsImages, onFile: onFile, onWeb: onWeb, onImage: onImage))
    }

    func focusOnNewAttachment(count: Int, focus: @escaping @MainActor () -> Void) -> some View {
        onChange(of: count) { old, new in
            guard new > old else { return }
            focus()
        }
    }

    func glassCard(radius: CGFloat = 22) -> some View {
        glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    func searchCapsule() -> some View {
        padding(.horizontal, 12).frame(height: 38).glassEffect(.regular.interactive(), in: Capsule())
    }

    func glassMenu(width: CGFloat? = nil) -> some View {
        padding(.horizontal, 12)
            .frame(width: width.map { max(0, $0 - 24) })
            .frame(minHeight: 30)
            .glassEffect(.regular.interactive(), in: Capsule())
            .contentShape(Capsule())
    }

    // A text field in the Liquid Glass style: no border, a glass background.
    func glassField() -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// Byte counts

extension Int64 {
    var fileSizeText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
    var memorySizeText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .memory) }
}

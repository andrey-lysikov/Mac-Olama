//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// QuickPanelView

struct QuickPanelView: View {
    @Bindable var viewModel: QuickPanelViewModel
    var onClose: () -> Void
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var onMakeKey: () -> Void = {}
    var onChooseFiles: () -> Void = {}
    @Environment(AppContainer.self) private var container
    @State private var controlsHeight: CGFloat = 52
    @State private var previewedImage: ConversationStreamCoordinator.PendingImage?
    @State private var previewedDocument: DocumentInput?
    @FocusState private var inputFocused: Bool
    @State private var composerHeight: CGFloat = 24

    var body: some View {
        // Transcript above, newest exchange right over the field.
        VStack(spacing: 0) {
            if viewModel.isLoadingChat {
                Text(String(localized: "Loading…", table: "Chat"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                Divider().padding(.horizontal, 12)
            } else if hasTranscript {
                // Its own view: it does not read `input`, so typing never re-renders the transcript.
                PanelTranscript(viewModel: viewModel, controlsHeight: controlsHeight)
                Divider().padding(.horizontal, 12)
            }
            VStack(spacing: 0) {
                // Questions asked while the model works stay pinned over the field until their turn comes.
                if !viewModel.queuedQuestions.isEmpty {
                    QueuedQuestionsView(
                        questions: viewModel.queuedQuestions, onRemove: viewModel.removeQueued, onSendNow: viewModel.sendQueuedNow)
                        .padding(.horizontal, 16).padding(.top, 10)
                }
                if viewModel.compactionSuggestionChatID != nil {
                    CompactionSuggestionView(
                        tooBigToCompact: viewModel.contextSuggestion == .needsNewChat,
                        onCompact: viewModel.compactSuggestedChat,
                        onNewChat: { viewModel.clear() },
                        onDismiss: { viewModel.dismissCompactionSuggestion() },
                        onDisable: { viewModel.dismissCompactionSuggestion(permanently: true) })
                        .padding(.horizontal, 16).padding(.top, 10)
                }
                if !viewModel.pendingImages.isEmpty || !viewModel.pendingDocuments.isEmpty { attachmentsRow }
                if let run = viewModel.commandRun {
                    SpotlightCommandRunView(run: run, viewModel: viewModel)
                        .padding(.horizontal, 16).padding(.top, 8)
                }
                if viewModel.hasSpotlightResult {
                    SpotlightResultView(viewModel: viewModel)
                        .padding(.horizontal, 16).padding(.top, 8)
                }
                inputRow
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                controlsHeight = $0
            }
        }
        // Measure at the content's own height so the panel grows.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            onHeightChange($0)
        }
        // Width comes from the window; if short, the transcript is cut, never the field.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        // Also dropped by the hosting view's `safeAreaRegions`.
        .ignoresSafeArea()
        // Empty areas drag the panel.
        .background { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
        // Nothing draws past the rounded panel, whatever a reply contains.
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        // Liquid Glass (macOS 26): system material, tint and light/dark follow the OS automatically.
        .glassCard(radius: 20)
        .attachmentDrop(
            acceptsImages: viewModel.canAttachImages,
            onFile: { viewModel.attach(fileURL: $0) },
            onWeb: { viewModel.attach(webURL: $0) },
            onImage: { viewModel.attach(image: $0) }
        )
        .onAppear { inputFocused = true }
        .onChange(of: viewModel.focusToken) { _, _ in
            inputFocused = true
            FieldCaret.moveToEnd()
        }
        // A result disappears as soon as its feature or the whole mode is switched off.
        .onChange(of: container.settings.spotlightModeEnabled) { _, _ in viewModel.refreshSpotlight() }
        .onChange(of: container.settings.spotlightAppsEnabled) { _, _ in viewModel.refreshSpotlight() }
        .onChange(of: container.settings.spotlightCommandsEnabled) { _, _ in viewModel.refreshSpotlight() }
        .onChange(of: container.settings.spotlightCalculatorEnabled) { _, _ in viewModel.refreshSpotlight() }
        .onChange(of: container.settings.spotlightConvertersEnabled) { _, _ in viewModel.refreshSpotlight() }
        .onChange(of: container.settings.spotlightCurrencyEnabled) { _, _ in viewModel.refreshSpotlight() }
        .onChange(of: container.settings.spotlightCurrency) { _, _ in viewModel.refreshSpotlight() }
        .onChange(of: container.spotlightApps.applications) { _, _ in viewModel.refreshSpotlight() }
        .onChange(of: container.spotlightCommands.commands) { _, _ in viewModel.refreshSpotlight() }
        .focusOnNewAttachment(count: viewModel.pendingImages.count + viewModel.pendingDocuments.count) {
            onMakeKey()
            inputFocused = true
            FieldCaret.moveToEnd()
        }
        .onKeyPress(.escape) {
            if viewModel.hasSpotlightResult {
                viewModel.dismissSpotlight()
            } else { onClose() }
            return .handled
        }
    }

    private var hasTranscript: Bool {
        // Coarse state only: reading the streaming text here would re-render the whole panel.
        !viewModel.messages.isEmpty || viewModel.isGenerating || viewModel.errorMessage != nil
    }

    // Input

    private var inputRow: some View {
        HStack(alignment: .center, spacing: 10) {
            // New chat button, styled like the chats window's.
            Button(action: viewModel.clear) {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.plain).font(.system(size: 16)).foregroundStyle(.secondary)
            .keyboardShortcut("k", modifiers: .command)
            .disabled(viewModel.messages.isEmpty && !viewModel.isGenerating && viewModel.input.isEmpty)
            .accessibilityIdentifier("panel.new")
            if container.settings.voiceInputEnabled {
                VoiceInputButton(text: $viewModel.input, disabled: viewModel.isGenerating) { viewModel.send() }
                    .buttonStyle(.plain).font(.system(size: 16)).foregroundStyle(.secondary)
            }
            // Documents work with any model, images only with a VLM (the dialog offers them then).
            Button(action: onChooseFiles) {
                Image(systemName: "paperclip")
            }
            .buttonStyle(.plain).font(.system(size: 16)).foregroundStyle(.secondary)
            SpotlightComposer(
                text: $viewModel.input,
                completion: viewModel.spotlightCompletion,
                fontSize: container.settings.chatFontSize + 2,
                isEnabled: !viewModel.quotaBlocked || viewModel.hasSpotlightResult || viewModel.commandIsRunning,
                focusToken: viewModel.focusToken,
                onSubmit: viewModel.send,
                onAcceptCompletion: viewModel.acceptSpotlightCompletion,
                onDismiss: {
                    if viewModel.hasSpotlightResult { viewModel.dismissSpotlight() } else { onClose() }
                },
                onRevealChat: viewModel.revealChatFromKeyboard,
                onHeightChange: { composerHeight = $0 }
            )
            .frame(height: composerHeight)
            .padding(.horizontal, 8).padding(.vertical, 8)
            HStack(spacing: 12) {
                modelPicker
                ContextPermissionControl(
                    used: viewModel.contextUsed, limit: viewModel.contextLimit,
                    modelName: viewModel.activeModel?.name ?? String(localized: "No model", table: "Chat"),
                    mode: viewModel.chat.map { container.permissionMode(for: $0.id) } ?? .ask,
                    compacting: viewModel.compacting,
                    canCompact: viewModel.chat != nil && !viewModel.isGenerating && !viewModel.messages.isEmpty
                        && !viewModel.compacting,
                    isEnabled: viewModel.chat != nil,
                    onMode: { mode in
                        guard let chatID = viewModel.chat?.id else { return }
                        container.setPermissionMode(mode, for: chatID)
                    },
                    onCompact: viewModel.compact,
                    totals: .init(messages: viewModel.messages))
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize()
            .layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var modelPicker: some View {
        // No check mark: the label already shows the model.
        Menu {
            ForEach(container.models, id: \.self) { m in
                Button {
                    container.chooseModel(m, chatID: viewModel.chat?.id)
                } label: {
                    Label {
                        Text(verbatim: m.name)
                    } icon: {
                        ModelIcons.shared.image(for: m, quotaExhausted: container.isQuotaExhausted(m))
                            .foregroundStyle(container.isQuotaExhausted(m) ? AnyShapeStyle(.red) : container.isAvailable(m) ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    }
                    .labelStyle(.titleAndIcon)  // macOS 26 menus hide icons otherwise
                }
                // A model whose window cannot hold this chat is not a choice for it.
                .disabled(
                    !container.isAvailable(m)
                        || (container.contextTokens(for: m).map { viewModel.contextUsed > $0 } ?? false))
            }
            if container.models.isEmpty {
                Button(String(localized: "Model Library…", table: "Chat")) { WindowManager.shared.openModels() }
            }
        } label: {
            if let model = viewModel.activeModel {
                Label {
                    Text(verbatim: model.compactName).font(.callout).lineLimit(1).truncationMode(.middle)
                } icon: {
                    ModelIcons.shared.image(for: model, quotaExhausted: container.isQuotaExhausted(model))
                        .foregroundStyle(container.isQuotaExhausted(model) ? AnyShapeStyle(.red) : container.isAvailable(model) ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                }
                .foregroundStyle(container.isAvailable(model) ? .primary : .tertiary)
            } else {
                Text(String(localized: "No model", table: "Chat")).font(.callout)
            }
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: 160)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(viewModel.isGenerating)
        .accessibilityIdentifier("chat.modelPicker")
    }

    private var attachmentsRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(viewModel.pendingImages) { img in
                    AttachmentThumbnail(
                        image: img.thumbnail, side: 56,
                        onPreview: { previewedImage = img },
                        onRemove: { viewModel.removeImage(img.id) }
                    )
                    .popover(isPresented: AttachmentPreviewBindings.image(img, selection: $previewedImage)) {
                        ImagePreviewPopover(image: img.thumbnail, isPresented: AttachmentPreviewBindings.image(img, selection: $previewedImage))
                    }
                }
                ForEach(viewModel.pendingDocuments, id: \.name) { doc in
                    DocumentChip(
                        name: doc.name,
                        onPreview: { previewedDocument = doc },
                        onRemove: { viewModel.removeDocument(doc.name) }
                    )
                    .popover(isPresented: AttachmentPreviewBindings.document(doc, selection: $previewedDocument)) {
                        DocumentPreviewPopover(document: doc, isPresented: AttachmentPreviewBindings.document(doc, selection: $previewedDocument))
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 10)
        }
    }

}

// SpotlightResultView

private struct SpotlightResultView: View {
    @Bindable var viewModel: QuickPanelViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            if let command = viewModel.spotlightCommand {
                Image(systemName: command.mode == .terminal ? "terminal" : "return")
                    .font(.system(size: 22)).foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(command.input).font(.system(size: 15, weight: .medium, design: .monospaced)).lineLimit(1)
                    if viewModel.spotlightIsLaunching {
                        Text(String(localized: "Opening Terminal…", table: "Chat"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(command.mode == .terminal
                            ? String(localized: "Enter to run in Terminal", table: "Chat")
                            : String(localized: "Enter to run here", table: "Chat"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if let app = viewModel.spotlightApplication {
                Image(nsImage: app.icon)
                    .resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.system(size: 15, weight: .medium)).lineLimit(1)
                    if viewModel.spotlightIsLaunching {
                        HStack(spacing: 6) {
                            WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                            Text(String(localized: "Launching…", table: "Chat"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(String(localized: "Enter to open · Tab to complete", table: "Chat"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if viewModel.spotlightIsLoading {
                WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                Text(String(localized: "Getting Bank of Russia rates…", table: "Chat"))
                    .font(.callout).foregroundStyle(.secondary)
            } else if let error = viewModel.spotlightFailure {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(error).font(.callout).foregroundStyle(.secondary)
            } else if let result = viewModel.spotlightResult {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(viewModel.spotlightAmount ?? "")
                            .foregroundStyle(.secondary).lineLimit(1)
                        Text(verbatim: "=").foregroundStyle(.secondary)
                        Text(result).font(.system(size: 20, weight: .semibold)).lineLimit(1)
                    }
                    Text(viewModel.spotlightSource ?? String(localized: "Enter to copy the result", table: "Chat"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button {
                    _ = viewModel.performSpotlight()
                } label: {
                    Image(systemName: viewModel.showsSpotlightCopied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.plain)
                .foregroundStyle(viewModel.showsSpotlightCopied ? Color.green : Color.secondary)
                .help(String(localized: "Copy result", table: "Chat"))
            }
            if viewModel.spotlightCommand != nil || viewModel.spotlightApplication != nil || viewModel.spotlightIsLoading || viewModel.spotlightFailure != nil {
                Spacer(minLength: 0)
            }
            if viewModel.showsSpotlightCopied {
                Text(String(localized: "Copied", table: "Chat"))
                    .font(.caption).foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityIdentifier("spotlight.result")
        .onTapGesture {
            if viewModel.spotlightResult != nil { _ = viewModel.performSpotlight() }
        }
    }
}

// SpotlightCommandRunView

private struct SpotlightCommandRunView: View {
    let run: SpotlightCommandRun
    @Bindable var viewModel: QuickPanelViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "terminal").foregroundStyle(.secondary)
                Text(run.command)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                if run.isRunning {
                    WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                    Button(action: viewModel.stopSpotlightCommand) {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(String(localized: "Stop command", table: "Chat"))
                    .accessibilityIdentifier("spotlight.command.stop")
                } else {
                    Button(action: viewModel.dismissSpotlightCommand) {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(String(localized: "Dismiss command result", table: "Chat"))
                    .accessibilityIdentifier("spotlight.command.dismiss")
                }
            }
            Group {
                if run.isRunning {
                    Text(String(localized: "Running · Enter sends a line to stdin", table: "Chat"))
                        .foregroundStyle(.secondary)
                } else {
                    switch run.status {
                    case .finished(let status):
                        Text(String(localized: "Finished · Exit code \(status)", table: "Chat"))
                    case .failed(let error):
                        Text(error)
                    case .running:
                        EmptyView()
                    }
                }
            }
            .font(.caption)
            if !run.output.isEmpty || !run.isRunning {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(run.output.isEmpty ? String(localized: "No output", table: "Chat") : run.output)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(run.output.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(8)
                            .id("command-output")
                    }
                    .frame(maxHeight: 220)
                    .background(.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onChange(of: run.output, initial: true) { _, _ in
                        proxy.scrollTo("command-output", anchor: .bottom)
                    }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("spotlight.command.result")
    }
}

// PanelTranscript

// The panel's transcript, split out of `QuickPanelView` so typing never re-renders the message list.
private struct PanelTranscript: View {
    @Bindable var viewModel: QuickPanelViewModel
    var controlsHeight: CGFloat
    @State private var transcriptHeight: CGFloat = 0
    @State private var historyLimit = 30
    // Derived once per `messages` change; streaming ticks must not recompute them.
    @State private var exchanges: [[Message]] = []
    @State private var maps: [UUID: [TranscriptMap]] = [:]

    private func rebuildDerived() {
        var groups: [[Message]] = []
        for message in viewModel.messages {
            if ToolApprovalRecord.isApproval(message) {
                groups.append([message])
            } else if message.role != .system && message.role != .tool {
                if message.role == .user || groups.isEmpty { groups.append([message]) } else { groups[groups.count - 1].append(message) }
            }
        }
        exchanges = groups
        maps = TranscriptMaps.byAnswer(viewModel.messages)
    }

    private func isStreamedPlaceholder(_ message: Message) -> Bool {
        viewModel.isGenerating && message.id == viewModel.messages.last?.id && message.role == .assistant && message.toolCalls.isEmpty
    }

    var body: some View {
        // Only the tail is rendered; scrolling to the top pulls in older exchanges.
        let shown = exchanges.suffix(historyLimit)
        return ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // The summary replaces the older history for the model; a divider marks the cut for the reader.
                let compactedIndex = viewModel.chat?.compactedAt.flatMap { cut in
                    exchanges.firstIndex { exchange in exchange.contains { $0.createdAt > cut } }
                }
                ForEach(Array(shown.enumerated()), id: \.offset) { index, exchange in
                    if index == compactedIndex {
                        CompactionDivider()
                    } else if index > 0 { Divider() }
                    ForEach(Array(exchange.enumerated()), id: \.element.id) { position, message in
                        TranscriptRow(
                            message: message, position: position, context: exchange,
                            isStreamedPlaceholder: isStreamedPlaceholder(message),
                            thoughtSeconds: viewModel.thoughtSeconds[message.id]
                        ) { message, summary in
                            MessageView(message: message, summary: summary, maps: maps[message.id] ?? [])
                        }
                        if let chatID = viewModel.chat?.id {
                            LiveToolSteps(chatID: chatID, messageID: message.id)
                        }
                    }
                }
                // Its own view: streaming ticks update the tail, not this message list.
                PanelStreamTail(viewModel: viewModel)
            }
            // Top inset clears the rounded glass edge.
            .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 12)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                transcriptHeight = $0
            }
            .scrollTargetLayout()
        }
        // Follow the end while the user has not scrolled up.
        .followsTranscriptEnd(jumpOn: viewModel.transcriptToken) {
            guard historyLimit < exchanges.count else { return }
            // Keep the exchange that was on screen in place after older ones arrive above it.
            let anchor = shown.first?.first?.id
            historyLimit += 30
            DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .top) }
        }
        // Grows with the text up to the panel's limit, then scrolls.
        .frame(height: min(max(transcriptHeight, 1), max(viewModel.heightLimit - controlsHeight - 1, 64)))
        }
        .onAppear { rebuildDerived() }
        .onChange(of: viewModel.messages) { _, _ in rebuildDerived() }
        .onChange(of: viewModel.chat?.id) { _, _ in historyLimit = 30 }
    }
}

// PanelStreamTail

// The panel's live tail: progress, approvals, errors and the streaming reply; ticks touch it alone.
private struct PanelStreamTail: View {
    @Bindable var viewModel: QuickPanelViewModel
    @Environment(AppContainer.self) private var container

    var body: some View {
        TranscriptTail(
            progress: viewModel.progress, engineState: viewModel.engineState,
            // A persisted failure shows here too, with the retry button.
            errorMessage: viewModel.errorMessage ?? viewModel.messages.last?.failure,
            approvals: NotificationService.shared.approvals(for: viewModel.chat?.id),
            onRetry: { viewModel.retryFailed() }
        ) {
            // While the model's thinking is shown, the raw stream goes in and the view splits it.
            let thinkingShown = viewModel.activeModel.map { container.showsReasoning(modelID: $0.id) } ?? false
            let visible = viewModel.visibleStreamingText
            if !visible.isEmpty || (thinkingShown && !viewModel.streamingText.isEmpty) {
                MessageView(
                    message: Message(
                        chatID: UUID(), role: .assistant,
                        text: thinkingShown ? viewModel.streamingText : visible, isPartial: true,
                        modelID: thinkingShown ? viewModel.activeModel?.id : nil))
            }
        }
    }
}

// FieldCaret

@MainActor
enum FieldCaret {
    static func moveToEnd() {
        Task { @MainActor in (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil) }
    }
}

@MainActor
private enum AttachmentImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    static func image(for attachment: Attachment, directory: URL) -> NSImage? {
        let key = attachment.sha256 as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let url = directory.appendingPathComponent(attachment.relativePath)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let result = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        cache.setObject(result, forKey: key)
        return result
    }
}

// AttachmentStrip

struct AttachmentStrip: View {
    let attachments: [Attachment]
    @Environment(AppContainer.self) private var container

    var body: some View {
        if !attachments.isEmpty {
            HStack(spacing: 6) {
                ForEach(attachments) { att in
                    if att.kind == .document {
                        DocumentChip(name: att.displayName ?? "file")
                    } else if let image = AttachmentImageCache.image(for: att, directory: container.paths.attachments) {
                        ZoomableThumbnail(image: image, side: 64)
                    }
                }
            }
        }
    }
}

// NoAnswerLine

struct NoAnswerLine: View {
    var body: some View {
        Label(String(localized: "The model gave no answer. Ask again or rephrase the question.", table: "Chat"), systemImage: "exclamationmark.bubble")
            .font(.callout).foregroundStyle(.secondary)
    }
}

// MessageView

struct MessageView: View {
    let message: Message
    var summary: String?
    var maps: [TranscriptMap] = []
    @Environment(AppContainer.self) private var container

    // ⌘+ / ⌘− change the setting; Observation re-renders every message at once.
    private var scaledText: CGFloat { container.settings.chatFontSize }

    private var answer: String { AnswerText.visible(message.text) }

    var body: some View {
        let answer = self.answer
        HStack(alignment: .top, spacing: 10) {
            // Larger mark for whose turn it is.
            Image(systemName: message.role == .user ? "person.fill" : "sparkles")
                .font(.system(size: 20))
                .foregroundStyle(message.role == .user ? .secondary : Color.accentColor)
                // One line tall so the mark aligns with the first line.
                .frame(width: 30, height: scaledText * 1.3)
            VStack(alignment: .leading, spacing: 6) {
                AttachmentStrip(attachments: message.attachments)
                if message.role == .user {
                    // Text starts right after the mark.
                    Text(message.text).textSelection(.enabled).font(.system(size: scaledText))
                } else {
                    if let summary { ProgressSummaryLine(text: summary) }
                    ReasoningBlock(message: message, fontSize: scaledText)
                    // Keep the model's rationale visible when it precedes tool calls.
                    if message.toolCalls.isEmpty || !answer.isEmpty {
                        AnswerBody(message: message, answer: answer, fontSize: scaledText, noAnswerPadding: 10)
                        ForEach(Array(maps.enumerated()), id: \.offset) { _, map in TranscriptMapView(map: map, height: 170) }
                    }
                }
                if message.role == .assistant, message.toolCalls.isEmpty, !message.isPartial {
                    VStack(alignment: .leading, spacing: 2) {
                        if let pace = ChatMessageView.pace(
                            tokensPerSecond: message.tokensPerSecond, tokens: message.completionTokens, limit: nil)
                        {
                            PaceText(pace: pace)
                        }
                        TokenUsageView(message: message)
                    }
                }
            }
            // Fill the width so wide content scrolls.
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            Spacer(minLength: 0)
            if message.role == .assistant, !message.isPartial, message.toolCalls.isEmpty {
                CopyButton(text: answer).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
    }
}

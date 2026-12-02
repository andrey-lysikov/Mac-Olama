//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import Observation
import SwiftUI

@MainActor
protocol ConversationStreamDelegate: AnyObject {
    func chatIDForSending(question: QueuedQuestion) async -> UUID?
    func modelIDForSending() -> String?
    func displaysChat(_ chatID: UUID) -> Bool
    var acceptsImages: Bool { get }
}

@MainActor
protocol ConversationStreamHosting: AnyObject {
    var stream: ConversationStreamCoordinator { get }
}

extension ConversationStreamHosting {
    var messages: [Message] { stream.messages }
    var streamingText: String { stream.streamingText }
    var visibleStreamingText: String { stream.visibleStreamingText }
    var progress: GenerationProgress? { stream.progress }
    var queuedQuestions: [QueuedQuestion] { stream.queuedQuestions }
    var thoughtSeconds: [UUID: Int] { stream.thoughtSeconds }
    var isGenerating: Bool { stream.isGenerating }
    var errorMessage: String? { stream.errorMessage }
    var streamsHere: Bool { stream.streamsHere }
    var input: String {
        get { stream.input }
        set { stream.input = newValue }
    }
    var pendingImages: [ConversationStreamCoordinator.PendingImage] {
        get { stream.pendingImages }
        set { stream.pendingImages = newValue }
    }
    var pendingDocuments: [DocumentInput] {
        get { stream.pendingDocuments }
        set { stream.pendingDocuments = newValue }
    }

    func removeQueued(_ id: UUID) { stream.removeQueued(id) }
    func sendQueuedNow(_ id: UUID) { stream.sendQueuedNow(id) }
    func pasteFromClipboard() -> Bool { stream.pasteFromClipboard() }
    func attach(image: NSImage) { stream.attach(image: image) }
    func attach(fileURL: URL) { stream.attach(fileURL: fileURL) }
    func attach(webURL url: URL) { stream.attach(webURL: url) }
    func removeImage(_ id: UUID) { stream.removeImage(id) }
    func removeDocument(_ name: String) { stream.removeDocument(name) }
}

@MainActor
@Observable
final class ComposerDraft {
    var input = ""
    var images: [ConversationStreamCoordinator.PendingImage] = []
    var documents: [DocumentInput] = []
}

@MainActor
@Observable
final class ConversationStreamCoordinator {
    struct PendingImage: Identifiable, Equatable {
        let id = UUID()
        let data: Data
        let mimeType: String
        let thumbnail: NSImage
    }

    let container: AppContainer
    weak var delegate: (any ConversationStreamDelegate)?

    // The draft of the chat this surface shows. Panel and chats window get the
    // same ComposerDraft for the same chatID; different chats get different drafts.
    private var draftChatID: UUID?
    private var currentDraft: ComposerDraft {
        draftChatID.map { container.draft(for: $0) } ?? container.activeDraft
    }

    // Unsent draft of the displayed chat only.
    var input: String {
        get { currentDraft.input }
        set { currentDraft.input = newValue }
    }
    var pendingImages: [PendingImage] {
        get { currentDraft.images }
        set { currentDraft.images = newValue }
    }
    var pendingDocuments: [DocumentInput] {
        get { currentDraft.documents }
        set { currentDraft.documents = newValue }
    }
    private enum PreparedAttachment: @unchecked Sendable {
        case image(data: Data, thumbnail: NSImage)
        case document(DocumentInput)
        case unsupported
    }

    private struct RunState {
        var streamingText = ""
        var unshownText = ""
        var unshownTokens = 0
        var lastShown = ContinuousClock.now
        var progress: GenerationProgress?
        var errorMessage: String?
        var answerStarted = false
        // The question is already in the history after a failed run; resending
        // the composer text must replace that copy, not duplicate it.
        var restoredFromHistory = false
    }

    private var runStates: [UUID: RunState] = [:]
    @ObservationIgnored private var unshownFlushTasks: [UUID: Task<Void, Never>] = [:]
    private var streamTasks: [UUID: Task<Void, Never>] = [:]
    private var startingChats: Set<UUID> = []
    private var startingNewChat = false
    private var displayedChatID: UUID?
    private var generalError: String?

    var errorMessage: String? {
        get { displayedChatID.flatMap { runStates[$0]?.errorMessage } ?? generalError }
        set {
            if let displayedChatID {
                runStates[displayedChatID, default: RunState()].errorMessage = newValue
            } else {
                generalError = newValue
            }
        }
    }
    private(set) var messages: [Message] = [] {
        didSet { contextBaseDirty = true }
    }
    var streamingText: String { displayedChatID.flatMap { runStates[$0]?.streamingText } ?? "" }
    var progress: GenerationProgress? { displayedChatID.flatMap { runStates[$0]?.progress } }
    private(set) var queuedQuestions: [QueuedQuestion] = []
    private(set) var thoughtSeconds: [UUID: Int] = [:]
    var isGenerating: Bool {
        startingNewChat || displayedChatID.map { startingChats.contains($0) || streamTasks[$0] != nil } ?? false
    }

    var streamsHere: Bool { progress != nil }
    var visibleStreamingText: String { AnswerText.visible(streamingText) }

    func display(chatID: UUID?) {
        displayedChatID = chatID
        // The composer follows the displayed chat: its own text, images and documents.
        draftChatID = chatID
    }

    // A chat whose stream task is alive here: covers the whole consume(), including
    // the gap where the service has not registered the run yet.
    var locallyActiveChatIDs: Set<UUID> { Set(streamTasks.keys).union(startingChats) }

    private var contextChatID: UUID?
    private var codingContext: String?
    private var codingDynamicContext: String?

    // Token estimate cache: contextEstimate walks the whole history, so it must not run
    // on every keystroke. The draft's own tokens are estimated separately and added on top.
    @ObservationIgnored private var contextBaseChatID: UUID?
    @ObservationIgnored private var contextBaseValue = 0
    @ObservationIgnored private var contextBaseDirty = true

    func invalidateContextBase() { contextBaseDirty = true }

    func contextUsed(chat: Chat?, model: ModelDescriptor?) -> Int {
        let chatID = chat?.id
        if contextBaseDirty || contextBaseChatID != chatID {
            contextBaseChatID = chatID
            contextBaseValue = ConversationService.contextEstimate(
                chat: chat, history: messages, streamingText: "", input: "",
                toolSpecs: model?.supportsTools == true ? container.toolSpecs : [],
                codingContext: contextChatID == chatID ? codingContext : nil,
                preferredLanguage: container.settings.preferredLanguage,
                codingDynamicContext: contextChatID == chatID ? codingDynamicContext : nil)
            contextBaseDirty = false
        }
        return contextBaseValue + ConversationService.estimateTokens(streamingText + input)
    }

    func refreshContext(chatID: UUID?) async {
        contextChatID = chatID
        codingContext = nil
        codingDynamicContext = nil
        guard let chatID else { return }
        async let stable = container.conversation.codingContext(for: chatID)
        async let dynamic = container.conversation.codingDynamicContext(for: chatID)
        let (value, dynamicValue) = await (stable, dynamic)
        guard contextChatID == chatID else { return }
        codingContext = value
        codingDynamicContext = dynamicValue
        invalidateContextBase()
    }

    init(container: AppContainer) {
        self.container = container
    }

    // Transcript

    func setMessages(_ messages: [Message]) { self.messages = messages }

    func fetchMessages(chatID: UUID) async -> [Message] {
        (try? await container.chatStore.messages(chatID: chatID)) ?? []
    }

    func observeStoreChanges(
        onChats: (@MainActor () async -> Void)? = nil,
        onUnreadChanged: (@MainActor (UUID, Bool) -> Void)? = nil,
        onMessages: @escaping @MainActor (UUID) async -> Void,
        onChatDeleted: (@MainActor (UUID) -> Void)? = nil
    ) -> Task<Void, Never> {
        let changes = container.chatStore.changes
        return Task {
            for await change in changes {
                switch change {
                case .chatDeleted(let chatID):
                    onChatDeleted?(chatID)
                    await onChats?()
                case .chatInserted, .chatUpdated:
                    await onChats?()
                case .chatUnreadChanged(let chatID, let isUnread):
                    onUnreadChanged?(chatID, isUnread)
                case .messageInserted(let chatID, _), .messageUpdated(let chatID, _), .messageDeleted(let chatID, _):
                    // The store stamps the chat's updatedAt with every message, but the list
                    // reloads only on the question and on the final reply — the handler decides.
                    await onMessages(chatID)
                }
            }
        }
    }

    // Chat-level changes with their details, so a listener can patch its list in place
    // instead of reloading everything on every event.
    func observeChatChanges(_ handler: @escaping @MainActor (ChatStoreChange) async -> Void) -> Task<Void, Never> {
        let changes = container.chatStore.changes
        return Task {
            for await change in changes { await handler(change) }
        }
    }

    // Composer

    func send(chatID: UUID?, surfaceBusy: Bool = false) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pendingImages.isEmpty || !pendingDocuments.isEmpty else { return }
        let question = QueuedQuestion(
            chatID: chatID, modelID: delegate?.modelIDForSending(), text: text,
            images: pendingImages.map { ImageInput(data: $0.data, mimeType: $0.mimeType) },
            documents: pendingDocuments)
        input = ""
        pendingImages = []
        pendingDocuments = []
        if isGenerating || surfaceBusy { queuedQuestions.append(question) } else { ask(question) }
    }

    func removeQueued(_ id: UUID) {
        queuedQuestions.removeAll { $0.id == id }
    }

    // Sends a queued question right away: the current answer is stopped and the
    // question goes to the model as soon as the run's task unwinds.
    func sendQueuedNow(_ id: UUID) {
        guard let index = queuedQuestions.firstIndex(where: { $0.id == id }) else { return }
        let question = queuedQuestions.remove(at: index)
        let chatID = question.chatID ?? displayedChatID
        guard let chatID else { return }
        // A failed run waits for the user: sending over it starts fresh, like Send does.
        runStates[chatID]?.errorMessage = nil
        guard let task = streamTasks[chatID] else {
            // Nothing is generating: the question simply goes next.
            ask(question)
            return
        }
        Task { [weak self] in
            await self?.container.conversation.cancel(chatID: chatID)
            await task.value
            self?.ask(question)
        }
    }

    func drainQueue() {
        guard let displayedChatID else { return }
        drainQueue(chatID: displayedChatID)
    }

    private func drainQueue(chatID: UUID) {
        guard streamTasks[chatID] == nil, !startingChats.contains(chatID), runStates[chatID]?.errorMessage == nil,
            let index = queuedQuestions.firstIndex(where: { $0.chatID == chatID })
        else { return }
        ask(queuedQuestions.remove(at: index))
    }

    private nonisolated static func loadAttachments(
        _ attachments: [Attachment], directory: URL
    ) -> (images: [ImageInput], documents: [DocumentInput]) {
        var images: [ImageInput] = []
        var documents: [DocumentInput] = []
        for attachment in attachments {
            let url = directory.appendingPathComponent(attachment.relativePath)
            // One unreadable file must not silently drop the question's other attachments.
            guard let data = try? Data(contentsOf: url) else { continue }
            switch attachment.kind {
            case .image:
                images.append(ImageInput(data: data, mimeType: url.pathExtension == "jpg" ? "image/jpeg" : "image/png"))
            case .document:
                documents.append(
                    DocumentInput(name: attachment.displayName ?? attachment.relativePath, text: String(decoding: data, as: UTF8.self)))
            }
        }
        return (images, documents)
    }

    func regenerate(chatID: UUID) {
        guard messages.last?.role == .assistant, let userIndex = messages.lastIndex(where: { $0.role == .user }) else { return }
        let tail = Array(messages[userIndex...])
        let user = messages[userIndex]
        let resumingFailure = messages.last?.failure != nil
        let attachmentsDirectory = container.paths.attachments
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                Self.loadAttachments(user.attachments, directory: attachmentsDirectory)
            }.value
            if !resumingFailure {
                for message in tail { try? await container.chatStore.deleteMessage(id: message.id) }
            }
            ask(
                QueuedQuestion(
                    chatID: chatID, modelID: delegate?.modelIDForSending(), text: user.text, images: loaded.images,
                    documents: loaded.documents, resumingFailure: resumingFailure))
        }
    }

    func reset() {
        displayedChatID = nil
        input = ""
        messages = []
        generalError = nil
        pendingImages = []
        pendingDocuments = []
    }

    // Attachments

    private nonisolated static func pngData(for image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private nonisolated static func prepareAttachment(fileURL: URL) -> PreparedAttachment {
        switch DocumentExtractor.extract(url: fileURL) {
        case .image(let image):
            guard let png = pngData(for: image) else { return .unsupported }
            return .image(data: png, thumbnail: image)
        case .document(let document): return .document(document)
        case nil: return .unsupported
        }
    }

    func attach(image: NSImage) {
        guard let png = Self.pngData(for: image) else { return }
        pendingImages.append(PendingImage(data: png, mimeType: "image/png", thumbnail: image))
    }

    func attach(fileURL: URL) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let prepared = Self.prepareAttachment(fileURL: fileURL)
            await MainActor.run {
                guard let self else { return }
                switch prepared {
                case .image(let data, let thumbnail):
                    self.pendingImages.append(PendingImage(data: data, mimeType: "image/png", thumbnail: thumbnail))
                case .document(let document): self.pendingDocuments.append(document)
                case .unsupported: self.errorMessage = String(localized: "Unsupported file: \(fileURL.lastPathComponent)")
                }
            }
        }
    }

    func attach(webURL url: URL) {
        Task {
            do {
                pendingDocuments.append(try await WebPageDocument.fetch(url))
            } catch {
                errorMessage = String(localized: "Could not load the page: \(url.absoluteString)")
            }
        }
    }

    func removeImage(_ id: UUID) {
        pendingImages.removeAll { $0.id == id }
    }

    func removeDocument(_ name: String) {
        pendingDocuments.removeAll { $0.name == name }
    }

    // Long pastes become a document, as in other chat clients; short ones go into the field as usual.
    static let pastedTextThreshold = 150

    func pasteFromClipboard() -> Bool {
        switch PasteboardAttachments.read() {
        case .files(let urls): urls.forEach { attach(fileURL: $0) }
        case .webURL(let url): attach(webURL: url)
        case .image(let image):
            guard delegate?.acceptsImages == true else {
                errorMessage = String(localized: "This model does not accept images.")
                return true
            }
            attach(image: image)
        case .text(let text):
            guard text.count >= Self.pastedTextThreshold else { return false }
            pendingDocuments.append(DocumentInput(name: String(localized: "Pasted text"), text: text))
        case nil: return false
        }
        return true
    }

    // Run loop

    var streamingChatID: UUID? { displayedChatID.flatMap { streamTasks[$0] == nil ? nil : $0 } }

    private func publishProgress(chatID: UUID) {
        container.liveProgress[chatID] = runStates[chatID]?.progress
    }

    private func ask(_ question: QueuedQuestion) {
        if let chatID = question.chatID {
            startingChats.insert(chatID)
        } else {
            startingNewChat = true
        }
        Task {
            let resolved = await delegate?.chatIDForSending(question: question)
            if let chatID = question.chatID { startingChats.remove(chatID) }
            startingNewChat = false
            guard let chatID = resolved else {
                if let chatID = question.chatID { runStates[chatID, default: RunState()].errorMessage = generalError }
                restoreToComposer(question)
                return
            }
            start(question, chatID: chatID)
        }
    }

    private func start(_ question: QueuedQuestion, chatID: UUID) {
        guard streamTasks[chatID] == nil else {
            queuedQuestions.insert(question, at: 0)
            return
        }
        // A new run starts from a clean slate: the previous run's failure must not
        // hang over the new answer as a red line while the model is already replying.
        runStates[chatID]?.errorMessage = nil
        runStates[chatID] = RunState(progress: GenerationProgress())
        publishProgress(chatID: chatID)
        let task = Task { await consume(question, chatID: chatID) }
        streamTasks[chatID] = task
    }

    private func consume(_ question: QueuedQuestion, chatID: UUID) async {
        var answerCompleted = false
        // Whatever ends this run — a reply, an error, Stop, a hung engine — the chat
        // always leaves the generating state. This used to run only on a clean path,
        // so a stream that ended without a terminal event left the chat "thinking".
        defer {
            streamTasks[chatID] = nil
            runStates[chatID]?.streamingText = ""
            dropUnshown(chatID: chatID)
            runStates[chatID]?.progress = nil
            runStates[chatID]?.answerStarted = false
            publishProgress(chatID: chatID)
            Task {
                await reloadIfDisplayed(chatID)
                drainQueue(chatID: chatID)
            }
        }
        // The question of a failed run is already in the history (send() persists
        // it before the first engine request). Resending must replace that copy —
        // deleting it along with the partial answer — not add a duplicate user
        // turn, which corrupts the context the model sees.
        if runStates[chatID]?.restoredFromHistory == true {
            runStates[chatID]?.restoredFromHistory = false
            let history = await fetchMessages(chatID: chatID)
            if let userIndex = history.lastIndex(where: { $0.role == .user }), history[userIndex].text == question.text {
                for message in history[userIndex...] {
                    try? await container.chatStore.deleteMessage(id: message.id)
                }
                await reloadIfDisplayed(chatID)
            }
        }
        do {
            let stream = try await container.conversation.send(
                chatID: chatID, text: question.text, images: question.images, documents: question.documents,
                modelID: question.modelID ?? delegate?.modelIDForSending(), resumingFailure: question.resumingFailure)
            for await event in stream {
                switch event {
                case .started(let messageID):
                    runStates[chatID]?.progress?.messageStarted(messageID)
                    await reloadIfDisplayed(chatID)
                case .token(let text):
                    runStates[chatID]?.unshownText += text
                    runStates[chatID]?.unshownTokens += 1
                    // Show whole lines, not words: an update per finished line is far cheaper
                    // than 30 per second. A scheduled flush also covers an engine pause after one token.
                    let pending = runStates[chatID]?.unshownText ?? ""
                    let due = (runStates[chatID]?.lastShown.duration(to: .now) ?? .zero) >= .milliseconds(150)
                    if pending.hasSuffix("\n") || (due && !pending.isEmpty) {
                        showUnshown(chatID: chatID)
                    } else if !pending.isEmpty {
                        scheduleUnshownFlush(chatID: chatID)
                    }
                case .generated(let count):
                    runStates[chatID]?.progress?.generated(count)
                    publishProgress(chatID: chatID)
                case .toolCallStarted(let call):
                    showUnshown(chatID: chatID)
                    // The step is attached to this round's message, rather than
                    // collected with all the other tools at the end of the reply.
                    runStates[chatID]?.progress?.toolStarted(
                        AnswerText.activity(for: call, searchProvider: container.settings.searchProvider))
                    // The reply that preceded the calls is persisted by now. Load it into the
                    // transcript *before* clearing the streaming tail, so the text never blinks:
                    // in every frame it is visible in exactly one place.
                    await reloadIfDisplayed(chatID)
                    runStates[chatID]?.streamingText = ""
                    runStates[chatID]?.answerStarted = false
                    publishProgress(chatID: chatID)
                case .toolCallFinished(let call, let result):
                    runStates[chatID]?.progress?.toolFinished(detail: AnswerText.detail(for: call, result: result))
                    publishProgress(chatID: chatID)
                case .retrying:
                    dropUnshown(chatID: chatID)
                    runStates[chatID]?.streamingText = ""
                    runStates[chatID]?.answerStarted = false
                case .retryingConnection(let attempt, let maximum):
                    dropUnshown(chatID: chatID)
                    runStates[chatID]?.streamingText = ""
                    runStates[chatID]?.answerStarted = false
                    runStates[chatID]?.progress?.connectionRetrying(attempt: attempt, maximum: maximum)
                    publishProgress(chatID: chatID)
                case .failed(let message):
                    showUnshown(chatID: chatID)
                    runStates[chatID]?.errorMessage = message
                    if !answerCompleted { container.answerFailed() }
                case .finished(let message):
                    showUnshown(chatID: chatID)
                    runStates[chatID]?.progress?.endThinking()
                    thoughtSeconds[message.id] = runStates[chatID]?.progress?.reportedThoughtSeconds
                    answerCompleted = true
                    container.answerFinished(message)
                case .cancelled:
                    // Stop is not an error: keep the partial text, show no red line.
                    showUnshown(chatID: chatID)
                    runStates[chatID]?.progress?.endThinking()
                    answerCompleted = true
                }
            }
        } catch is CancellationError {
            // The consumer itself was cancelled: the run is already ending.
            runStates[chatID]?.progress?.endThinking()
        } catch {
            runStates[chatID]?.errorMessage = ConversationService.describe(error)
            if !answerCompleted { container.answerFailed() }
            restoreToComposer(question, chatID: chatID)
            // send() persists the question before the first engine request, so a
            // failure already leaves it in the history. The text now sits in the
            // composer: mark the trailing user message, and resending removes
            // that copy instead of duplicating the question.
            if let last = messages.last, last.role == .user, last.text == question.text {
                runStates[chatID]?.restoredFromHistory = true
            }
        }
    }

    private func scheduleUnshownFlush(chatID: UUID) {
        guard unshownFlushTasks[chatID] == nil else { return }
        unshownFlushTasks[chatID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.unshownFlushTasks[chatID] = nil
            self.showUnshown(chatID: chatID)
        }
    }

    private func showUnshown(chatID: UUID) {
        unshownFlushTasks[chatID]?.cancel()
        unshownFlushTasks[chatID] = nil
        guard var state = runStates[chatID], state.unshownTokens > 0 else { return }
        state.streamingText += state.unshownText
        if !state.answerStarted { state.answerStarted = !AnswerText.visible(state.streamingText).isEmpty }
        for _ in 0..<state.unshownTokens { state.progress?.token(answerStarted: state.answerStarted) }
        state.unshownText = ""
        state.unshownTokens = 0
        state.lastShown = .now
        runStates[chatID] = state
        publishProgress(chatID: chatID)
    }

    private func dropUnshown(chatID: UUID) {
        unshownFlushTasks[chatID]?.cancel()
        unshownFlushTasks[chatID] = nil
        runStates[chatID]?.unshownText = ""
        runStates[chatID]?.unshownTokens = 0
        runStates[chatID]?.lastShown = .now
    }

    private func reloadIfDisplayed(_ chatID: UUID) async {
        let loaded = await fetchMessages(chatID: chatID)
        guard delegate?.displaysChat(chatID) != false else { return }
        messages = loaded
        await refreshContext(chatID: chatID)
    }

    private func restoreToComposer(_ question: QueuedQuestion, chatID: UUID? = nil) {
        // The failed question returns to its own chat's draft, not to whatever the
        // user happens to be looking at now.
        let targetID = question.chatID ?? chatID ?? displayedChatID
        guard let targetID else {
            queuedQuestions.insert(question, at: 0)
            return
        }
        let draft = container.draft(for: targetID)
        if draft.input.isEmpty { draft.input = question.text }
        for image in question.images {
            guard let thumbnail = NSImage(data: image.data) else { continue }
            draft.images.append(PendingImage(data: image.data, mimeType: image.mimeType, thumbnail: thumbnail))
        }
        draft.documents.append(contentsOf: question.documents)
    }
}

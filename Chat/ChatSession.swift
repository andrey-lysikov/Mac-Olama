//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Foundation

// Single source of truth for the active chat; opening a surface never creates one.
@MainActor
@Observable
final class ChatSession {
    enum Origin: Hashable {
        case window
        case panel
    }

    // One policy for opening a chat, choosing a model, sending and compacting.
    enum ContextAction: Equatable {
        case suggestCompaction
        case needsNewChat
    }

    private let container: AppContainer
    private(set) var currentChatID: UUID?
    private var displayedChatIDs: [Origin: UUID] = [:]

    init(container: AppContainer) {
        self.container = container
        currentChatID = container.settings.activeChatID
    }

    // Show the current chat in the given surface. Never creates a chat.
    func open(origin: Origin) async {
        if let id = currentChatID, let chat = try? await container.chatStore.chat(id: id) {
            await show(chat, origin: origin)
            return
        }
        // No active chat: take the most recent one, if any.
        let chats = (try? await container.chatStore.allChats(includeArchived: false)) ?? []
        if let first = chats.first {
            currentChatID = first.id
            await show(first, origin: origin)
        }
    }

    // Explicitly select a chat (from the list, a notification, etc.).
    func select(chatID: UUID, origin: Origin = .window) async {
        guard let chat = try? await container.chatStore.chat(id: chatID) else { return }
        currentChatID = chatID
        await show(chat, origin: origin)
        container.markChatReadIfVisible(chatID)
    }

    func displayedChatID(for origin: Origin) -> UUID? { displayedChatIDs[origin] }

    func clearDisplay(origin: Origin) {
        displayedChatIDs[origin] = nil
    }

    // Explicitly create a new chat (the + button, or the user confirming a fresh start).
    @discardableResult
    func newChat(origin: ChatOrigin, modelID: String? = nil) async throws -> Chat {
        let chat = try await container.conversation.newChat(origin: origin, modelID: modelID)
        currentChatID = chat.id
        switch origin {
        case .panel: displayedChatIDs[.panel] = chat.id
        case .window: displayedChatIDs[.window] = chat.id
        case .api: break
        }
        container.setActiveChat(chat.id)
        return chat
    }

    // The composer's model is also stored on the chat and used to compact it: never mix models.
    func model(for chat: Chat) -> ModelDescriptor? {
        chat.modelID.flatMap { id in container.models.first { $0.id == id } } ?? container.activeModel
    }

    // Opening calls this too, but only to present a choice; nothing runs without a button press.
    func contextAction(chatID: UUID?, messageCount: Int, shownModel: ModelDescriptor? = nil) async -> ContextAction? {
        guard let chatID, messageCount > 0,
            !container.settings.compactionPromptDisabled(for: chatID),
            let chat = try? await container.chatStore.chat(id: chatID)
        else { return nil }
        // Check against the model the user sees in the composer, so banner and send agree.
        let model = shownModel ?? container.activeModel ?? model(for: chat)
        guard let model, let limit = container.contextTokens(for: model), limit > 0 else { return nil }
        let messages = (try? await container.chatStore.messages(chatID: chatID)) ?? []
        let used = ConversationService.contextEstimate(
            chat: chat, history: messages, streamingText: "", input: "",
            toolSpecs: model.supportsTools ? container.toolSpecs : [],
            codingContext: await container.conversation.codingContext(for: chatID),
            preferredLanguage: container.settings.preferredLanguage,
            codingDynamicContext: await container.conversation.codingDynamicContext(for: chatID))
        guard Double(used) >= Double(limit) * CompactionSuggestionView.threshold else { return nil }
        // A request that already does not fit cannot be rescued by compaction.
        return used > limit ? .needsNewChat : .suggestCompaction
    }

    private func show(_ chat: Chat, origin: Origin) async {
        currentChatID = chat.id
        displayedChatIDs[origin] = chat.id
        container.setActiveChat(chat.id)
        container.markChatReadIfVisible(chat.id)
    }
}

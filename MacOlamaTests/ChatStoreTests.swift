//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class ChatStoreTests: XCTestCase {
    func testInMemoryStoreLifecycle() async throws {
        try await exercise(InMemoryChatStore())
    }

    func testSwiftDataStoreLifecycleAndPersistence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SwiftDataChatStore(directory: directory)
        let chat = Chat(title: "Persisted", origin: .window)
        try await store.insert(chat)
        try await store.insert(Message(chatID: chat.id, role: .user, text: "Stored message"))
        try await exercise(store, insertInitialChat: false)

        let reopened = try SwiftDataChatStore(directory: directory)
        let chats = try await reopened.allChats(includeArchived: true)
        XCTAssertTrue(chats.contains { $0.id == chat.id })
        let storedMessages = try await reopened.messages(chatID: chat.id)
        XCTAssertEqual(storedMessages.first?.text, "Stored message")
    }

    func testStoreBroadcastSendsChangesToSubscriber() async throws {
        let store = InMemoryChatStore()
        let stream = store.changes
        let chat = Chat(origin: .window)
        try await store.insert(chat)
        var iterator = stream.makeAsyncIterator()
        let change = await iterator.next()
        XCTAssertEqual(change, .chatInserted(chat.id))
    }

    private func exercise(_ store: any ChatStore, insertInitialChat: Bool = true) async throws {
        let chatID = UUID()
        if insertInitialChat {
            try await store.insert(Chat(id: chatID, title: "One", origin: .window, isArchived: false))
        }
        let archived = Chat(title: "Archived", origin: .window, isArchived: true)
        try await store.insert(archived)
        let visible = try await store.allChats(includeArchived: false)
        XCTAssertFalse(visible.contains { $0.id == archived.id })
        let all = try await store.allChats(includeArchived: true)
        XCTAssertTrue(all.contains { $0.id == archived.id })

        if insertInitialChat {
            let user = Message(chatID: chatID, role: .user, text: "Hello store")
            let tool = Message(chatID: chatID, role: .tool, text: "Hello hidden tool")
            try await store.insert(user)
            try await store.insert(tool)
            let inserted = try await store.messages(chatID: chatID)
            XCTAssertEqual(inserted.count, 2)
            let matching = try await store.chatIDs(matching: "hello")
            XCTAssertEqual(matching, [chatID])

            var updated = user
            updated.text = "Updated"
            try await store.update(updated)
            let updatedMessages = try await store.messages(chatID: chatID)
            XCTAssertEqual(updatedMessages.first?.text, "Updated")
            try await store.setUnread(true, chatID: chatID)
            let unreadChat = try await store.chat(id: chatID)
            XCTAssertEqual(unreadChat?.isUnread, true)
            try await store.setModelID("model", chatID: chatID)
            let modelChat = try await store.chat(id: chatID)
            XCTAssertEqual(modelChat?.modelID, "model")
            try await store.deleteMessage(id: tool.id)
            let remaining = try await store.messages(chatID: chatID)
            XCTAssertEqual(remaining.map(\.role), [.user])
        }

        try await store.deleteChat(id: chatID)
        let deleted = try await store.chat(id: chatID)
        XCTAssertNil(deleted)
        let deletedMessages = try await store.messages(chatID: chatID)
        XCTAssertEqual(deletedMessages, [])
    }
}

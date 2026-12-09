//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class ConversationServiceTests: XCTestCase {
    func testSendPersistsQuestionAnswerUsageAndTitle() async throws {
        let fixture = try await makeFixture(responses: [[
            .token("Hello"), .token(" world"),
            .usage(GenerationUsage(promptTokens: 10, completionTokens: 2, cachedTokens: 3, tokensPerSecond: 20)),
            .finished(.stop),
        ]])
        let chat = try await fixture.service.newChat(origin: .window)
        let stream = try await fixture.service.send(chatID: chat.id, text: "A test question")
        var events: [ConversationEvent] = []
        for await event in stream { events.append(event) }

        XCTAssertEqual(events.compactMap { event -> String? in
            if case .token(let text) = event { return text }
            return nil
        }.joined(), "Hello world")
        guard case .finished(let answer)? = events.last else { return XCTFail("Expected finished event") }
        XCTAssertEqual(answer.text, "Hello world")
        XCTAssertEqual(answer.promptTokens, 10)
        XCTAssertEqual(answer.outputTokens, 2)
        XCTAssertEqual(answer.cachedTokens, 3)
        XCTAssertFalse(answer.isPartial)

        let messages = try await fixture.store.messages(chatID: chat.id)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(messages[0].text, "A test question")
        let storedChat = try await fixture.store.chat(id: chat.id)
        XCTAssertEqual(storedChat?.title, "A test question")
        let request = await fixture.engine.requests.first
        XCTAssertEqual(request?.messages.last?.content, "A test question")
        XCTAssertEqual(request?.chatID, chat.id)
    }

    func testSendWithoutModelReturnsTypedError() async throws {
        let fixture = try await makeFixture(withModel: false)
        let chat = try await fixture.service.newChat(origin: .window)
        do {
            _ = try await fixture.service.send(chatID: chat.id, text: "Hello")
            XCTFail("Expected noActiveModel")
        } catch {
            XCTAssertEqual(error as? ConversationError, .noActiveModel)
        }
        let messages = try await fixture.store.messages(chatID: chat.id)
        XCTAssertEqual(messages, [])
    }

    func testTextOnlyModelRejectsImagesBeforeStartingRun() async throws {
        let fixture = try await makeFixture()
        let chat = try await fixture.service.newChat(origin: .window)
        do {
            _ = try await fixture.service.send(
                chatID: chat.id, text: "Describe", images: [ImageInput(data: Data([1, 2, 3]))])
            XCTFail("Expected imagesNotSupported")
        } catch {
            XCTAssertEqual(error as? EngineError, .imagesNotSupported)
        }
        let generating = await fixture.service.isGenerating(chatID: chat.id)
        XCTAssertFalse(generating)
        let messages = try await fixture.store.messages(chatID: chat.id)
        XCTAssertEqual(messages, [])
    }

    func testToolRoundIsPersistedBetweenAssistantMessages() async throws {
        let call = ToolCall(id: "call-1", name: "test_tool", argumentsJSON: #"{"value":42}"#)
        let fixture = try await makeFixture(responses: [
            [.toolCall(call), .finished(.toolCalls)],
            [.token("Tool answer"), .finished(.stop)],
        ], tools: StubToolProvider())
        let chat = try await fixture.service.newChat(origin: .window)
        let stream = try await fixture.service.send(chatID: chat.id, text: "Use the tool")
        var sawStart = false, sawFinish = false
        for await event in stream {
            if case .toolCallStarted(let started) = event { sawStart = started == call }
            if case .toolCallFinished(let finished, let preview) = event {
                sawFinish = finished == call && preview == "tool result: 42"
            }
        }
        XCTAssertTrue(sawStart)
        XCTAssertTrue(sawFinish)

        let messages = try await fixture.store.messages(chatID: chat.id)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant, .tool, .assistant])
        XCTAssertEqual(messages[1].toolCalls, [call])
        XCTAssertEqual(messages[2].toolCallID, call.id)
        XCTAssertEqual(messages[2].text, "tool result: 42")
        XCTAssertEqual(messages[3].text, "Tool answer")
        let requests = await fixture.engine.requests
        XCTAssertEqual(requests.count, 2)
        let secondRequest = requests[1]
        XCTAssertTrue(secondRequest.messages.contains { $0.role == .tool && $0.content == "tool result: 42" })
    }

    func testSendOmitsUnansweredToolCallsFromInterruptedRound() async throws {
        let answeredCall = ToolCall(id: "call-answered", name: "test_tool", argumentsJSON: #"{"value":42}"#)
        let unansweredCall = ToolCall(id: "run_shell:116", name: "run_shell", argumentsJSON: #"{"command":"sleep 30"}"#)
        let fixture = try await makeFixture()
        let chat = try await fixture.service.newChat(origin: .window)
        try await fixture.store.insert(Message(chatID: chat.id, role: .user, text: "Use tools"))
        try await fixture.store.insert(Message(
            chatID: chat.id, role: .assistant, text: "", toolCalls: [answeredCall, unansweredCall]))
        try await fixture.store.insert(Message(
            chatID: chat.id, role: .tool, text: "tool result: 42", toolCallID: answeredCall.id))
        try await fixture.store.insert(Message(
            chatID: chat.id, role: .tool, text: "orphan result", toolCallID: "call-orphan"))

        let stream = try await fixture.service.send(chatID: chat.id, text: "Continue")
        for await _ in stream {}

        let firstRequest = await fixture.engine.requests.first
        let request = try XCTUnwrap(firstRequest)
        let callingMessage = try XCTUnwrap(request.messages.first { !$0.toolCalls.isEmpty })
        XCTAssertEqual(callingMessage.toolCalls, [answeredCall])
        XCTAssertTrue(request.messages.contains { $0.role == .tool && $0.toolCallID == answeredCall.id })
        XCTAssertFalse(request.messages.contains { $0.toolCalls.contains(unansweredCall) })
        XCTAssertFalse(request.messages.contains { $0.toolCallID == "call-orphan" })
    }

    func testDocumentsAreStoredAndIncludedInModelContext() async throws {
        let fixture = try await makeFixture(responses: [[.token("Read"), .finished(.stop)]])
        let chat = try await fixture.service.newChat(origin: .window)
        let stream = try await fixture.service.send(
            chatID: chat.id, text: "Read this", documents: [DocumentInput(name: "note.txt", text: "Document body")])
        for await _ in stream {}
        let question = try await fixture.store.messages(chatID: chat.id).first
        let attachment = try XCTUnwrap(question?.attachments.first)
        XCTAssertEqual(attachment.kind, .document)
        XCTAssertEqual(attachment.displayName, "note.txt")
        let saved = try Data(contentsOf: fixture.attachments.appendingPathComponent(attachment.relativePath))
        XCTAssertEqual(String(decoding: saved, as: UTF8.self), "Document body")
        let request = await fixture.engine.requests.first
        XCTAssertTrue(request?.messages.last?.content.contains("Document body") == true)
        XCTAssertTrue(request?.messages.last?.content.contains("note.txt") == true)
    }

    func testDeleteActiveChatClearsSelection() async throws {
        let fixture = try await makeFixture()
        let chat = try await fixture.service.newChat(origin: .window)
        try await fixture.service.deleteChat(id: chat.id)
        let activeChatID = await fixture.service.activeChatID
        XCTAssertNil(activeChatID)
        let deletedChat = try await fixture.store.chat(id: chat.id)
        XCTAssertNil(deletedChat)
    }

    func testCompactUsesExactMessageBoundaryAndDropsEqualTimestamps() async throws {
        let fixture = try await makeFixture(responses: [[.token("A short summary"), .finished(.stop)]])
        let chat = try await fixture.service.newChat(origin: .window)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let oldMessages = [
            Message(chatID: chat.id, role: .user, text: String(repeating: "old question ", count: 500), createdAt: timestamp),
            Message(chatID: chat.id, role: .assistant, text: String(repeating: "old answer ", count: 500), createdAt: timestamp),
        ]
        for message in oldMessages { try await fixture.store.insert(message) }

        try await fixture.service.compact(chatID: chat.id)
        let storedChat = try await fixture.store.chat(id: chat.id)
        let updated = try XCTUnwrap(storedChat)
        XCTAssertEqual(updated.compactedThrough, oldMessages.last?.id)
        XCTAssertTrue(updated.systemPrompt?.contains("A short summary") == true)

        // This can be a late write from another surface: its timestamp is newer than
        // the old history, but it was not part of the summary and must be retained.
        let current = Message(
            chatID: chat.id, role: .user, text: "Only this belongs in the next request",
            createdAt: timestamp.addingTimeInterval(1))
        try await fixture.store.insert(current)
        let active = ConversationService.activeHistory(chat: updated, history: oldMessages + [current])
        XCTAssertEqual(active, [current])

        let modelID = try XCTUnwrap(updated.modelID)
        let model = await fixture.catalog.model(id: modelID)
        let unwrappedModel = try XCTUnwrap(model)
        let before = ConversationService.contextEstimate(
            chat: chat, history: oldMessages + [current], streamingText: "", input: "",
            toolSpecs: [], codingContext: nil, preferredLanguage: "")
        let after = ConversationService.contextEstimate(
            chat: updated, history: oldMessages + [current], streamingText: "", input: "",
            toolSpecs: [], codingContext: nil, preferredLanguage: "")
        XCTAssertLessThan(after, before)

        let context = try await fixture.service.buildContext(chat: updated, history: oldMessages + [current], model: unwrappedModel)
        XCTAssertFalse(context.contains { $0.content.contains("old question") })
        XCTAssertTrue(context.contains { $0.content == current.text })
    }

    private struct Fixture {
        let service: ConversationService
        let store: InMemoryChatStore
        let engine: StubEngine
        let attachments: URL
        let catalog: ModelCatalog
    }

    func testCompactMarksChatAsCompactingAndIgnoresConcurrentRun() async throws {
        let engine = SlowStubEngine()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let models = root.appendingPathComponent("models")
        let modelID = "test--Test-Model"
        let directory = models.appendingPathComponent(modelID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try ModelManifest(
            repoID: "test/Test-Model", kind: .llm, files: [], contextLength: 8192, supportsTools: true
        ).save(to: directory)
        let catalog = ModelCatalog(modelsDirectory: models)
        await catalog.refresh()
        let manager = EngineManager(engine: engine, configuration: .init(idleUnloadSeconds: 0))
        let store = InMemoryChatStore()
        let service = ConversationService(
            engineManager: manager, store: store, catalog: catalog,
            attachmentsDirectory: root.appendingPathComponent("attachments"), activeModelID: modelID)
        let chat = try await service.newChat(origin: .window)
        let question = Message(chatID: chat.id, role: .user, text: "Question")
        try await store.insert(question)

        async let run: Void = service.compact(chatID: chat.id)
        // The run must be visible to other surfaces while it is in flight.
        for _ in 0..<100 {
            if await service.isCompacting(chatID: chat.id) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let compacting = await service.isCompacting(chatID: chat.id)
        XCTAssertTrue(compacting, "isCompacting must be true while compact runs")

        // A second compact while the first is running is a no-op, not a second generation.
        try await service.compact(chatID: chat.id)
        try await run
        let compactingAfter = await service.isCompacting(chatID: chat.id)
        XCTAssertFalse(compactingAfter)
        let generations = await engine.generations
        XCTAssertEqual(generations, 1, "The overlapping compact must not start another generation")

        let updated = try await store.chat(id: chat.id)
        XCTAssertEqual(updated?.systemPrompt, "Summary of the conversation so far: Summary")
        XCTAssertNotNil(updated?.compactedAt)
    }

    private func makeFixture(
        withModel: Bool = true, responses: [[GenerationEvent]] = [[.token("Answer"), .finished(.stop)]],
        tools: any ToolProvider = CompositeToolProvider([])
    ) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let models = root.appendingPathComponent("models")
        let attachments = root.appendingPathComponent("attachments")
        let modelID = "test--Test-Model"
        if withModel {
            let directory = models.appendingPathComponent(modelID)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try ModelManifest(
                repoID: "test/Test-Model", kind: .llm, files: [], contextLength: 8192, supportsTools: true
            ).save(to: directory)
        }
        let catalog = ModelCatalog(modelsDirectory: models)
        await catalog.refresh()
        let engine = StubEngine(responses: responses)
        let manager = EngineManager(engine: engine, configuration: .init(idleUnloadSeconds: 0))
        let store = InMemoryChatStore()
        let service = ConversationService(
            engineManager: manager, store: store, catalog: catalog, attachmentsDirectory: attachments,
            tools: tools, activeModelID: withModel ? modelID : nil)
        return Fixture(service: service, store: store, engine: engine, attachments: attachments, catalog: catalog)
    }
}

private actor StubEngine: InferenceEngine {
    private(set) var loadedModel: ModelDescriptor?
    private var responses: [[GenerationEvent]]
    private(set) var requests: [GenerationRequest] = []

    init(responses: [[GenerationEvent]]) { self.responses = responses }

    func load(_ model: ModelDescriptor, progress: @Sendable @escaping (Double) -> Void) async throws {
        loadedModel = model
        progress(1)
    }

    func unload() async { loadedModel = nil }

    func generate(_ request: GenerationRequest, model: ModelDescriptor) -> AsyncThrowingStream<GenerationEvent, Error> {
        requests.append(request)
        let events = responses.isEmpty ? [.finished(.stop)] : responses.removeFirst()
        return .engine { continuation in
            for event in events { continuation.yield(event) }
        }
    }

    func cancel(chatID: UUID) async {}
    func cancelCurrent() async {}
}

private struct StubToolProvider: ToolProvider {
    var specs: [ToolSpec] {
        [ToolSpec(name: "test_tool", description: "Test tool", parametersJSONSchema: #"{"type":"object"}"#)]
    }

    func execute(_ call: ToolCall) async throws -> String {
        let args = ToolArguments(call.argumentsJSON)
        return "tool result: \(args.int("value") ?? 0)"
    }
}

// Answers the summary after a short delay so a test can observe the compacting state.
private actor SlowStubEngine: InferenceEngine {
    private(set) var loadedModel: ModelDescriptor?
    private(set) var generations = 0

    func load(_ model: ModelDescriptor, progress: @Sendable @escaping (Double) -> Void) async throws {
        loadedModel = model
        progress(1)
    }

    func unload() async { loadedModel = nil }

    func generate(_ request: GenerationRequest, model: ModelDescriptor) -> AsyncThrowingStream<GenerationEvent, Error> {
        generations += 1
        return .engine { continuation in
            try await Task.sleep(for: .milliseconds(150))
            continuation.yield(.token("Summary"))
            continuation.yield(.finished(.stop))
        }
    }

    func cancel(chatID: UUID) async {}
    func cancelCurrent() async {}
}

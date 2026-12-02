//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class EngineTests: XCTestCase {
    func testSamplingOverlayPrefersExplicitValues() {
        let base = SamplingParams(temperature: 0.8, topP: 0.9, maxTokens: 100, seed: 2)
        let result = SamplingParams(temperature: 0, maxTokens: 50).over(base)
        XCTAssertEqual(result, SamplingParams(temperature: 0, topP: 0.9, maxTokens: 50, seed: 2))
    }

    func testDurationConversionsIncludeFractionalSeconds() {
        let duration = Duration.seconds(2) + .milliseconds(250)
        XCTAssertEqual(duration.seconds, 2.25, accuracy: 0.000001)
        XCTAssertEqual(duration.nanoseconds, 2_250_000_000)
    }

    func testEngineStateExposesOnlyLoadedModelIDs() {
        let id = UUID()
        XCTAssertNil(EngineState.unloaded.modelID)
        XCTAssertNil(EngineState.error(message: "error").modelID)
        XCTAssertEqual(EngineState.loading(modelID: "one", progress: 0.2).modelID, "one")
        XCTAssertEqual(EngineState.ready(modelID: "two").modelID, "two")
        XCTAssertEqual(EngineState.generating(modelID: "three", chatID: id, tokensPerSecond: 4).modelID, "three")
    }

    func testGenerationRunCancellationIsIdempotent() async {
        let run = GenerationRun(chatID: UUID())
        let task = Task<Void, Never> { try? await Task.sleep(for: .seconds(30)) }
        await run.install(task)
        await run.cancel()
        await run.cancel()
        await run.wait()
        XCTAssertTrue(task.isCancelled)
        await run.markCancelled()
        await run.markFailed("late failure")
        let state = await run.state
        XCTAssertEqual(state, .cancelled)
    }

    func testGenerationRunEmitsTerminalOnlyOnce() async {
        let run = GenerationRun(chatID: UUID())
        let (stream, continuation) = AsyncStream.makeStream(of: ConversationEvent.self)
        await run.markCancelled()
        await run.emitTerminalIfNeeded(continuation: continuation)
        await run.emitTerminalIfNeeded(continuation: continuation)
        let claimed = await run.claimTerminal()
        XCTAssertFalse(claimed)
        continuation.finish()
        var events: [ConversationEvent] = []
        for await event in stream { events.append(event) }
        XCTAssertEqual(events, [.cancelled])
    }

    func testEngineManagerLoadsAndGeneratesWithStableFinalState() async throws {
        let engine = ManagerEngine(events: [.token("A"), .token("B"), .finished(.stop)])
        let manager = EngineManager(engine: engine, configuration: .init(idleUnloadSeconds: 0))
        let model = makeModel()
        try await manager.ensureLoaded(model)
        var state = await manager.state
        XCTAssertEqual(state, .ready(modelID: model.id))
        let chatID = UUID()
        let request = GenerationRequest(messages: [], keepAlive: .forever, chatID: chatID)
        var events: [GenerationEvent] = []
        for try await event in await manager.generate(model: model, request: request) { events.append(event) }
        XCTAssertEqual(events, [.token("A"), .token("B"), .finished(.stop)])
        state = await manager.state
        XCTAssertEqual(state, .ready(modelID: model.id))
        let loadCount = await engine.loadCount
        XCTAssertEqual(loadCount, 1)
    }

    func testEngineManagerHonorsUnloadNow() async throws {
        let engine = ManagerEngine(events: [.token("A"), .finished(.stop)])
        let manager = EngineManager(engine: engine, configuration: .init(idleUnloadSeconds: 0))
        let model = makeModel()
        let request = GenerationRequest(messages: [], keepAlive: .unloadNow)
        for try await _ in await manager.generate(model: model, request: request) {}
        for _ in 0..<100 {
            let current = await manager.state
            if current == .unloaded { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let state = await manager.state
        XCTAssertEqual(state, .unloaded)
        let loaded = await manager.loadedModel
        XCTAssertNil(loaded)
        let unloadCount = await engine.unloadCount
        XCTAssertEqual(unloadCount, 1)
    }

    func testAPIServerJSONInstructionsMergeIntoExistingSystemMessage() {
        let messages = [
            EngineMessage(role: .system, content: "Base"),
            EngineMessage(role: .user, content: "Question"),
        ]
        let schema: JSON = .object(["type": .string("object")])
        let result = APIServer.withJSONInstruction(messages, schema: schema)
        XCTAssertEqual(result.count, 2)
        XCTAssertTrue(result[0].content.hasPrefix("Base\n\n"))
        XCTAssertTrue(result[0].content.contains("JSON"))
        XCTAssertTrue(result[0].content.contains("object"))
        XCTAssertEqual(result[1], messages[1])
        XCTAssertEqual(APIServer.ollamaJSONFormat(.string("json")), .object([:]))
        XCTAssertEqual(APIServer.ollamaJSONFormat(schema), schema)
        XCTAssertNil(APIServer.ollamaJSONFormat(.bool(true)))
    }

    func testAPIServerDecodesRawAndDataURLImages() throws {
        let bytes = Data([0xFF, 0xD8, 1, 2])
        let raw = try APIServer.decodeImage(bytes.base64EncodedString())
        XCTAssertEqual(raw.data, bytes)
        XCTAssertEqual(raw.mimeType, "image/jpeg")
        let dataURL = try APIServer.decodeDataURL("data:image/webp;base64,\(bytes.base64EncodedString())")
        XCTAssertEqual(dataURL.data, bytes)
        XCTAssertEqual(dataURL.mimeType, "image/webp")
        XCTAssertThrowsError(try APIServer.decodeImage("not base64 !!!"))
        XCTAssertThrowsError(try APIServer.decodeDataURL("https://example.com/image.png"))
    }

    func testReplyAssemblerCutsStopSequenceAndExtractsJSON() {
        var reply = ReplyAssembler(stops: ["STOP"])
        _ = reply.feed("before")
        let delta = reply.feed("STOPafter")
        XCTAssertEqual(delta.content, "before")
        XCTAssertTrue(delta.stopped)
        let finished = reply.finish()
        XCTAssertEqual(finished, ReplyAssembler.Delta())
        XCTAssertEqual(ReplyAssembler.pendingStopLength("abcST", ["STOP"]), 2)
        XCTAssertEqual(ReplyAssembler.withoutOpenMarker("answer<think"), "answer")
        XCTAssertEqual(ReplyAssembler.jsonValue(in: "prefix {\"ok\":true} suffix"), "{\"ok\":true}")
    }

    private func makeModel() -> ModelDescriptor {
        ModelDescriptor(
            id: "model", name: "model", repoID: "test/model", kind: .llm,
            directory: URL(fileURLWithPath: "/tmp/model"), sizeBytes: 1, contextLength: 1024)
    }
}

private actor ManagerEngine: InferenceEngine {
    private(set) var loadedModel: ModelDescriptor?
    private(set) var loadCount = 0
    private(set) var unloadCount = 0
    private let events: [GenerationEvent]

    init(events: [GenerationEvent]) { self.events = events }

    func load(_ model: ModelDescriptor, progress: @Sendable @escaping (Double) -> Void) async throws {
        loadCount += 1
        loadedModel = model
        progress(0.5)
        progress(1)
    }

    func unload() async {
        unloadCount += 1
        loadedModel = nil
    }

    func generate(_ request: GenerationRequest, model: ModelDescriptor) -> AsyncThrowingStream<GenerationEvent, Error> {
        let events = self.events
        return .engine { continuation in
            for event in events { continuation.yield(event) }
        }
    }

    func cancel(chatID: UUID) async {}
    func cancelCurrent() async {}
}

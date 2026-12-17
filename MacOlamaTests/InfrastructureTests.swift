//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Synchronization
import XCTest
@testable import MacOlama

final class InfrastructureTests: XCTestCase {
    @MainActor
    func testRemoveDocumentKeepsOtherDocumentsWithSameName() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "MacOlamaTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let container = AppContainer(paths: AppPaths(root: root), defaults: defaults, chatStore: InMemoryChatStore())
        defer {
            container.shutdown()
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let coordinator = ConversationStreamCoordinator(container: container)
        let first = DocumentInput(name: "Pasted text", text: "first")
        let second = DocumentInput(name: "Pasted text", text: "second")
        container.activeDraft.documents = [first, second]

        coordinator.removeDocument(first.id)

        XCTAssertEqual(container.activeDraft.documents.map(\.id), [second.id])
    }

    func testCORSPolicyParsingAndAllowedOrigins() {
        XCTAssertEqual(CORSPolicy.parse(mode: "off", origins: ""), .disabled)
        XCTAssertEqual(CORSPolicy.parse(mode: "unknown", origins: ""), .localhost)
        XCTAssertEqual(
            CORSPolicy.parse(mode: "custom", origins: " https://one.test, ,https://two.test "),
            .custom(["https://one.test", "https://two.test"]))
        XCTAssertEqual(CORSPolicy.localhost.allowedOrigin(for: "http://localhost:3000"), "http://localhost:3000")
        XCTAssertEqual(CORSPolicy.localhost.allowedOrigin(for: "https://127.0.0.1"), "https://127.0.0.1")
        XCTAssertNil(CORSPolicy.localhost.allowedOrigin(for: "https://example.com"))
        XCTAssertNil(CORSPolicy.disabled.allowedOrigin(for: "http://localhost"))
    }

    func testCustomCORSIsCaseInsensitiveAndSupportsWildcard() {
        let policy = CORSPolicy.custom(["https://Example.com"])
        XCTAssertEqual(policy.allowedOrigin(for: "https://example.COM"), "https://example.COM")
        XCTAssertNil(policy.allowedOrigin(for: nil))
        XCTAssertEqual(CORSPolicy.custom(["*"]).allowedOrigin(for: "https://any.test"), "*")
    }

    func testHTTPRequestDecodeAndTextResponse() throws {
        struct Body: Decodable, Equatable { var value: String }
        let request = HTTPRequest(
            method: "POST", path: "/", query: [:], headers: [:], body: Data(#"{"value":"ok"}"#.utf8))
        XCTAssertEqual(try request.decode(Body.self), Body(value: "ok"))
        let response = HTTPResponse.text("created", status: 201)
        XCTAssertEqual(response.status, 201)
        XCTAssertEqual(response.headers["Content-Type"], "text/plain; charset=utf-8")
        guard case .data(let data) = response.body else { return XCTFail("Expected data body") }
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "created")
    }

    func testHTTPServerRoutesRequestsAndDecodesQuery() async throws {
        let port = try freePort()
        let server = HTTPServer(configuration: .init(port: port, keepAliveTimeoutSeconds: 2))
        server.route("GET", "/echo") { request in
            .text(request.query["value"] ?? "missing")
        }
        try server.start()
        defer { server.stop() }
        let url = URL(string: "http://127.0.0.1:\(port)/echo?value=hello%20world")!
        let (data, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "hello world")
    }

    func testHTTPServerEnforcesCORSOnPost() async throws {
        let port = try freePort()
        let server = HTTPServer(configuration: .init(port: port, keepAliveTimeoutSeconds: 2))
        server.route("POST", "/action") { _ in .text("done") }
        server.setCORSPolicy(.localhost)
        try server.start()
        defer { server.stop() }
        let url = URL(string: "http://127.0.0.1:\(port)/action")!

        var denied = URLRequest(url: url)
        denied.httpMethod = "POST"
        denied.setValue("https://example.com", forHTTPHeaderField: "Origin")
        let (_, deniedResponse) = try await URLSession.shared.data(for: denied)
        XCTAssertEqual((deniedResponse as? HTTPURLResponse)?.statusCode, 403)

        var allowed = URLRequest(url: url)
        allowed.httpMethod = "POST"
        allowed.setValue("http://localhost:3000", forHTTPHeaderField: "Origin")
        let (data, allowedResponse) = try await URLSession.shared.data(for: allowed)
        let http = allowedResponse as? HTTPURLResponse
        XCTAssertEqual(http?.statusCode, 200)
        XCTAssertEqual(http?.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "http://localhost:3000")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "done")
    }

    func testToolProcessCapturesOutputStdinAndExitStatus() async throws {
        let echoed = try await ToolProcess.run("/bin/echo", ["hello", "process"])
        XCTAssertEqual(echoed, "hello process")
        let stdin = try await ToolProcess.run(URL(fileURLWithPath: "/bin/cat"), [], stdin: Data("input".utf8))
        XCTAssertEqual(stdin, "input")
        let result = try await ToolProcess.runResult(URL(fileURLWithPath: "/bin/sh"), ["-c", "printf failure; exit 7"])
        XCTAssertEqual(result.output, "failure")
        XCTAssertEqual(result.status, 7)
    }

    func testToolDateRoundTripAndInvalidInput() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let text = ToolDate.string(date)
        let parsed = ToolDate.parse(text)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(ToolDate.string(parsed!), text)
        XCTAssertNotNil(ToolDate.parse("2026-12-02T18:30:00"))
        XCTAssertNil(ToolDate.parse("not a date"))
        XCTAssertTrue(ToolDate.now.hasPrefix("Now: "))
    }

    func testJXALiteralProducesValidJSONString() throws {
        let literal = JXA.literal("line\n\"quoted\"")
        let decoded = try JSONDecoder().decode(String.self, from: Data(literal.utf8))
        XCTAssertEqual(decoded, "line\n\"quoted\"")
    }

    func testCurrencyTableParsesNominalValuesAndRejectsGarbage() throws {
        let xml = """
            <ValCurs Date="02.12.2026"><Valute><CharCode>USD</CharCode><Nominal>1</Nominal><Value>80,50</Value></Valute>
            <Valute><CharCode>JPY</CharCode><Nominal>100</Nominal><Value>50,00</Value></Valute></ValCurs>
            """
        let table = try XCTUnwrap(CurrencyToolProvider.parse(Data(xml.utf8)))
        XCTAssertEqual(table.date, "02.12.2026")
        XCTAssertEqual(table.rates["RUB"], 1)
        XCTAssertEqual(table.rates["USD"], 80.5)
        XCTAssertEqual(table.rates["JPY"], 0.5)
        XCTAssertNil(CurrencyToolProvider.parse(Data("bad".utf8)))
    }

    func testModelReferenceParsesHubLinksAndDirectoryNames() {
        XCTAssertEqual(HubClient.parseRepoID("https://huggingface.co/org/model"), "org/model")
        XCTAssertEqual(HubClient.parseRepoID(" org/model "), "org/model")
        XCTAssertNil(HubClient.parseRepoID("https://example.com/org/model"))
        XCTAssertEqual(ModelReference.parse("modelscope:org/model"), .modelScope(repoID: "org/model"))
        XCTAssertEqual(ModelReference(directoryName: "org--model")?.repoID, "org/model")
    }

    func testModelCatalogRefreshesResolvesAndRemovesModels() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("org--model")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try ModelManifest(repoID: "org/model", kind: .llm, files: [], contextLength: 2048).save(to: directory)
        let catalog = ModelCatalog(modelsDirectory: root)
        await catalog.refresh()
        let models = await catalog.models
        XCTAssertEqual(models.map(\.id), ["org--model"])
        let byName = await catalog.resolve("model:latest")
        XCTAssertEqual(byName?.id, "org--model")
        try await catalog.remove(id: "org--model")
        let remaining = await catalog.models
        XCTAssertEqual(remaining, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    @MainActor
    func testCloudCatalogControlsAvailabilityAndPropertiesRefreshSeparately() async throws {
        let port = try freePort()
        let server = HTTPServer(configuration: .init(port: port, keepAliveTimeoutSeconds: 2))
        let modelID = "test-model"
        let catalog = Mutex([modelID])
        let propertiesRequests = Mutex(0)
        server.route("GET", "/models") { _ in
            let ids = catalog.withLock { $0 }
            let data = try JSONSerialization.data(withJSONObject: [
                "data": ids.map { ["id": $0, "context_window": 128_000] },
            ])
            return HTTPResponse(contentType: "application/json", data: data)
        }
        server.route("GET", "/props") { _ in
            propertiesRequests.withLock { $0 += 1 }
            let data = try JSONSerialization.data(withJSONObject: [
                "chat_template_caps": ["supports_tool_calls": true],
                "modalities": ["vision": false],
                "default_generation_settings": ["n_ctx": 64_000],
            ])
            return HTTPResponse(contentType: "application/json", data: data)
        }
        try server.start()
        defer { server.stop() }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "MacOlamaTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let container = AppContainer(paths: AppPaths(root: root), defaults: defaults, chatStore: InMemoryChatStore())
        var account = CloudAccountConfiguration()
        account.apiKey = "test-key"
        account.baseAPI = "http://127.0.0.1:\(port)"
        account.enabledModels = [modelID]
        container.settings.setCloudAccount(account, for: .deepSeek)
        defer {
            container.cloudStore(for: .deepSeek).signOut()
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }

        XCTAssertTrue(container.models.isEmpty)
        var refreshed = await container.refreshCloudModels(.deepSeek)
        XCTAssertTrue(refreshed)
        let model = try XCTUnwrap(container.models.first)
        XCTAssertTrue(container.isAvailable(model))
        XCTAssertEqual(propertiesRequests.withLock { $0 }, 0)

        refreshed = await container.refreshCloudModels(.deepSeek, includeProperties: true)
        XCTAssertTrue(refreshed)
        XCTAssertEqual(propertiesRequests.withLock { $0 }, 1)
        XCTAssertEqual(container.models.first?.contextLength, 64_000)

        catalog.withLock { $0 = [] }
        refreshed = await container.refreshCloudModels(.deepSeek)
        XCTAssertTrue(refreshed)
        XCTAssertFalse(container.isAvailable(model))
        XCTAssertEqual(propertiesRequests.withLock { $0 }, 1)
        container.checkModelAvailability(force: true)
        XCTAssertFalse(container.isAvailable(model))

        catalog.withLock { $0 = [modelID] }
        refreshed = await container.refreshCloudModels(.deepSeek)
        XCTAssertTrue(refreshed)
        XCTAssertTrue(container.isAvailable(model))
        XCTAssertEqual(propertiesRequests.withLock { $0 }, 1)
    }

    @MainActor
    func testNetworkChangeDebouncerCoalescesAndCancelsRefreshes() async throws {
        let runs = Mutex(0)
        let finished = expectation(description: "debounced refresh")
        let debouncer = NetworkChangeDebouncer(delay: .milliseconds(30)) {
            runs.withLock { $0 += 1 }
            finished.fulfill()
        }
        debouncer.schedule()
        debouncer.schedule()
        debouncer.schedule()
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(runs.withLock { $0 }, 0)
        await fulfillment(of: [finished], timeout: 1)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(runs.withLock { $0 }, 1)

        debouncer.schedule()
        debouncer.stop()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(runs.withLock { $0 }, 1)
    }

    private func freePort() throws -> Int {
        for _ in 0..<100 {
            let port = Int.random(in: 20_000..<60_000)
            if HTTPServer.portIsFree(host: "127.0.0.1", port: port) { return port }
        }
        throw XCTSkip("No free local port")
    }
}


final class APIServerIntegrationTests: XCTestCase {
    func testVersionAndModelListings() async throws {
        let server = try await makeServer()
        let (versionData, versionResponse) = try await get(server, path: "/api/version")
        XCTAssertEqual(versionResponse.statusCode, 200)
        let version = try JSONCoding.plainDecoder.decode(OllamaVersionResponse.self, from: versionData)
        XCTAssertEqual(version.version, "test-macolama")

        let (tagsData, tagsResponse) = try await get(server, path: "/api/tags")
        XCTAssertEqual(tagsResponse.statusCode, 200)
        let tags = try JSONCoding.decoder.decode(OllamaTagsResponse.self, from: tagsData)
        XCTAssertEqual(tags.models.map(\.name), ["test-model:latest"])
        XCTAssertEqual(tags.models.first?.size, 0)

        let (modelsData, modelsResponse) = try await get(server, path: "/v1/models")
        XCTAssertEqual(modelsResponse.statusCode, 200)
        let models = try JSONCoding.plainDecoder.decode(OpenAIModelList.self, from: modelsData)
        XCTAssertEqual(models.data.map(\.id), ["test-model"])
    }

    func testOllamaGenerateReturnsContentReasoningAndUsage() async throws {
        let server = try await makeServer()
        let (data, response) = try await post(
            server, path: "/api/generate", body: #"{"model":"test-model","prompt":"Hi","stream":false}"#)
        XCTAssertEqual(response.statusCode, 200)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["response"] as? String, "Hello")
        XCTAssertEqual(json["thinking"] as? String, "private")
        XCTAssertEqual(json["done_reason"] as? String, "stop")
        XCTAssertEqual(json["prompt_eval_count"] as? Int, 10)
        XCTAssertEqual(json["eval_count"] as? Int, 2)
    }

    func testOpenAIChatAndUnknownModelError() async throws {
        let server = try await makeServer()
        let (data, response) = try await post(
            server, path: "/v1/chat/completions",
            body: #"{"model":"test-model","messages":[{"role":"user","content":"Hi"}],"stream":false}"#)
        XCTAssertEqual(response.statusCode, 200)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let choices = try XCTUnwrap(json["choices"] as? [[String: Any]])
        let message = try XCTUnwrap(choices.first?["message"] as? [String: Any])
        XCTAssertEqual(message["content"] as? String, "Hello")
        let usage = try XCTUnwrap(json["usage"] as? [String: Any])
        XCTAssertEqual(usage["total_tokens"] as? Int, 12)

        let (_, missingResponse) = try await post(
            server, path: "/api/generate", body: #"{"model":"missing","prompt":"Hi","stream":false}"#)
        XCTAssertEqual(missingResponse.statusCode, 404)
    }

    private func makeServer() async throws -> APIServer {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let modelDirectory = root.appendingPathComponent("test--Test-Model")
        try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
        try ModelManifest(repoID: "test/Test-Model", kind: .llm, files: [], contextLength: 4096).save(to: modelDirectory)
        let catalog = ModelCatalog(modelsDirectory: root)
        await catalog.refresh()
        let engine = APIServerIntegrationEngine(events: [
            .token("<think>private</think>"), .token("Hello"),
            .usage(GenerationUsage(promptTokens: 10, completionTokens: 2, tokensPerSecond: 20)),
            .finished(.stop),
        ])
        let manager = EngineManager(engine: engine, configuration: .init(idleUnloadSeconds: 0))
        let server = APIServer(
            configuration: .init(port: try freePort(), version: "test"), catalog: catalog, engine: manager)
        try server.start()
        addTeardownBlock { server.stop() }
        return server
    }

    private func get(_ server: APIServer, path: String) async throws -> (Data, HTTPURLResponse) {
        let url = URL(string: "http://127.0.0.1:\(server.configuration.port)\(path)")!
        let (data, response) = try await URLSession.shared.data(from: url)
        return (data, try XCTUnwrap(response as? HTTPURLResponse))
    }

    private func post(_ server: APIServer, path: String, body: String) async throws -> (Data, HTTPURLResponse) {
        let url = URL(string: "http://127.0.0.1:\(server.configuration.port)\(path)")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, try XCTUnwrap(response as? HTTPURLResponse))
    }

    private func freePort() throws -> Int {
        for _ in 0..<100 {
            let port = Int.random(in: 20_000..<60_000)
            if HTTPServer.portIsFree(host: "127.0.0.1", port: port) { return port }
        }
        throw XCTSkip("No free local port")
    }
}

private actor APIServerIntegrationEngine: InferenceEngine {
    private(set) var loadedModel: ModelDescriptor?
    private let events: [GenerationEvent]

    init(events: [GenerationEvent]) { self.events = events }

    func load(_ model: ModelDescriptor, progress: @Sendable @escaping (Double) -> Void) async throws {
        loadedModel = model
        progress(1)
    }

    func unload() async { loadedModel = nil }

    func generate(_ request: GenerationRequest, model: ModelDescriptor) -> AsyncThrowingStream<GenerationEvent, Error> {
        let events = self.events
        return .engine { continuation in
            for event in events { continuation.yield(event) }
        }
    }

    func cancel(chatID: UUID) async {}
    func cancelCurrent() async {}
}

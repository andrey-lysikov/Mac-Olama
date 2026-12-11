//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class ModelTests: XCTestCase {
    func testDirectoryAndShortNamesAreDeterministic() {
        XCTAssertEqual(ModelDescriptor.directoryName(forRepo: "modelscope:org/model"), "modelscope--org--model")
        XCTAssertEqual(ModelDescriptor.shortName(forRepo: "Org/Qwen3-MLX"), "qwen3-mlx")
    }

    func testCompactNameDropsOnlyKnownSuffixes() {
        XCTAssertEqual(makeModel(name: "Qwen3-8B-Instruct-4bit").compactName, "Qwen3")
        XCTAssertEqual(makeModel(name: "My-Model").compactName, "My-Model")
        XCTAssertEqual(makeModel(name: "Model-bf16").compactName, "Model")
    }

    func testModelOwnersDeriveAuthorAndCommunity() {
        let owners = ModelOwners(repoID: "community/model", baseModel: "author/base")
        XCTAssertEqual(owners.author, "author")
        XCTAssertEqual(owners.community, "community")
        XCTAssertEqual(ModelOwners.baseModel(fromTags: ["base_model:org/base"]), "org/base")
    }

    func testRemoteEndpointSanitizesDirectoryName() {
        let endpoint = RemoteEndpoint(baseURL: URL(string: "http://localhost:8080")!, model: "org/model: latest")
        XCTAssertEqual(endpoint.directoryName, "remote--localhost_8080--org_model__latest")
        XCTAssertEqual(endpoint.hostAndPort, "localhost:8080")
    }

    func testManifestRoundTripAndDescriptor() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = ModelManifest(
            repoID: "org/model", kind: .llm,
            files: [.init(path: "weights.safetensors", sizeBytes: 42)], contextLength: 4096,
            downloadedAt: Date(timeIntervalSince1970: 1_700_000_000))
        try manifest.save(to: directory)
        let loaded = try ModelManifest.load(from: directory)
        XCTAssertEqual(loaded, manifest)
        XCTAssertEqual(loaded.totalSizeBytes, 42)
        let descriptor = loaded.descriptor(directory: directory)
        XCTAssertEqual(descriptor.id, "org--model")
        XCTAssertEqual(descriptor.contextLength, 4096)
        XCTAssertEqual(descriptor.sizeBytes, 42)
    }

    func testKVCacheCalculationRespectsSlidingWindow() {
        let cache = KVCacheProfile(bytesPerTokenPerLayer: 8, fullLayers: 2, slidingLayers: 1, window: 128)
        XCTAssertEqual(cache.bytes(context: 64), 1536)
        XCTAssertEqual(cache.bytes(context: 256), 5120)
    }

    func testZAIProviderUsesCodingPlanEndpoint() {
        let provider = CloudProvider.zAI
        XCTAssertEqual(provider.title, "Z.AI")
        XCTAssertEqual(provider.source, .zAI)
        XCTAssertEqual(provider.defaultBaseAPI, "https://api.z.ai/api/coding/paas/v4")
        XCTAssertEqual(provider.baseAPI(from: "").absoluteString, provider.defaultBaseAPI)
        XCTAssertEqual(
            provider.baseAPI(from: "api.z.ai/api/coding/paas/v4/").absoluteString, provider.defaultBaseAPI)
        XCTAssertEqual(
            provider.baseAPI.appending(path: provider.chatCompletionsPath).absoluteString,
            "https://api.z.ai/api/coding/paas/v4/chat/completions")
        XCTAssertEqual(CloudProvider.kimi.chatCompletionsPath, "v1/chat/completions")
        XCTAssertFalse(provider.usesOAuth)
        XCTAssertFalse(provider.checksAvailability)
        XCTAssertEqual(provider.iconName, "CloudZai")
    }

    func testZAIModelsMatchCodingPlanCatalog() async throws {
        let models = try await CloudClient.models(provider: .zAI, baseAPI: CloudProvider.zAI.baseAPI, token: "")
        XCTAssertEqual(models.map(\.id), ["glm-5.4", "glm-5.3", "glm-5.3-flash"])
        for model in models {
            XCTAssertEqual(model.contextLength, 1_000_000)
            XCTAssertEqual(model.maximumOutputTokens, 131_072)
            XCTAssertEqual(model.efforts, ["low", "high", "max"])
            XCTAssertEqual(model.defaultEffort, "max")
            XCTAssertTrue(model.supportsTools)
        }
        XCTAssertTrue(models[0].supportsImages)
        XCTAssertFalse(models[1].supportsImages)
        XCTAssertTrue(models[2].supportsImages)
    }

    func testTokenStatisticsCalculateTodayWeekMonthAndAllTime() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12)))
        var stats = CloudTokenStatistics()
        stats.record(GenerationUsage(promptTokens: 100, completionTokens: 10, tokensPerSecond: 1), at: now)
        stats.record(GenerationUsage(promptTokens: 200, completionTokens: 20, tokensPerSecond: 1), at: now.addingTimeInterval(-2 * 86_400))
        stats.record(GenerationUsage(promptTokens: 400, completionTokens: 40, tokensPerSecond: 1), at: now.addingTimeInterval(-10 * 86_400))
        stats.record(GenerationUsage(promptTokens: 800, completionTokens: 80, tokensPerSecond: 1), at: now.addingTimeInterval(-45 * 86_400))

        XCTAssertEqual(stats.totals(for: .day, now: now), CloudTokenTotals(input: 100, output: 10))
        XCTAssertEqual(stats.totals(for: .week, now: now), CloudTokenTotals(input: 300, output: 30))
        XCTAssertEqual(stats.totals(for: .month, now: now), CloudTokenTotals(input: 700, output: 70))
        XCTAssertEqual(stats.total, CloudTokenTotals(input: 1_500, output: 150))
    }

    private func makeModel(name: String) -> ModelDescriptor {
        ModelDescriptor(
            id: name, name: name, repoID: "org/\(name)", kind: .llm,
            directory: URL(fileURLWithPath: "/tmp/\(name)"), sizeBytes: 0)
    }
}

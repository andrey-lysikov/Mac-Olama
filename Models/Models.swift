//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Foundation

// EitherCodable

public protocol EitherCodable: Codable {
    associatedtype First: Codable
    associatedtype Second: Codable
    init(first: First)
    init(second: Second)
    var first: First? { get }
    var second: Second? { get }
}

extension EitherCodable {
    public static func decodeEither(from decoder: Decoder) throws -> Self {
        let c = try decoder.singleValueContainer()
        if let a = try? c.decode(First.self) { return Self(first: a) }
        return Self(second: try c.decode(Second.self))
    }

    public func encodeEither(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let first { try c.encode(first) } else if let second { try c.encode(second) }
    }
}

// ModelConfig

struct ModelConfig {
    let root: [String: Any]
    private let text: [String: Any]

    init?(data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self.root = root
        self.text = root["text_config"] as? [String: Any] ?? root
    }

    init?(directory: URL) {
        guard let data = try? Data(contentsOf: directory.appending(path: "config.json")) else { return nil }
        self.init(data: data)
    }

    func int(_ key: String) -> Int? { (text[key] as? NSNumber)?.intValue ?? (root[key] as? NSNumber)?.intValue }
    func double(_ key: String) -> Double? { (text[key] as? NSNumber)?.doubleValue ?? (root[key] as? NSNumber)?.doubleValue }
    func string(_ key: String) -> String? { text[key] as? String ?? root[key] as? String }
    func strings(_ key: String) -> [String]? { text[key] as? [String] ?? root[key] as? [String] }
}

// ModelDescriptor

public enum ModelKind: String, Codable, Sendable, CaseIterable {
    case llm
    case vlm
}

public enum ModelSource: String, Codable, Sendable, CaseIterable {
    case huggingFace = "huggingface"
    case modelScope = "modelscope"
    case remote = "remote"
    case kimi = "kimi"
    case deepSeek = "deepseek"
    case alibaba = "alibaba"
    case zAI = "zai"
    case openAI = "openai"
    case gigaChat = "gigachat"

    public var displayName: String {
        switch self {
        case .huggingFace: "Hugging Face"
        case .modelScope: "ModelScope"
        case .remote: "API"
        case .kimi: "Kimi"
        case .deepSeek: "DeepSeek"
        case .alibaba: "Alibaba"
        case .zAI: "Z.AI"
        case .openAI: "OpenAI"
        case .gigaChat: "GigaChat"
        }
    }

    // Models served over the network (user's API servers and cloud providers) route to RemoteEngine.
    public var isRemote: Bool { self != .huggingFace && self != .modelScope }

    // Managed cloud providers have their own tabs; user-added API servers stay in the local library.
    public var isCloud: Bool { self != .huggingFace && self != .modelScope && self != .remote }

    public var avatarOwner: String? {
        switch self {
        case .huggingFace: "huggingface"
        case .modelScope: "modelscope"
        case .remote, .kimi, .deepSeek, .alibaba, .zAI, .openAI, .gigaChat: nil
        }
    }

    public var symbol: String {
        switch self {
        case .huggingFace, .modelScope: "shippingbox"
        case .remote: "network"
        case .kimi, .deepSeek, .alibaba, .zAI, .openAI, .gigaChat: "cloud"
        }
    }
}

public struct ModelDescriptor: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var repoID: String
    public var source: ModelSource
    public var kind: ModelKind
    public var directory: URL
    public var sizeBytes: Int64
    public var contextLength: Int?
    public var quantization: String?
    public var supportsTools: Bool
    public var downloadedAt: Date
    public var kvCache: KVCacheProfile?
    public var baseModel: String?

    public init(
        id: String, name: String, repoID: String, source: ModelSource = .huggingFace, kind: ModelKind, directory: URL,
        sizeBytes: Int64, contextLength: Int? = nil, quantization: String? = nil,
        supportsTools: Bool = false, downloadedAt: Date = .now, kvCache: KVCacheProfile? = nil, baseModel: String? = nil
    ) {
        self.id = id
        self.name = name
        self.repoID = repoID
        self.source = source
        self.kind = kind
        self.directory = directory
        self.sizeBytes = sizeBytes
        self.contextLength = contextLength
        self.quantization = quantization
        self.supportsTools = supportsTools
        self.downloadedAt = downloadedAt
        self.kvCache = kvCache
        self.baseModel = baseModel
    }

    public static func directoryName(forRepo repoID: String) -> String {
        repoID.replacingOccurrences(of: ":", with: "--").replacingOccurrences(of: "/", with: "--")
    }

    public var owners: ModelOwners { ModelOwners(repoID: repoID, baseModel: baseModel) }

    public static func shortName(forRepo repoID: String) -> String {
        (repoID.split(separator: "/").last.map(String.init) ?? repoID).lowercased()
    }

    public var compactName: String {
        func isSuffix(_ part: Substring) -> Bool {
            let p = part.lowercased()
            if ["mlx", "gguf", "it", "instruct", "chat", "base"].contains(p) { return true }
            if p.hasPrefix("q"), p.dropFirst().first?.isNumber == true { return true }
            if p.hasSuffix("bit"), p.dropLast(3).allSatisfy(\.isNumber) { return true }
            for prefix in ["bf", "fp", "int", "iq"] where p.hasPrefix(prefix) {
                if p.dropFirst(prefix.count).allSatisfy(\.isNumber) { return true }
            }
            let size = p.hasPrefix("e") ? p.dropFirst() : p[...]
            if let last = size.last, last == "b" || last == "m" {
                let digits = size.dropLast()
                if !digits.isEmpty, digits.allSatisfy({ $0.isNumber || $0 == "." }), digits.contains(where: \.isNumber) { return true }
            }
            return false
        }
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard let cut = parts.firstIndex(where: isSuffix), cut > 0 else { return name }
        return parts[..<cut].joined(separator: "-")
    }
}

// KVCacheProfile

public struct KVCacheProfile: Codable, Sendable, Equatable, Hashable {
    public var bytesPerTokenPerLayer: Int
    public var fullLayers: Int
    public var slidingLayers: Int
    public var window: Int

    public init(bytesPerTokenPerLayer: Int, fullLayers: Int, slidingLayers: Int, window: Int) {
        self.bytesPerTokenPerLayer = bytesPerTokenPerLayer
        self.fullLayers = fullLayers
        self.slidingLayers = slidingLayers
        self.window = window
    }

    public func bytes(context: Int) -> Int64 {
        let full = Int64(fullLayers) * Int64(context)
        let sliding = Int64(slidingLayers) * Int64(min(context, window))
        return (full + sliding) * Int64(bytesPerTokenPerLayer)
    }

    public static func read(configJSON data: Data) -> KVCacheProfile? {
        guard let config = ModelConfig(data: data) else { return nil }
        func int(_ key: String) -> Int? { config.int(key) }
        guard let layers = int("num_hidden_layers"), layers > 0 else { return nil }
        let heads = int("num_attention_heads")
        guard let kvHeads = int("num_key_value_heads") ?? heads, kvHeads > 0 else { return nil }
        guard let headDim = int("head_dim") ?? heads.flatMap({ h in int("hidden_size").map { $0 / max(h, 1) } }), headDim > 0 else {
            return nil
        }
        // Keys and values, in the 16-bit type MLX keeps the cache in.
        let perLayer = 2 * kvHeads * headDim * 2
        let window = int("sliding_window") ?? 0
        var full = layers
        var sliding = 0
        if let types = config.strings("layer_types") {
            full = types.filter { $0.contains("full") }.count
            sliding = window > 0 ? types.filter { $0.contains("sliding") }.count : 0
            // Linear/recurrent layers have constant state and are skipped.
            if full == 0, sliding == 0 { full = types.filter { !$0.contains("linear") && !$0.contains("mamba") }.count }
        } else if window > 0, let pattern = int("sliding_window_pattern"), pattern > 1 {
            full = max(1, layers / pattern)
            sliding = layers - full
        }
        guard full + sliding > 0 else { return nil }
        return KVCacheProfile(bytesPerTokenPerLayer: perLayer, fullLayers: full, slidingLayers: sliding, window: max(window, 1))
    }
}

// ModelManifest

public enum ModelDefaults {
    public static func sampling(in directory: URL) -> SamplingParams {
        for name in ["generation_config.json", "config.json"] {
            guard let data = try? Data(contentsOf: directory.appending(path: name)),
                let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { continue }
            let number = { (key: String) in (root[key] as? NSNumber).map(\.doubleValue) }
            var s = SamplingParams(
                temperature: number("temperature").flatMap { $0 >= 0 ? $0 : nil }, topP: number("top_p"),
                repetitionPenalty: number("repetition_penalty"), topK: number("top_k").map(Int.init), minP: number("min_p"),
                presencePenalty: number("presence_penalty"), frequencyPenalty: number("frequency_penalty"))
            switch root["do_sample"] as? Bool {
            case false?:
                return SamplingParams(temperature: 0, repetitionPenalty: s.repetitionPenalty)
            case true?:
                // GenerationConfig: temperature 1.0, top_p 1.0, top_k 50.
                s = s.over(SamplingParams(temperature: 1, topP: 1, topK: 50))
            case nil:
                break
            }
            if s != SamplingParams() { return s }
        }
        return SamplingParams()
    }
}

public struct ModelManifest: Codable, Sendable, Equatable {
    public static let fileName = "manifest.json"
    public static let currentVersion = 1

    public struct FileEntry: Codable, Sendable, Equatable {
        public var path: String
        public var sizeBytes: Int64
        public var sha256: String?
        public init(path: String, sizeBytes: Int64, sha256: String? = nil) {
            self.path = path
            self.sizeBytes = sizeBytes
            self.sha256 = sha256
        }
    }

    public var version: Int
    public var repoID: String
    public var revision: String
    public var source: ModelSource?
    public var kind: ModelKind
    public var files: [FileEntry]
    public var contextLength: Int?
    public var quantization: String?
    public var supportsTools: Bool
    public var architectures: [String]
    public var downloadedAt: Date
    public var chatTemplateOverride: String?
    public var baseModel: String?

    public init(
        version: Int = ModelManifest.currentVersion, repoID: String, revision: String = "main", source: ModelSource? = .huggingFace,
        kind: ModelKind, files: [FileEntry], contextLength: Int? = nil, quantization: String? = nil,
        supportsTools: Bool = false, architectures: [String] = [], downloadedAt: Date = .now,
        chatTemplateOverride: String? = nil, baseModel: String? = nil
    ) {
        self.version = version
        self.repoID = repoID
        self.revision = revision
        self.source = source
        self.kind = kind
        self.files = files
        self.contextLength = contextLength
        self.quantization = quantization
        self.supportsTools = supportsTools
        self.architectures = architectures
        self.downloadedAt = downloadedAt
        self.chatTemplateOverride = chatTemplateOverride
        self.baseModel = baseModel
    }

    public var totalSizeBytes: Int64 { files.reduce(0) { $0 + $1.sizeBytes } }

    public static func load(from directory: URL) throws -> ModelManifest {
        let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
        return try JSONCoding.decoder.decode(ModelManifest.self, from: data)
    }

    public func save(to directory: URL) throws {
        let data = try JSONCoding.encoder.encode(self)
        try data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    static func kind(in directory: URL) -> ModelKind? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")) else { return nil }
        let kind = HubModelClassification.classify(configJSON: data).kind
        if kind == .vlm, let names = weightNames(in: directory), !names.contains(where: isVisionWeight) { return .llm }
        return kind
    }

    static func isVisionWeight(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.contains("vision") || name.contains("visual")
    }

    static func weightNames(in directory: URL) -> [String]? {
        let index = directory.appendingPathComponent("model.safetensors.index.json")
        if let data = try? Data(contentsOf: index),
            let map = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["weight_map"] as? [String: Any]
        {
            return Array(map.keys)
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var names: [String] = []
        for file in files where file.pathExtension == "safetensors" {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            guard let size = try? handle.read(upToCount: 8), size.count == 8 else { return nil }
            let length = size.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
            guard length < 100_000_000, let header = try? handle.read(upToCount: Int(length)),
                let json = try? JSONSerialization.jsonObject(with: header) as? [String: Any]
            else { return nil }
            names += json.keys.filter { $0 != "__metadata__" }
        }
        return names.isEmpty ? nil : names
    }

    static func kvCache(in directory: URL) -> KVCacheProfile? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")) else { return nil }
        return KVCacheProfile.read(configJSON: data)
    }

    public static func templateSupportsTools(in directory: URL) -> Bool {
        ["chat_template.jinja", "chat_template.json", "tokenizer_config.json"].contains { name in
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return false }
            return String(decoding: data, as: UTF8.self).contains("tools")
        }
    }

    // `supportsTools` and `kind` re-read each refresh; remote models report their own.
    public func descriptor(directory: URL) -> ModelDescriptor {
        let remote = source?.isRemote == true
        return ModelDescriptor(
            id: remote ? directory.lastPathComponent : ModelDescriptor.directoryName(forRepo: repoID),
            name: ModelDescriptor.shortName(forRepo: repoID),
            repoID: repoID, source: source ?? .huggingFace, kind: remote ? kind : Self.kind(in: directory) ?? kind,
            directory: directory, sizeBytes: totalSizeBytes, contextLength: contextLength, quantization: quantization,
            supportsTools: remote ? supportsTools : Self.templateSupportsTools(in: directory), downloadedAt: downloadedAt,
            kvCache: remote ? nil : Self.kvCache(in: directory), baseModel: baseModel
        )
    }
}

// ModelOwners

public struct ModelOwners: Sendable, Hashable {
    public var author: String?
    public var community: String?

    public init(author: String?, community: String?) {
        self.author = author
        self.community = community
    }

    public init(repoID: String, baseModel: String?) {
        let repo = repoID.split(separator: ":").last.map(String.init) ?? repoID
        let owner = repo.contains("/") ? repo.split(separator: "/").first.map(String.init) : nil
        let author = baseModel.flatMap { $0.contains("/") ? $0.split(separator: "/").first.map(String.init) : nil }
        self.init(author: author ?? owner, community: author != nil && author != owner ? owner : nil)
    }

    public static func baseModel(fromTags tags: [String]) -> String? {
        let values = tags.filter { $0.hasPrefix("base_model:") }.map { String($0.split(separator: ":").last ?? "") }
        return values.first { $0.contains("/") }
    }
}

// RemoteEndpoint

public struct RemoteEndpoint: Codable, Sendable, Equatable {
    public static let fileName = "remote.json"
    public var baseURL: URL
    public var model: String
    public var headers: [String: String]?
    public var responsesLite: Bool?
    public var maximumOutputTokens: Int?

    public init(
        baseURL: URL, model: String, headers: [String: String]? = nil, responsesLite: Bool? = nil,
        maximumOutputTokens: Int? = nil
    ) {
        self.baseURL = baseURL
        self.model = model
        self.headers = headers
        self.responsesLite = responsesLite
        self.maximumOutputTokens = maximumOutputTokens
    }

    public static func load(from directory: URL) throws -> RemoteEndpoint {
        try JSONCoding.decoder.decode(RemoteEndpoint.self, from: Data(contentsOf: directory.appendingPathComponent(fileName)))
    }

    public func save(to directory: URL) throws {
        try JSONCoding.encoder.encode(self).write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public var hostAndPort: String {
        let host = baseURL.host() ?? baseURL.absoluteString
        return baseURL.port.map { "\(host):\($0)" } ?? host
    }

    public var directoryName: String {
        let safe = { (s: String) in
            String(s.map { $0.isLetter || $0.isNumber || "-._".contains($0) ? $0 : "_" })
        }
        return "remote--\(safe(hostAndPort))--\(safe(model))"
    }

}

public enum JSONCoding {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
    public static let apiEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    public static let plainEncoder = JSONEncoder()
    public static let plainDecoder = JSONDecoder()
}

// ModelCatalog

public actor ModelCatalog {
    public enum Entry: Sendable, Equatable {
        case ready(ModelDescriptor)
        case broken(directory: URL, reason: String)
    }

    public let modelsDirectory: URL
    private var entries: [Entry] = []

    public init(modelsDirectory: URL) {
        self.modelsDirectory = modelsDirectory
    }

    public var models: [ModelDescriptor] {
        entries.compactMap { if case .ready(let d) = $0 { d } else { nil } }
    }

    public struct BrokenModel: Sendable, Equatable, Identifiable {
        public var directory: URL
        public var reason: String
        public var id: String { directory.lastPathComponent }
    }

    public var brokenModels: [BrokenModel] {
        entries.compactMap {
            if case .broken(let directory, let reason) = $0 { BrokenModel(directory: directory, reason: reason) } else { nil }
        }
    }

    public func removeBroken(_ model: BrokenModel) throws {
        guard model.directory.standardizedFileURL.deletingLastPathComponent() == modelsDirectory.standardizedFileURL else { return }
        try FileManager.default.removeItem(at: model.directory)
        refresh()
    }

    public func model(id: String) -> ModelDescriptor? {
        models.first { $0.id == id }
    }

    public func resolve(_ reference: String) -> ModelDescriptor? {
        let ref = reference.lowercased()
        return models.first {
            $0.id.lowercased() == ref || $0.name == ref || $0.repoID.lowercased() == ref
                || $0.name == ref.split(separator: ":").first.map(String.init)  // ollama-style "name:tag"
        }
    }

    @discardableResult
    public func refresh() -> [ModelDescriptor] {
        let fm = FileManager.default
        try? fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let dirs =
            (try? fm.contentsOfDirectory(
                at: modelsDirectory, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []

        entries = dirs.compactMap { dir in
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            do {
                let manifest = try ModelManifest.load(from: dir)
                // quick integrity check: every file present with the expected size
                for file in manifest.files {
                    let url = dir.appendingPathComponent(file.path)
                    let attrs = try? fm.attributesOfItem(atPath: url.path)
                    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
                    if size != file.sizeBytes {
                        return .broken(directory: dir, reason: "missing or truncated file: \(file.path)")
                    }
                }
                return .ready(manifest.descriptor(directory: dir))
            } catch {
                return .broken(directory: dir, reason: "manifest: \(error)")
            }
        }
        .sorted {
            switch ($0, $1) {
            case (.ready(let a), .ready(let b)): (a.source.rawValue, a.name) < (b.source.rawValue, b.name)
            case (.ready, .broken): true
            case (.broken, .ready): false
            case (.broken(let a, _), .broken(let b, _)): a.path < b.path
            }
        }
        return models
    }

    public func remove(id: String) throws {
        guard let model = model(id: id) else { return }
        try FileManager.default.removeItem(at: model.directory)
        refresh()
    }
}

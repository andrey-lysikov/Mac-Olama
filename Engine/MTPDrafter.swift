//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN
import MLXVLM

enum MTPDrafter {
    private static let registration = Task {
        await Qwen35TextMTPRegistration.register()
        await Qwen35VLMMTPRegistration.register()
        await Gemma4AssistantRegistration.register()
    }

    static let folderName = "drafter"

    static func directory(forModel directory: URL) -> URL { directory.appending(path: folderName) }

    static func isInstalled(forModel directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: self.directory(forModel: directory).appending(path: "config.json").path)
    }

    // What counts as a drafter

    static func isDrafterType(_ modelType: String) async -> Bool {
        await registration.value
        guard await MTPDrafterTypeRegistry.shared.contains(modelType) else { return false }
        let llm = await LLMModelFactory.shared.typeRegistry.contains(modelType)
        let vlm = await VLMModelFactory.shared.typeRegistry.contains(modelType)
        return !(llm || vlm)
    }

    static func modelType(inConfig config: Data) -> String? {
        // Root `model_type` only; `text_config` may differ.
        ModelConfig(data: config)?.root["model_type"] as? String
    }

    static func isDrafter(directory: URL) async -> Bool {
        guard let config = try? Data(contentsOf: directory.appending(path: "config.json")), let type = modelType(inConfig: config)
        else { return false }
        return await isDrafterType(type)
    }

    // Loading

    static func load(modelDirectory: URL) async -> (any MTPDrafterModel)? {
        if isInstalled(forModel: modelDirectory) {
            return await build(from: directory(forModel: modelDirectory), target: modelDirectory)
        }
        let config = (try? Data(contentsOf: modelDirectory.appending(path: "config.json"))) ?? Data()
        guard declaresHeads(config) else {
            return nil
        }
        guard carriesHeadWeights(in: modelDirectory) else {
            return nil
        }
        return await build(from: modelDirectory, target: modelDirectory)
    }

    struct Traits: Sendable {
        var needsGreedy: Bool
    }

    static func inspect(folder: URL, target: URL) async -> Traits? {
        guard let model = await build(from: folder, target: target) else { return nil }
        return Traits(needsGreedy: model.requiresGreedySampling)
    }

    static func build(from directory: URL, target: URL) async -> (any MTPDrafterModel)? {
        guard let own = try? Data(contentsOf: directory.appending(path: "config.json")) else {
            return nil
        }
        let (config, sees) = aligned(own, withTargetAt: target)
        await registration.value
        do {
            let base = try JSONDecoder.json5().decode(BaseConfiguration.self, from: config)
            let model = try await MTPDrafterTypeRegistry.shared.createModel(configuration: config, modelType: base.modelType)
            // A text drafter with a vision model crashes inside the library.
            guard String(reflecting: type(of: model)).hasPrefix("MLXVLM") == sees else {
                return nil
            }
            alignTensorNames(in: directory, to: model)
            try await loadWeights(modelDirectory: directory, model: model, perLayerQuantization: base.perLayerQuantization)
            return model
        } catch {
            return nil
        }
    }

    private static func aligned(_ config: Data, withTargetAt target: URL) -> (config: Data, seesImages: Bool) {
        let targetRoot = ModelConfig(directory: target)?.root ?? [:]
        let vision = targetRoot["vision_config"] as? [String: Any] ?? [:]
        guard var root = ModelConfig(data: config)?.root else { return (config, !vision.isEmpty) }
        let own = root["vision_config"] as? [String: Any] ?? [:]
        guard own.isEmpty != vision.isEmpty else { return (config, !own.isEmpty) }
        root["vision_config"] = vision
        guard let merged = try? JSONSerialization.data(withJSONObject: root) else { return (config, !own.isEmpty) }
        return (merged, !vision.isEmpty)
    }

    private static func alignTensorNames(in directory: URL, to model: any MTPDrafterModel) {
        let roots = Set(model.children().flattened().map { $0.0.split(separator: ".").first.map(String.init) ?? $0.0 })
        guard roots.count == 1, let root = roots.first else { return }
        let names = tensorNames(inModelAt: directory)
        guard !names.isEmpty, !names.contains(where: { $0.hasPrefix(root + ".") }) else { return }
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "safetensors" }
        let indexURL = directory.appending(path: "model.safetensors.index.json")
        let originalIndex = try? Data(contentsOf: indexURL)
        var stagedFiles: [URL] = []
        var backups: [(file: URL, backup: URL)] = []
        do {
            for file in files {
                let (arrays, metadata) = try loadArraysAndMetadata(url: file)
                let renamed = Dictionary(uniqueKeysWithValues: arrays.map { ("\(root).\($0.key)", $0.value) })
                let staged = directory.appending(path: "renaming-\(UUID().uuidString)-" + file.lastPathComponent)
                let backup = directory.appending(path: "renaming-backup-\(UUID().uuidString).bak")
                stagedFiles.append(staged)
                try save(arrays: renamed, metadata: metadata, url: staged)
                try fm.moveItem(at: file, to: backup)
                backups.append((file, backup))
                try fm.moveItem(at: staged, to: file)
            }
            try rewriteIndex(in: directory, prefix: root)
            for (_, backup) in backups { try? fm.removeItem(at: backup) }
        } catch {
            for (file, backup) in backups.reversed() {
                try? fm.removeItem(at: file)
                try? fm.moveItem(at: backup, to: file)
            }
            if let originalIndex { try? originalIndex.write(to: indexURL, options: .atomic) }
            print("\(directory.lastPathComponent): renaming failed — \(error.localizedDescription)")
        }
        for staged in stagedFiles { try? fm.removeItem(at: staged) }
    }

    private static func rewriteIndex(in directory: URL, prefix: String) throws {
        let url = directory.appending(path: "model.safetensors.index.json")
        guard let data = try? Data(contentsOf: url),
            var json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let map = json["weight_map"] as? [String: Any]
        else { return }
        json["weight_map"] = Dictionary(uniqueKeysWithValues: map.map { ("\(prefix).\($0.key)", $0.value) })
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
    }

    // Heads inside a checkpoint

    static func declaresHeads(_ configJSON: Data) -> Bool {
        guard let config = ModelConfig(data: configJSON) else { return false }
        return declaresHeads(in: config.root)
    }

    private static func declaresHeads(in value: Any) -> Bool {
        if let object = value as? [String: Any] {
            for (key, nested) in object {
                let name = key.lowercased()
                // Booleans bridge to `NSNumber`; not a layer count.
                if name.contains("mtp") || name.contains("nextn"), let number = nested as? NSNumber,
                    CFGetTypeID(number) != CFBooleanGetTypeID(), number.intValue > 0
                {
                    return true
                }
                if declaresHeads(in: nested) { return true }
            }
        }
        if let array = value as? [Any] { return array.contains { declaresHeads(in: $0) } }
        return false
    }

    static func carriesHeadWeights(in directory: URL) -> Bool {
        tensorNames(inModelAt: directory).contains { name in
            name.split(separator: ".").contains { $0 == "mtp" || $0.hasPrefix("nextn") }
        }
    }

    private static func tensorNames(inModelAt directory: URL) -> [String] {
        if let data = try? Data(contentsOf: directory.appending(path: "model.safetensors.index.json")) {
            let names = tensorNames(indexJSON: data)
            if !names.isEmpty { return names }
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "safetensors" }.flatMap { file -> [String] in
            guard let mapped = try? Data(contentsOf: file, options: .mappedIfSafe) else { return [] }
            return tensorNames(safetensorsHead: Data(mapped.prefix(1 << 20)))
        }
    }

    static func tensorNames(indexJSON: Data) -> [String] {
        guard let map = (try? JSONSerialization.jsonObject(with: indexJSON) as? [String: Any])?["weight_map"] as? [String: Any]
        else { return [] }
        return Array(map.keys)
    }

    static func tensorNames(safetensorsHead data: Data) -> [String] {
        guard data.count > 8 else { return [] }
        let length = data.prefix(8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard length > 0, Int(length) + 8 <= data.count else { return [] }
        let header = data.dropFirst(8).prefix(Int(length))
        return Array(((try? JSONSerialization.jsonObject(with: header)) as? [String: Any])?.keys ?? [:].keys)
    }
}

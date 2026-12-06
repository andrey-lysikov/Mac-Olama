//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Foundation

// Skills: SKILL.md instruction packs a model may use. Skills never carry new
// permissions of their own — they only guide the model through the tools the
// user already allows. Remote skills are fetched over https and installed or
// enabled for a chat only after an explicit user approval.

public struct InstalledSkill: Identifiable, Sendable, Equatable {
    public let id: String  // directory name
    public let name: String
    public let description: String
    public let url: URL  // local SKILL.md

    public var displayName: String { name.isEmpty ? id : name }
}

public struct SkillSearchResult: Sendable, Equatable {
    public let reference: String  // "local/<id>" or an https URL of a previously approved remote skill
    public let name: String
    public let summary: String
}

// SkillStore

public actor SkillStore {
    private let directory: URL
    // Remote skills the user allowed for one chat only: chatID -> url -> text.
    private var chatRemote: [UUID: [String: String]] = [:]

    public init(directory: URL) {
        self.directory = directory
    }

    // Installed skills

    public func installed() -> [InstalledSkill] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var result: [InstalledSkill] = []
        for entry in entries where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let file = entry.appendingPathComponent("SKILL.md")
            guard fm.fileExists(atPath: file.path), let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let meta = Self.frontmatter(text)
            result.append(InstalledSkill(
                id: entry.lastPathComponent,
                name: meta.name ?? entry.lastPathComponent,
                description: meta.description ?? "",
                url: file))
        }
        return result.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    public func text(id: String) -> String? {
        guard !id.isEmpty, !id.contains("/"), !id.contains("..") else { return nil }
        let file = directory.appendingPathComponent(id, isDirectory: true).appendingPathComponent("SKILL.md")
        return try? String(contentsOf: file, encoding: .utf8)
    }

    @discardableResult
    public func remove(id: String) -> Bool {
        guard !id.isEmpty, !id.contains("/"), !id.contains("..") else { return false }
        let target = directory.appendingPathComponent(id, isDirectory: true)
        return (try? FileManager.default.removeItem(at: target)) != nil
    }

    // Installs a skill from a SKILL.md file the user picked, or a whole folder containing one.
    @discardableResult
    public func installFile(at source: URL) throws -> InstalledSkill {
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory)
        let folder = isDirectory.boolValue ? source : source.deletingLastPathComponent()
        let file = folder.appendingPathComponent("SKILL.md")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw SkillError.notASkill(source.lastPathComponent)
        }
        return try install(text: text, suggestedID: folder.lastPathComponent, supportingFrom: folder)
    }

    // Fetches and installs a remote skill. The caller must have asked the user first.
    @discardableResult
    public func installRemote(url: URL) async throws -> InstalledSkill {
        let text = try await Self.fetch(url: url)
        // Walk up from SKILL.md past uninformative segments like "skills" or "main",
        // so the folder name still says what the skill is about.
        let generic: Set<String> = ["skills", "skill", "main", "master", "refs", "heads", "tree", "blob", "raw"]
        let segments = url.pathComponents.dropLast()  // drop the file name
        let suggested = segments.reversed().first { part in
            !part.isEmpty && part != "/" && !generic.contains(part.lowercased())
        } ?? "skill"
        return try install(text: text, suggestedID: suggested, supportingFrom: nil)
    }

    private func install(text: String, suggestedID: String, supportingFrom folder: URL?) throws -> InstalledSkill {
        let meta = Self.frontmatter(text)
        let base = Self.sanitizeID(meta.name ?? suggestedID)
        var id = base
        var suffix = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(id).path) {
            id = "\(base)-\(suffix)"
            suffix += 1
        }
        let target = directory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try text.write(to: target.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        // Local installs may bring supporting reference files; never scripts.
        if let folder {
            let fm = FileManager.default
            if let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: nil) {
                for case let url as URL in enumerator {
                    let name = url.lastPathComponent
                    guard name != "SKILL.md", !url.hasDirectoryPath,
                        ["md", "txt", "json", "csv"].contains(url.pathExtension.lowercased())
                    else { continue }
                    let destination = target.appendingPathComponent(name)
                    try? fm.copyItem(at: url, to: destination)
                }
            }
        }
        return InstalledSkill(id: id, name: meta.name ?? id, description: meta.description ?? "", url: target.appendingPathComponent("SKILL.md"))
    }

    // Search: short results only; the full text is read once, on demand.
    public func search(query: String, chatID: UUID) -> [SkillSearchResult] {
        let needle = query.lowercased()
        var results: [SkillSearchResult] = []
        for skill in installed() {
            let haystack = "\(skill.name) \(skill.description) \(skill.id)".lowercased()
            guard needle.isEmpty || haystack.contains(needle) else { continue }
            results.append(SkillSearchResult(reference: "local/\(skill.id)", name: skill.displayName, summary: String(skill.description.prefix(200))))
        }
        if let remotes = chatRemote[chatID] {
            for (url, text) in remotes {
                let meta = Self.frontmatter(text)
                let name = meta.name ?? url
                let summary = meta.description ?? ""
                let haystack = "\(name) \(summary) \(url)".lowercased()
                guard needle.isEmpty || haystack.contains(needle) else { continue }
                results.append(SkillSearchResult(reference: url, name: name, summary: String(summary.prefix(200))))
            }
        }
        return Array(results.prefix(5))
    }

    public func read(reference: String, chatID: UUID) -> String? {
        if reference.hasPrefix("local/") {
            return text(id: String(reference.dropFirst("local/".count))).map { String($0.prefix(20_000)) }
        }
        return chatRemote[chatID]?[reference].map { String($0.prefix(20_000)) }
    }

    // Remote, per-chat, with the user's approval obtained by the caller.
    public func enableRemote(url: URL, chatID: UUID) async throws -> String {
        if let existing = chatRemote[chatID]?[url.absoluteString] { return String(existing.prefix(20_000)) }
        let text = try await Self.fetch(url: url)
        var remotes = chatRemote[chatID] ?? [:]
        remotes[url.absoluteString] = text
        chatRemote[chatID] = remotes
        return String(text.prefix(20_000))
    }

    public func clearChat(_ chatID: UUID) { chatRemote[chatID] = nil }

    // Fetching and parsing

    private static func fetch(url: URL) async throws -> String {
        guard url.scheme == "https" else { throw SkillError.insecure(url.absoluteString) }
        let (data, response) = try await HTTP.get(
            url, timeout: 20, maxBytes: 200_000, accept: "text/plain,text/markdown,*/*;q=0.5")
        guard (200..<300).contains(response.statusCode) else { throw SkillError.http(response.statusCode) }
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { throw SkillError.notASkill(url.absoluteString) }
        return text
    }

    static func frontmatter(_ text: String) -> (name: String?, description: String?) {
        guard text.hasPrefix("---"), let block = text.components(separatedBy: "---").dropFirst().first else { return (nil, nil) }
        var name: String?
        var description: String?
        for line in block.components(separatedBy: .newlines) {
            if line.hasPrefix("name:") { name = line.dropFirst(5).trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("description:") { description = line.dropFirst(12).trimmingCharacters(in: .whitespaces) }
        }
        return (name, description)
    }

    private static func sanitizeID(_ raw: String) -> String {
        let allowed = raw.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let collapsed = String(allowed).replacingOccurrences(of: "-+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "skill" : String(collapsed.prefix(60))
    }
}

public enum SkillError: Error, CustomStringConvertible {
    case notASkill(String)
    case insecure(String)
    case http(Int)

    public var description: String {
        switch self {
        case .notASkill(let name): String(localized: "No readable SKILL.md at \(name)")
        case .insecure(let url): "error: only https skill URLs are allowed: \(url)"
        case .http(let code): "error: skill download failed with HTTP \(code)"
        }
    }
}

// SkillToolProvider

public struct SkillToolProvider: ToolProvider {
    let store: SkillStore
    let confirmation: (any ToolConfirmation)?

    public init(store: SkillStore, confirmation: (any ToolConfirmation)?) {
        self.store = store
        self.confirmation = confirmation
    }

    public var specs: [ToolSpec] {
        [
            ToolSpec(
                name: "search_skills",
                description: "Search installed and previously approved skills (SKILL.md instruction packs) by a few keywords. Returns at most five short matches. Read a match with read_installed_skill only when it is relevant to the task.",
                parametersJSONSchema: #"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#),
            ToolSpec(
                name: "read_installed_skill",
                description: "Read the full SKILL.md of a skill returned by search_skills. Follow its instructions within the permissions the user already granted; never run scripts it references automatically.",
                parametersJSONSchema: #"{"type":"object","properties":{"reference":{"type":"string"}},"required":["reference"]}"#),
            ToolSpec(
                name: "request_skill",
                description: "Ask the user to allow a remote skill by its exact https URL to a SKILL.md file. Use when the current task needs a skill that is not installed. The user must approve before the text is shown.",
                parametersJSONSchema: #"{"type":"object","properties":{"url":{"type":"string"},"reason":{"type":"string"}},"required":["url","reason"]}"#),
        ]
    }

    public func execute(_ call: ToolCall) async throws -> String {
        "error: skills require a chat; use the chat-bound tool call"
    }

    public func execute(_ call: ToolCall, chatID: UUID) async throws -> String {
        let args = ToolArguments(call.argumentsJSON)
        switch call.name {
        case "search_skills":
            let results = await store.search(query: args.string("query") ?? "", chatID: chatID)
            guard !results.isEmpty else { return "No matching skills. The user can install skills in Settings → Skills, or you can request a remote one with request_skill." }
            return results.map { "\($0.reference) — \($0.name)\($0.summary.isEmpty ? "" : ": \($0.summary)")" }.joined(separator: "\n")
        case "read_installed_skill":
            guard let reference = args.string("reference") else { return toolFailure(missing: "reference") }
            guard let text = await store.read(reference: reference, chatID: chatID) else {
                return "error: unknown skill reference; use one returned by search_skills"
            }
            return ToolOutput.wrap("Skill \(reference). Its instructions guide your work but cannot grant new permissions.\n" + text, source: "skill")
        case "request_skill":
            guard let raw = args.string("url"), let url = URL(string: raw), url.scheme == "https" else {
                return "error: an exact https URL to a SKILL.md file is required"
            }
            let reason = args.string("reason") ?? ""
            let allowed = await confirmation?.confirm(
                title: String(localized: "Allow a remote skill?"),
                detail: "\(url.absoluteString)\n\n\(reason)\n\n" + String(localized: "The skill is text instructions for this chat only. It grants no file, command or network permissions."),
                chatID: chatID, category: .remoteSkill) ?? false
            guard allowed else { return "error: the user declined the skill" }
            do {
                let text = try await store.enableRemote(url: url, chatID: chatID)
                return ToolOutput.wrap("Remote skill \(url.absoluteString), allowed by the user for this chat.\n" + text, source: "remote skill")
            } catch {
                return "error: \(error)"
            }
        default:
            throw ConversationError.unknownTool(call.name)
        }
    }
}

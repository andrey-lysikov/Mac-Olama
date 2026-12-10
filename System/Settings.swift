//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Foundation

// AppPaths

public struct AppPaths: Sendable {
    public static let appFolderName = "Mac-Olama"

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static func standard() -> AppPaths {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return AppPaths(root: base.appendingPathComponent(appFolderName, isDirectory: true))
    }

    public var models: URL { root.appendingPathComponent("models", isDirectory: true) }
    public var downloads: URL { root.appendingPathComponent("downloads", isDirectory: true) }
    public var database: URL { root.appendingPathComponent("db", isDirectory: true) }
    public var attachments: URL { root.appendingPathComponent("attachments", isDirectory: true) }
    public var logs: URL { root.appendingPathComponent("logs", isDirectory: true) }
    public var icons: URL { root.appendingPathComponent("icons", isDirectory: true) }
    public var coding: URL { root.appendingPathComponent("coding", isDirectory: true) }
    // User-installed skills: one directory per skill with a SKILL.md inside.
    public var skills: URL { root.appendingPathComponent("skills", isDirectory: true) }

    public func createAll() throws {
        for dir in [root, models, downloads, database, attachments, logs, icons, coding, skills] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

// SettingsKeys

public enum SettingsKey: String, CaseIterable, Sendable {
    case activeModelID = "activeModelID"
    case activeChatID = "activeChatID"
    case idleUnloadSeconds = "idleUnloadSeconds"  // Double, default 300
    case launchAtLogin = "launchAtLogin"  // Bool, default false
    case apiServerPort = "apiServerPort"  // Int, default 11434
    case toolsEnabled = "toolsEnabled"  // Bool, default false
    case searchProvider = "searchProvider"  // String: "duckduckgo" (default) or "google"
    case fileToolsEnabled = "fileToolsEnabled"  // Bool, default false
    case shortcutsToolEnabled = "shortcutsToolEnabled"  // Bool, default false
    case allowedFolders = "allowedFolders"  // [String] absolute paths the file tools may access
    case modelContextTokens = "modelContextTokens"  // [model id: Int]; 0 = model maximum
    case panelGeometry = "panelGeometry"  // [Double]: left, bottom, width, max height, format
    case pendingDownloads = "pendingDownloads"  // Data: JSON of unfinished downloads
    case lastAppUpdateCheck = "lastAppUpdateCheck"  // Date?
    case lastModelUpdateCheck = "lastModelUpdateCheck"  // Date?
    case sidebarWidth = "sidebarWidth"  // Double: width of the chat list column
    case sidebarModelsExpanded = "sidebarModelsExpanded"  // Bool: models block in the sidebar is unfolded
    case chatFontSize = "chatFontSize"  // Double: transcript text size, ⌘+ / ⌘−
    case remoteTokens = "remoteTokens"  // [model id: token] for API models
    case extraTools = "extraTools"  // [String]: enabled `ExtraTool` raw values
    case huggingFaceToken = "huggingFaceToken"  // String?: Hugging Face token
    case modelTemperatures = "modelTemperatures"  // [model id: Double]; missing = model default
    case modelOutputTokens = "modelOutputTokens"  // [model id: Int]; cloud output cap, missing = 8192
    case apiServerEnabled = "apiServerEnabled"  // Bool: API server on
    case apiBindHost = "apiBindHost"  // String: listen address
    case apiCORSMode = "apiCORSMode"  // String: localhost, off or custom
    case apiCORSOrigins = "apiCORSOrigins"  // String: comma-separated custom origins
    case hotkeyKeyCode = "hotkeyKeyCode"  // Int: panel shortcut key; 0 = none
    case hotkeyModifiers = "hotkeyModifiers"  // Int: Carbon modifier mask of that shortcut
    case chatsHotkeyKeyCode = "chatsHotkeyKeyCode"  // Int: chats window shortcut key; 0 = none
    case chatsHotkeyModifiers = "chatsHotkeyModifiers"  // Int: Carbon modifier mask of that shortcut
    case toolIterations = "toolIterations"  // Int: tool rounds before answering
    case pageCharacters = "pageCharacters"  // Int: web page characters given to the model
    case searchResults = "searchResults"  // Int: how many results a web search returns
    case reasoningShown = "reasoningShown"  // [String]: models with visible thinking
    case greedyDrafters = "greedyDrafters"  // [String]: drafters needing greedy decoding
    case speculativeModels = "speculativeModels"  // [String]: models using MTP speculation
    case downloadSpeedLimitMBps = "downloadSpeedLimitMBps"  // Int, MB/s cap for all network requests; 0 = unlimited
    case preferredLanguage = "preferredLanguage"  // String: reply language; empty = user's
    case appearance = "appearance"  // String: "system" (default), "light" or "dark"
    case spotlightModeEnabled = "spotlightModeEnabled"  // Bool: local actions in the quick panel
    case spotlightAppsEnabled = "spotlightAppsEnabled"  // Bool: app names and launch commands
    case spotlightCommandsEnabled = "spotlightCommandsEnabled"  // Bool: shell commands in the panel or Terminal
    case spotlightCalculatorEnabled = "spotlightCalculatorEnabled"  // Bool: local arithmetic
    case spotlightCurrencyEnabled = "spotlightCurrencyEnabled"  // Bool: local currency conversion
    case spotlightCurrency = "spotlightCurrency"  // String: default conversion target, RUB
    case spotlightConvertersEnabled = "spotlightConvertersEnabled"  // Bool: units + currencies
    case spotlightTimeEnabled = "spotlightTimeEnabled"  // Bool: world clock, dates, timers
    case spotlightFilesEnabled = "spotlightFilesEnabled"  // Bool: file search, websites, system settings
    case spotlightActionsEnabled = "spotlightActionsEnabled"  // Bool: clipboard, reminders, system commands
    case voiceInputEnabled = "voiceInputEnabled"  // Bool: the microphone button next to the paperclip
    case voiceAutoSend = "voiceAutoSend"  // Bool: send dictated text after a pause
    case modelThinkingEffort = "modelThinkingEffort"  // [model id: String]: low/high/max; missing = server default
    case cloudAccounts = "cloudAccounts"  // [provider id: Data]: JSON cloud account, model selection and OAuth tokens
    case cloudTokenStatistics = "cloudTokenStatistics"  // [provider id: Data]: JSON total and timestamped token usage
    case tokenStatistics = "tokenStatistics"  // ["local"/"api": Data]: JSON total and timestamped token usage
    case chatProjectPaths = "chatProjectPaths"  // [chat id: absolute project path] for coding tools
    case codingTaskStates = "codingTaskStates"  // [chat id: persistent goal, plan and verification state]
    case codingVerificationStatus = "codingVerificationStatus"  // [chat id: required/passed/failed/unavailable/declined]
    case chatPermissionModes = "chatPermissionModes"  // [chat id: PermissionMode raw value]
    case defaultPermissionMode = "defaultPermissionMode"  // PermissionMode assigned when a chat is created
    case cloudTimeoutRetries = "cloudTimeoutRetries"  // Int: automatic retries after temporary cloud request failures
    case compactionPromptOptOuts = "compactionPromptOptOuts"  // [String]: chats that declined compaction prompts
}

public enum PermissionMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case ask
    case acceptEdits
    case bypass

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ask: String(localized: "Ask", table: "System")
        case .acceptEdits: String(localized: "Routine Automatically", table: "System")
        case .bypass: String(localized: "Allow Everything", table: "System")
        }
    }

    public var symbol: String {
        switch self {
        case .ask: "shield"
        case .acceptEdits: "square.and.pencil"
        case .bypass: "checkmark.shield"
        }
    }

    // "Routine Automatically": routine actions run silently; deletion needs the explicit bypass mode.
    public func allowsAutomatically(_ category: ToolApprovalCategory) -> Bool {
        switch self {
        case .ask: false
        case .acceptEdits: category == .fileEdit || category == .command
        case .bypass: true
        }
    }
}

public enum SettingsDefaults {
    public static let idleUnloadSeconds: TimeInterval = 300
    public static let apiServerPort = 11434
    public static let apiBindHost = "127.0.0.1"
    public static let apiCORSMode = "localhost"
    public static let downloadConcurrentFiles = 2
    public static let toolIterations = 50
    public static let chatFontSize: Double = 13
    public static let chatFontSizeRange: ClosedRange<Double> = 9...24
    public static let hotkeyKeyCode = 49  // kVK_Space
    public static let hotkeyModifiers = 2048  // optionKey
    public static let chatsHotkeyKeyCode = 49  // kVK_Space
    public static let chatsHotkeyModifiers = 2048 + 512  // optionKey | shiftKey
    public static let pageCharacters = 12_000
    public static let searchResults = 8
    public static let searchProvider = "duckduckgo"
    public static let cloudTimeoutRetries = 3

    public static var registration: [String: Any] {
        [
            SettingsKey.idleUnloadSeconds.rawValue: idleUnloadSeconds,
            SettingsKey.launchAtLogin.rawValue: false,
            SettingsKey.apiServerPort.rawValue: apiServerPort,
            SettingsKey.apiServerEnabled.rawValue: true,
            SettingsKey.apiCORSMode.rawValue: apiCORSMode,
            SettingsKey.apiCORSOrigins.rawValue: "",
            SettingsKey.toolsEnabled.rawValue: false,
            SettingsKey.searchProvider.rawValue: searchProvider,
            SettingsKey.hotkeyKeyCode.rawValue: hotkeyKeyCode,
            SettingsKey.hotkeyModifiers.rawValue: hotkeyModifiers,
            SettingsKey.chatsHotkeyKeyCode.rawValue: chatsHotkeyKeyCode,
            SettingsKey.chatsHotkeyModifiers.rawValue: chatsHotkeyModifiers,
            SettingsKey.fileToolsEnabled.rawValue: false,
            SettingsKey.shortcutsToolEnabled.rawValue: false,
            SettingsKey.allowedFolders.rawValue: [String](),
            SettingsKey.extraTools.rawValue: [String](),
            SettingsKey.remoteTokens.rawValue: [String: String](),
            SettingsKey.sidebarWidth.rawValue: 260.0,
            SettingsKey.chatFontSize.rawValue: SettingsDefaults.chatFontSize,
            SettingsKey.downloadSpeedLimitMBps.rawValue: 0,
            SettingsKey.preferredLanguage.rawValue: "",
            SettingsKey.appearance.rawValue: "system",
            SettingsKey.spotlightModeEnabled.rawValue: false,
            SettingsKey.spotlightAppsEnabled.rawValue: true,
            SettingsKey.spotlightCommandsEnabled.rawValue: true,
            SettingsKey.spotlightCalculatorEnabled.rawValue: true,
            SettingsKey.spotlightCurrencyEnabled.rawValue: true,
            SettingsKey.spotlightCurrency.rawValue: "RUB",
            SettingsKey.spotlightConvertersEnabled.rawValue: true,
            SettingsKey.spotlightTimeEnabled.rawValue: true,
            SettingsKey.spotlightFilesEnabled.rawValue: true,
            SettingsKey.spotlightActionsEnabled.rawValue: true,
            SettingsKey.voiceInputEnabled.rawValue: true,
            SettingsKey.voiceAutoSend.rawValue: false,
            SettingsKey.cloudTimeoutRetries.rawValue: cloudTimeoutRetries,
        ]
    }
}

// RemoteTokens

public enum RemoteTokens {
    private static var defaults: UserDefaults {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing"),
            let suite = ProcessInfo.processInfo.environment["MAC_OLAMA_UI_TEST_DEFAULTS_SUITE"],
            let defaults = UserDefaults(suiteName: suite)
        { return defaults }
#endif
        return .standard
    }

    public static func token(for modelID: String) -> String? {
        let tokens = defaults.dictionary(forKey: SettingsKey.remoteTokens.rawValue) as? [String: String]
        return tokens?[modelID].flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func set(_ token: String?, for modelID: String) {
        var tokens = defaults.dictionary(forKey: SettingsKey.remoteTokens.rawValue) as? [String: String] ?? [:]
        if let token, !token.isEmpty { tokens[modelID] = token } else { tokens[modelID] = nil }
        defaults.set(tokens, forKey: SettingsKey.remoteTokens.rawValue)
    }
}

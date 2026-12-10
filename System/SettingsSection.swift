//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

struct SettingsSectionView: View {
    @Environment(AppContainer.self) private var container
    @State private var draft = GlobalHotkey.Combination(keyCode: 0, modifiers: 0)
    @State private var recording = false
    @State private var chatsDraft = GlobalHotkey.Combination(keyCode: 0, modifiers: 0)
    @State private var chatsRecording = false
    @State private var installedSkills: [InstalledSkill] = []
    @State private var skillURL = ""
    @State private var skillError: String?

    private static let shortcutControlHeight: CGFloat = 28
    private static let headerInset: CGFloat = 4
    private static let pageSizes = [4000, 8000, 12000, 20000, 30000, 60000]
    private static let toolRounds = [10, 25, 50, 75, 100, 125, 150]
    private static let idleTimeouts: [(String, TimeInterval)] = [
        (String(localized: "1 minute", table: "System"), 60), (String(localized: "5 minutes", table: "System"), 300), (String(localized: "15 minutes", table: "System"), 900),
        (String(localized: "1 hour", table: "System"), 3600),
        // Zero means the model is loaded at launch and stays resident.
        (String(localized: "Do not unload", table: "System"), 0),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                group(String(localized: "General Settings", table: "System")) { preferences }
                group(String(localized: "Quick panel", table: "System")) { quickPanel }
                pluginGroups
                group(String(localized: "Skills", table: "System")) { skills }
                group(String(localized: "API Access", table: "System")) { apiAccess }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectHidden(true, for: .top)  // no band under the toolbar, as in the chat
        .onAppear(perform: loadDraft)
        .onAppear { Task { installedSkills = await container.skills.installed() } }
        // Restore the live shortcut after recording.
        .onChange(of: recording) { _, listening in if !listening { container.restoreHotkey() } }
        .onChange(of: chatsRecording) { _, listening in if !listening { container.restoreHotkey() } }
    }

    private func loadDraft() {
        draft = container.hotkey
        chatsDraft = container.chatsHotkey
    }

    private static let languages: [(String, String)] = [
        (String(localized: "Automatic", table: "System"), ""),
        ("English", "English"), ("Русский", "Russian"), ("Deutsch", "German"), ("Français", "French"),
        ("Español", "Spanish"), ("Italiano", "Italian"), ("Português", "Portuguese"), ("Polski", "Polish"),
        ("Türkçe", "Turkish"), ("Українська", "Ukrainian"), ("中文", "Chinese"), ("日本語", "Japanese"), ("한국어", "Korean"),
    ]

    // Sections

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 12) {
            pickerRow(
                String(localized: "Preferred language", table: "System"),
                help: String(localized: "Every model answers in this language unless a chat asks for another", table: "System"),
                width: 160,
                get: { container.settings.preferredLanguage }, set: { container.setPreferredLanguage($0) },
                options: Self.languages
            )
            pickerRow(
                String(localized: "Theme", table: "System"),
                help: String(localized: "Applies to the chats window and the quick panel", table: "System"),
                width: 160,
                get: { container.settings.appearance }, set: { container.setAppearance($0) },
                options: [
                    (String(localized: "Automatic", table: "System"), "system"),
                    (String(localized: "Light", table: "System"), "light"),
                    (String(localized: "Dark", table: "System"), "dark"),
                ]
            )
            Divider()
            pickerRow(
                String(localized: "Default for New Chats", table: "System"),
                help: String(localized: "How model plugin actions are approved in a newly created chat", table: "System"),
                width: 280,
                get: { container.settings.defaultPermissionMode }, set: { container.settings.defaultPermissionMode = $0 },
                options: PermissionMode.allCases.map { ($0.title, $0) }
            )
            pickerRow(
                String(localized: "Cloud Request Retries", table: "System"),
                help: String(localized: "How many times a cloud model request is repeated after a timeout or temporary connection failure", table: "System"),
                width: 100,
                get: { container.settings.cloudTimeoutRetries }, set: { container.setCloudTimeoutRetries($0) },
                options: [3, 5, 10].map { ("\($0)", $0) }
            )
            Divider()
            unloading
            pickerRow(
                String(localized: "Speed limit", table: "System"), help: String(localized: "Caps the download speed of all network requests", table: "System"),
                width: 140,
                get: { container.settings.downloadSpeedLimitMBps }, set: { container.setDownloadSpeedLimit($0) },
                options: Self.speedLimits
            )
            Divider()
            switchRow(
                String(localized: "Microphone button", table: "System"),
                help: String(localized: "Dictate a question next to the paperclip, in the chats window and the panel", table: "System"),
                get: { container.settings.voiceInputEnabled }, set: { container.setVoiceInputEnabled($0) })
            switchRow(
                String(localized: "Send after a pause", table: "System"),
                help: String(localized: "A dictated question goes out by itself when you stop speaking", table: "System"),
                indented: true,
                get: { container.settings.voiceAutoSend }, set: { container.setVoiceAutoSend($0) })
        }
    }

    private var quickPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            row(String(localized: "Open the panel with", table: "System"), help: String(localized: "Double-click the field, then press the keys", table: "System")) {
                ShortcutField(
                    identifier: "settings.hotkey.panel", label: String(localized: "Open the panel with", table: "System"),
                    combination: $draft, recording: $recording, applied: container.hotkey,
                    onCommit: { container.setHotkey($0) }, onCancel: { draft = container.hotkey }
                )
                .frame(width: 110, height: Self.shortcutControlHeight)
                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            row(String(localized: "Open the chats window with", table: "System"), help: String(localized: "Double-click the field, then press the keys", table: "System")) {
                ShortcutField(
                    identifier: "settings.hotkey.chats", label: String(localized: "Open the chats window with", table: "System"),
                    combination: $chatsDraft, recording: $chatsRecording, applied: container.chatsHotkey,
                    onCommit: { container.setChatsHotkey($0) }, onCancel: { chatsDraft = container.chatsHotkey }
                )
                .frame(width: 110, height: Self.shortcutControlHeight)
                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 8))
            }
            Divider()
            switchRow(
                String(localized: "Spotlight mode", table: "System"),
                help: String(localized: "Run apps, calculate and convert currencies in the quick panel without a model", table: "System"),
                get: { container.settings.spotlightModeEnabled }, set: { container.setSpotlightModeEnabled($0) })
            Divider()
            switchRow(
                String(localized: "Applications", table: "System"),
                help: String(localized: "Complete an app name; Enter opens it, Tab accepts the completion", table: "System"),
                indented: true,
                get: { container.settings.spotlightAppsEnabled }, set: { container.setSpotlightAppsEnabled($0) })
                .disabled(!container.settings.spotlightModeEnabled)
            switchRow(
                String(localized: "Terminal commands", table: "System"),
                help: String(localized: "Run commands here or in Terminal; output stays in the panel", table: "System"),
                indented: true,
                get: { container.settings.spotlightCommandsEnabled }, set: { container.setSpotlightCommandsEnabled($0) })
                .disabled(!container.settings.spotlightModeEnabled)
            switchRow(
                Self.title(of: .calculator), help: String(localized: "Arithmetic appears as you type; Enter copies the result", table: "System"),
                indented: true,
                get: { container.settings.spotlightCalculatorEnabled }, set: { container.setSpotlightCalculatorEnabled($0) })
                .disabled(!container.settings.spotlightModeEnabled)
            switchRow(
                String(localized: "Converters", table: "System"),
                help: String(localized: "Units (10 km in miles) and currencies (100aed) at official Bank of Russia rates", table: "System"),
                indented: true,
                get: { container.settings.spotlightConvertersEnabled }, set: { container.setSpotlightConvertersEnabled($0) })
                .disabled(!container.settings.spotlightModeEnabled)
            pickerRow(
                String(localized: "Convert to", table: "System"),
                help: String(localized: "The destination for entries such as 100aed; official Bank of Russia rates", table: "System"),
                width: 100,
                get: { container.settings.spotlightCurrency }, set: { container.setSpotlightCurrency($0) },
                options: ["RUB", "USD", "EUR", "AED", "CNY", "GBP", "JPY"].map { ($0, $0) }
            )
            .padding(.leading, 18)
            .disabled(!container.settings.spotlightModeEnabled || !container.settings.spotlightConvertersEnabled)
            switchRow(
                String(localized: "Time and dates", table: "System"),
                help: String(localized: "World clock (time in Tokyo), dates and timers", table: "System"),
                indented: true,
                get: { container.settings.spotlightTimeEnabled }, set: { container.setSpotlightTimeEnabled($0) })
                .disabled(!container.settings.spotlightModeEnabled)
            switchRow(
                String(localized: "Files and sites", table: "System"),
                help: String(localized: "Find files, open websites and System Settings panes", table: "System"),
                indented: true,
                get: { container.settings.spotlightFilesEnabled }, set: { container.setSpotlightFilesEnabled($0) })
                .disabled(!container.settings.spotlightModeEnabled)
            switchRow(
                String(localized: "Actions", table: "System"),
                help: String(localized: "Copy text, add reminders and run system commands (lock, volume, sleep)", table: "System"),
                indented: true,
                get: { container.settings.spotlightActionsEnabled }, set: { container.setSpotlightActionsEnabled($0) })
                .disabled(!container.settings.spotlightModeEnabled)
        }
    }

    private var pluginGroups: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Model Plugins", table: "System")).font(.headline)
                Text(String(localized: "What a model may use while it answers. Each plugin is off until you turn it on.", table: "System"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.leading, Self.headerInset)
            ForEach(PluginGroup.allCases, id: \.self) { kind in
                VStack(alignment: .leading, spacing: 8) {
                    Label(Self.title(of: kind), systemImage: Self.symbol(of: kind))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.leading, Self.headerInset)
                    SettingsCard { plugins(kind) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func plugins(_ kind: PluginGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if kind == .webSearch { webSearch }
            if kind == .files { folders }
            ForEach(kind.tools, id: \.self) { tool in
                switchRow(
                    Self.title(of: tool), help: Self.help(of: tool),
                    get: { container.isToolEnabled(tool) }, set: { container.setToolEnabled(tool, $0) })
            }
            if kind == .thisMac {
                switchRow(
                    String(localized: "Shortcuts", table: "System"), help: String(localized: "The model may run yours, asking each time", table: "System"),
                    get: { container.settings.shortcutsToolEnabled }, set: { container.setShortcutsToolEnabled($0) })
            }
        }
    }

    @ViewBuilder
    private var webSearch: some View {
        row(String(localized: "Web search", table: "System")) {
            HStack(spacing: 10) {
                if container.settings.toolsEnabled {
                    picker(
                        width: 160,
                        get: { container.settings.searchProvider == "google" ? "google" : "duckduckgo" },
                        set: { container.setSearchProvider($0) },
                        options: [("DuckDuckGo", "duckduckgo"), ("Google", "google")]
                    )
                }
                smallSwitch(label: String(localized: "Web search", table: "System"), get: { container.settings.toolsEnabled }, set: { container.setToolsEnabled($0) })
            }
        }
        pickerRow(
            String(localized: "Read from a page", table: "System"), help: String(localized: "A longer page is cut to this many characters", table: "System"),
            width: 120,
            get: { container.settings.pageCharacters }, set: { container.setPageCharacters($0) },
            options: Self.pageSizes.map { ("\($0 / 1000)k", $0) }
        )
        pickerRow(
            String(localized: "Requests in a row", table: "System"),
            help: String(localized: "How many searches and pages the model may take before it answers", table: "System"),
            width: 120,
            get: { container.settings.toolIterations }, set: { container.setToolIterations($0) },
            options: Self.toolRounds.map { ("\($0)", $0) }
        )
    }

    @ViewBuilder
    private var folders: some View {
        switchRow(
            String(localized: "Folder access", table: "System"),
            help: String(localized: "The model may read these folders; writing, moving and packing files you approve", table: "System"),
            get: { container.settings.fileToolsEnabled }, set: { container.setFileToolsEnabled($0) })
        ForEach(container.settings.allowedFolders, id: \.self) { path in
            row(URL(filePath: path).lastPathComponent, help: path, indented: true) {
                Button(role: .destructive) {
                    container.removeAllowedFolder(path)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.glass)
            }
        }
        row(String(localized: "Folders the model may read", table: "System"), indented: true) {
            Button(String(localized: "Add Folder…", table: "System"), action: addFolder)
                .buttonStyle(.glass)
        }
    }

    private var apiAccess: some View { api }

    // Skills: user-managed SKILL.md packs; text guidance only, never permissions or code.
    private var skills: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(installedSkills) { skill in
                row(skill.displayName, help: skill.description.isEmpty ? skill.id : skill.description) {
                    Button(role: .destructive) {
                        Task {
                            await container.skills.remove(id: skill.id)
                            installedSkills = await container.skills.installed()
                        }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.glass)
                }
            }
            if installedSkills.isEmpty {
                Text(String(localized: "No skills installed yet", table: "System")).font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            row(String(localized: "Add from an https URL to a SKILL.md", table: "System"), indented: false) {
                HStack(spacing: 8) {
                    TextField("https://…/SKILL.md", text: $skillURL)
                        .textFieldStyle(.roundedBorder).frame(width: 240)
                    Button(String(localized: "Add", table: "App")) { addSkillFromURL() }
                        .buttonStyle(.glass)
                        .disabled(!skillURL.hasPrefix("https://"))
                }
            }
            row(String(localized: "Or pick a local SKILL.md / skill folder", table: "System")) {
                Button(String(localized: "Choose File…", table: "System"), action: addSkillFromFile)
                    .buttonStyle(.glass)
            }
            if let skillError {
                Text(skillError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func addSkillFromURL() {
        guard let url = URL(string: skillURL), url.scheme == "https" else { return }
        skillError = nil
        Task {
            do {
                _ = try await container.skills.installRemote(url: url)
                installedSkills = await container.skills.installed()
                skillURL = ""
            } catch {
                skillError = String(describing: error)
            }
        }
    }

    private func addSkillFromFile() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    _ = try await container.skills.installFile(at: url)
                    installedSkills = await container.skills.installed()
                } catch {
                    skillError = String(describing: error)
                }
            }
        }
    }

    private var unloading: some View {
        row(String(localized: "After idling", table: "System"), help: container.engineState.modelID) {
            HStack(spacing: 10) {
                picker(
                    width: 160, get: { container.settings.idleUnloadSeconds }, set: { container.setIdleTimeout($0) },
                    options: Self.idleTimeouts
                )
                Button(String(localized: "Unload Now", table: "System")) { container.unloadNow() }
                    .buttonStyle(.glass)
                    .disabled(container.engineState.modelID == nil)
                    .fixedSize()
            }
        }
    }

    private static let speedLimits: [(String, Int)] = [
        (String(localized: "Unlimited", table: "System"), 0), ("1 MB/s", 1), ("5 MB/s", 5), ("10 MB/s", 10), ("20 MB/s", 20),
        ("50 MB/s", 50), ("100 MB/s", 100),
    ]

    private var api: some View {
        VStack(alignment: .leading, spacing: 12) {
            // A busy port keeps the switch off; the port field stays open so another one can be typed.
            switchRow(
                String(localized: "Answer other programs", table: "System"),
                help: container.apiPortBusy
                    ? AppContainer.portBusyText(container.settings.apiServerPort)
                    : String(localized: "Ollama and OpenAI-compatible clients reach the models through this app", table: "System"),
                get: { container.settings.apiServerEnabled && !container.apiPortBusy }, set: { container.setAPIEnabled($0) }
            )
            .disabled(container.apiPortBusy)
            interfaceRow.disabled(!container.settings.apiServerEnabled && !container.apiPortBusy)
            corsRow.disabled(!container.settings.apiServerEnabled)
        }
        .onAppear { container.checkAPIPort() }
    }

    private var corsRow: some View {
        row(
            String(localized: "Browser access", table: "System"),
            help: String(localized: "Which web pages may call the API from a browser (CORS)", table: "System")
        ) {
            HStack(spacing: 10) {
                if container.settings.apiCORSMode == "custom" {
                    TextField("https://example.com, …",
                        text: Binding(get: { container.settings.apiCORSOrigins }, set: { container.setCORSOrigins($0) })
                    )
                    .glassField()
                    .frame(width: 220)
                }
                picker(
                    width: 140, get: { container.settings.apiCORSMode }, set: { container.setCORSMode($0) },
                    options: [
                        (String(localized: "Localhost only", table: "System"), "localhost"),
                        (String(localized: "Off", table: "System"), "off"),
                        (String(localized: "Custom list", table: "System"), "custom"),
                    ]
                )
            }
        }
    }

    // A saved address that is no longer on this Mac is still shown as the title, so the pop-up is never blank.
    private var interfaceOptions: [(String, String)] {
        [(String(localized: "This Mac only", table: "System"), "127.0.0.1"), (String(localized: "All", table: "System"), "0.0.0.0")]
            + NetworkInterfaces.addresses().map { ("\($0.name) · \($0.address)", $0.address) }
    }

    private var interfaceRow: some View {
        row(String(localized: "Interface", table: "System"), help: container.apiURL.absoluteString) {
            HStack(spacing: 10) {
                picker(
                    width: 220, get: { container.settings.apiBindHost }, set: { container.setAPIBindHost($0) },
                    options: interfaceOptions
                )
                // The port sits with the interface: together they are the address.
                Text(String(localized: "Port", table: "System")).foregroundStyle(container.apiPortBusy ? .red : .secondary)
                    .fixedSize()  // keep the whole word on one line
                TextField(
                    "",
                    value: Binding(get: { container.settings.apiServerPort }, set: { container.setAPIPort($0) }),
                    format: .number.grouping(.never)
                )
                .glassField()
                .frame(width: 80).multilineTextAlignment(.trailing)
                .foregroundStyle(container.apiPortBusy ? .red : .primary)
            }
        }
    }

    // Building blocks

    // Accessors are `@MainActor @Sendable` to match `Binding`.

    private func smallSwitch(
        label: String? = nil,
        get: @escaping @MainActor @Sendable () -> Bool, set: @escaping @MainActor @Sendable (Bool) -> Void
    ) -> some View {
        Toggle("", isOn: Binding(get: get, set: set))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel(label ?? "")
    }

    private func switchRow(
        _ title: String, help: String? = nil, indented: Bool = false,
        get: @escaping @MainActor @Sendable () -> Bool, set: @escaping @MainActor @Sendable (Bool) -> Void
    ) -> some View {
        row(title, help: help, indented: indented) { smallSwitch(label: title, get: get, set: set) }
    }

    // A glass pop-up: the title on the left, the chevrons at the right edge, the width fixed so the rows line up.
    private func picker<Value: Hashable>(
        width: CGFloat, get: @escaping @MainActor @Sendable () -> Value, set: @escaping @MainActor @Sendable (Value) -> Void,
        options: [(String, Value)]
    ) -> some View {
        GlassPopUp(width: width, options: options, current: get(), onSelect: set)
    }

    private func pickerRow<Value: Hashable>(
        _ title: String, help: String? = nil, width: CGFloat,
        get: @escaping @MainActor @Sendable () -> Value, set: @escaping @MainActor @Sendable (Value) -> Void,
        options: [(String, Value)]
    ) -> some View {
        row(title, help: help) { picker(width: width, get: get, set: set, options: options).accessibilityLabel(title) }
    }

    private func row(_ title: String, help: String? = nil, indented: Bool = false, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle)
                if let help {
                    Text(help).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(.leading, indented ? 18 : 0)
            Spacer(minLength: 12)
            control()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.leading, Self.headerInset)
            SettingsCard { content() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func addFolder() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls { container.addAllowedFolder(url) }
            container.setFileToolsEnabled(true)
        }
    }

    private static func symbol(of kind: PluginGroup) -> String {
        switch kind {
        case .webSearch: "magnifyingglass"
        case .browser: "safari"
        case .files: "folder"
        case .coding: "chevron.left.forwardslash.chevron.right"
        case .time: "calendar"
        case .personal: "person.crop.circle"
        case .thisMac: "desktopcomputer"
        case .places: "map"
        }
    }

    private static func title(of kind: PluginGroup) -> String {
        switch kind {
        case .webSearch: String(localized: "Internet Search", table: "System")
        case .browser: String(localized: "Browser", table: "System")
        case .files: String(localized: "Files", table: "App")
        case .coding: String(localized: "Coding", table: "System")
        case .time: String(localized: "Time and Tasks", table: "System")
        case .personal: String(localized: "Personal", table: "System")
        case .thisMac: String(localized: "This Mac", table: "System")
        case .places: String(localized: "Place and Weather", table: "System")
        }
    }

    private static func title(of tool: ExtraTool) -> String {
        switch tool {
        case .calculator: String(localized: "Calculator", table: "System")
        case .macInfo: String(localized: "About This Mac", table: "System")
        case .network: String(localized: "Network Diagnostics", table: "System")
        case .weather: String(localized: "Weather", table: "System")
        case .location: String(localized: "Maps and Location", table: "System")
        case .trips: String(localized: "Trains, Flights and Buses", table: "System")
        case .browser: String(localized: "Safari Control", table: "System")
        case .calendar: String(localized: "Calendar and Reminders", table: "System")
        case .timers: String(localized: "Timers", table: "System")
        case .screen: String(localized: "Screen and Clipboard", table: "System")
        case .currency: String(localized: "Exchange Rates", table: "System")
        case .contacts: String(localized: "Contacts", table: "App")
        case .notes: String(localized: "Notes", table: "System")
        case .mail: String(localized: "Mail", table: "System")
        case .spotlight: String(localized: "Spotlight Search", table: "System")
        case .macControl: String(localized: "System Control", table: "System")
        case .music: String(localized: "Music", table: "System")
        case .codingFiles: String(localized: "Project files", table: "System")
        case .codingSkills: String(localized: "Project skills", table: "System")
        case .codingEdit: String(localized: "Edit files", table: "System")
        case .codingScripts: String(localized: "Scripts", table: "System")
        case .codingCommands: String(localized: "Commands", table: "System")
        case .codingGit: "Git"
        case .codingIndexing: String(localized: "Project indexing", table: "System")
        }
    }

    private static func help(of tool: ExtraTool) -> String {
        switch tool {
        case .calculator: String(localized: "The model computes in JavaScript instead of doing arithmetic in its head", table: "System")
        case .macInfo: String(localized: "The model may read this Mac's state: battery, disk space, memory, processes", table: "System")
        case .network: String(localized: "The model may run ping, traceroute, DNS and port checks from this Mac", table: "System")
        case .weather: String(localized: "The model may look up the weather (Open-Meteo)", table: "System")
        case .location:
            String(localized: "The model may find out where this Mac is and use Apple Maps for routes, distances and places", table: "System")
        case .trips:
            String(
                localized:
                    "The model may look up trains, flights, buses and commuter trains with seats and prices (Yandex Schedules) and give links to rzd.ru and Aviasales",
                table: "System"
            )
        case .browser:
            String(
                localized:
                    "The model may open, read and click pages in your Safari; you approve typing and sending forms. Needs Safari's Develop → Allow JavaScript from Apple Events",
                table: "System"
            )
        case .calendar: String(localized: "The model may read your events and reminders; you approve adding new ones", table: "System")
        case .timers: String(localized: "The model may remind you with a notification after a while or at a set time", table: "System")
        case .screen: String(localized: "The model may read the clipboard and, with your approval each time, the text on the screen", table: "System")
        case .currency: String(localized: "The model may take the official rates of the Bank of Russia (cbr.ru)", table: "System")
        case .contacts: String(localized: "The model may look up phone numbers, emails and addresses in your contacts", table: "System")
        case .notes: String(localized: "The model may search and read your notes; you approve new ones", table: "System")
        case .mail: String(localized: "The model may find and read your emails and their attachments and prepare a new email in Mail; you send it yourself", table: "System")
        case .spotlight:
            String(localized: "The model may find files anywhere on this Mac by name and content; opening them still needs folder access", table: "System")
        case .macControl: String(localized: "The model may change the volume and the appearance and open apps", table: "System")
        case .music: String(localized: "The model may play, pause and switch tracks in Music", table: "System")
        case .codingFiles:
            String(localized: "Bind a project named by the user, read and search files, and follow AGENTS.md instructions", table: "System")
        case .codingSkills: String(localized: "Find and read SKILL.md files and their supporting files in the project", table: "System")
        case .codingEdit: String(localized: "Edit files and patches with diff approval, snapshots, rollback and build/test verification", table: "System")
        case .codingScripts: String(localized: "Create and run Python, sh and bash scripts in the project or a per-chat temporary folder", table: "System")
        case .codingCommands: String(localized: "Run processes, shell commands and background tasks with approval, output and cancellation", table: "System")
        case .codingGit: String(localized: "Use local and remote Git, including PR/MR through gh/glab or the hosting web interface", table: "System")
        case .codingIndexing: String(localized: "Index the project file map, source declarations and likely build commands", table: "System")
        }
    }
}

private struct SettingsCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GlassPopUp<Value: Hashable>: View {
    let width: CGFloat
    let options: [(String, Value)]
    let current: Value
    let onSelect: @MainActor @Sendable (Value) -> Void

    @State private var anchor = PopUpAnchor()
    @State private var handler = PopUpHandler()

    private var title: String {
        options.first(where: { $0.1 == current })?.0 ?? String(describing: current)
    }

    var body: some View {
        Button(action: showMenu) {
            HStack(spacing: 6) {
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .frame(width: width)
        .accessibilityValue(title)
        .background { PopUpAnchorView(anchor: anchor) }
    }

    private func showMenu() {
        guard let view = anchor.view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        handler.pick = { [options, onSelect] index in onSelect(options[index].1) }
        for (index, option) in options.enumerated() {
            let item = NSMenuItem(title: option.0, action: #selector(PopUpHandler.choose(_:)), keyEquivalent: "")
            item.target = handler
            item.tag = index
            item.state = option.1 == current ? .on : .off
            menu.addItem(item)
        }
        // Just under the button, left edges aligned; the anchor view is not flipped, so y = 0 is its bottom edge.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: view)
    }
}

@MainActor
private final class PopUpAnchor {
    weak var view: NSView?
}

@MainActor
private final class PopUpHandler: NSObject {
    var pick: (@MainActor (Int) -> Void)?
    @objc func choose(_ sender: NSMenuItem) { pick?(sender.tag) }
}

// Gives `GlassPopUp` the AppKit view it needs to open its menu from; it sits behind the button, same size.
private struct PopUpAnchorView: NSViewRepresentable {
    let anchor: PopUpAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

private struct ShortcutField: NSViewRepresentable {
    let identifier: String
    let label: String
    @Binding var combination: GlobalHotkey.Combination
    @Binding var recording: Bool
    let applied: GlobalHotkey.Combination  // the shortcut that is live now
    let onCommit: @MainActor (GlobalHotkey.Combination) -> Void
    let onCancel: @MainActor () -> Void

    func makeNSView(context: Context) -> Recorder {
        let view = Recorder()
        view.setAccessibilityElement(true)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityLabel(label)
        view.onCapture = { captured in
            combination = captured
            recording = false
        }
        view.onRecordingChange = { recording = $0 }
        return view
    }

    func updateNSView(_ view: Recorder, context: Context) {
        view.combination = combination
        view.applied = applied
        view.onCommit = onCommit
        view.onCancel = onCancel
        view.recording = recording
        view.updateAccessibilityValue()
        view.needsDisplay = true
    }

    final class Recorder: NSView {
        var combination = GlobalHotkey.Combination(keyCode: 0, modifiers: 0) { didSet { needsDisplay = true } }
        var applied = GlobalHotkey.Combination(keyCode: 0, modifiers: 0) { didSet { needsDisplay = true } }
        var recording = false { didSet { needsDisplay = true } }
        // Recorded but not applied yet: Return applies it, Esc drops it, leaving the field drops it too.
        private var awaiting = false { didSet { needsDisplay = true } }
        var onCapture: ((GlobalHotkey.Combination) -> Void)?
        var onRecordingChange: ((Bool) -> Void)?
        var onCommit: (@MainActor (GlobalHotkey.Combination) -> Void)?
        var onCancel: (@MainActor () -> Void)?

        override var acceptsFirstResponder: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 110, height: 22) }

        func updateAccessibilityValue() {
            setAccessibilityValue(displayedText)
        }

        private var displayedText: String {
            recording
                ? String(localized: "Press the keys", table: "System")
                : (GlobalHotkey.describe(awaiting ? combination : applied) ?? String(localized: "not set", table: "System"))
        }

        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2 else { return }
            awaiting = false
            window?.makeFirstResponder(self)
            recording = true
            onRecordingChange?(true)
            GlobalHotkey.shared.unregister()  // let the pressed combination reach this field
        }

        override func keyDown(with event: NSEvent) {
            if recording {
                capture(event)
            } else if !handleConfirmation(event) {
                super.keyDown(with: event)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if recording {
                capture(event)
                return true
            }
            return handleConfirmation(event) || super.performKeyEquivalent(with: event)
        }

        private func capture(_ event: NSEvent) {
            recording = false
            onRecordingChange?(false)
            guard event.keyCode != 53 else { return }  // Esc: keep what was there
            let modifiers = GlobalHotkey.carbonModifiers(from: event.modifierFlags)
            guard modifiers != 0 else { return }  // a key on its own would fire while typing anywhere
            let captured = GlobalHotkey.Combination(keyCode: Int(event.keyCode), modifiers: modifiers)
            combination = captured
            awaiting = captured != applied  // the same shortcut again has nothing to apply
            onCapture?(captured)
        }

        // Return applies the recorded combination, Esc drops it. Anything else is not ours.
        private func handleConfirmation(_ event: NSEvent) -> Bool {
            guard awaiting else { return false }
            switch event.keyCode {
            case 36, 76:  // Return, keypad Enter
                awaiting = false
                onCommit?(combination)
                return true
            case 53:  // Esc
                awaiting = false
                onCancel?()
                return true
            default:
                return false
            }
        }

        override func resignFirstResponder() -> Bool {
            if recording {
                recording = false
                onRecordingChange?(false)
            }
            if awaiting {
                awaiting = false
                onCancel?()
            }
            return true
        }

        override func draw(_ dirtyRect: NSRect) {
            let highlighted = recording || awaiting
            if highlighted {
                let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
                if recording {
                    NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
                    shape.fill()
                }
                NSColor.controlAccentColor.setStroke()
                shape.lineWidth = recording ? 2 : 1
                shape.stroke()
            }
            let text = displayedText
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: highlighted ? NSColor.controlAccentColor : NSColor.labelColor,
            ]
            let size = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(
                at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
        }
    }
}

// AboutSectionView

struct AboutSectionView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var changelog: String = ""
    @State private var changelogLoading = false
    @State private var changelogError = false

    private static let repositoryURL = URL(string: "https://github.com/andrey-lysikov/Mac-Olama")!
    private static let licenseURL = URL(string: "https://github.com/andrey-lysikov/Mac-Olama/blob/main/LICENSE")!
    private static let changelogURL = URL(string: "https://raw.githubusercontent.com/andrey-lysikov/Mac-Olama/main/Changelog.md")!
    private static let changelogCacheURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        .appendingPathComponent("MacOlama-changelog.md")

    private var appName: String {
        Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String
            ?? Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "Mac-Olama"
    }

    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    }

    var body: some View {
        VStack() {
            HStack(alignment: .center) {
                HStack(alignment: .center) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 150, height: 150)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(verbatim: appName)
                            .font(.system(size: 28, weight: .bold))
                        Text(verbatim: "Copyright © AndreyLysikov, SPDX-License-Identifier: Apache-2.0")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Text(versionLine)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 10) {
                    Link(destination: Self.repositoryURL) {
                        Label(String(localized: "Program Website", table: "System"), systemImage: "link")
                            .frame(minWidth: 160)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    Link(destination: Self.licenseURL) {
                        Label(String(localized: "License", table: "System"), systemImage: "doc.text")
                            .frame(minWidth: 160)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    Button {
                        container.updates.checkApp(force: true)
                    } label: {
                        HStack(spacing: 6) {
                            if container.updates.isCheckingApp {
                                WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                            }
                            Text(String(localized: "Check for Updates", table: "App"))
                        }
                        .frame(minWidth: 160)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .disabled(container.updates.isCheckingApp)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)

            Divider()
                .padding(.horizontal, 16)

            // Changelog loaded from GitHub, scrollable.
            ScrollView {
                Group {
                    if changelogLoading {
                        HStack {
                            WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                            Text(String(localized: "Loading changelog…", table: "System"))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 24)
                    } else if changelogError {
                        VStack(spacing: 8) {
                            Text(String(localized: "Could not load the changelog.", table: "System"))
                                .foregroundStyle(.secondary)
                            Button(String(localized: "Retry", table: "System")) { loadChangelog() }
                                .buttonStyle(.glass)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 24)
                    } else if !changelog.isEmpty {
                        MarkdownView(markdown: changelog)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectHidden(true, for: .top)
        }
        .onAppear { if changelog.isEmpty, !changelogLoading { loadChangelog() } }
    }

    private var versionLine: String {
        let version = container.updates.installedVersion
        return build.isEmpty || build == version
            ? String(localized: "Version \(version)", table: "System")
            : String(localized: "Version \(version) (\(build))", table: "System")
    }

    private func loadChangelog() {
        changelogLoading = true
        changelogError = false
        Task {
            do {
                let (data, _) = try await HTTP.get(Self.changelogURL, timeout: 20, userAgent: nil, accept: "text/plain")
                let text = String(data: data, encoding: .utf8) ?? ""
                // Cache the successful load; the cache is the fallback when offline.
                try? text.write(to: Self.changelogCacheURL, atomically: true, encoding: .utf8)
                await MainActor.run {
                    changelog = text
                    changelogLoading = false
                }
            } catch {
                // Network failed: show the cached changelog if we have one.
                let cached = try? String(contentsOf: Self.changelogCacheURL, encoding: .utf8)
                await MainActor.run {
                    if let cached, !cached.isEmpty {
                        changelog = cached
                    } else {
                        changelogError = true
                    }
                    changelogLoading = false
                }
            }
        }
    }
}

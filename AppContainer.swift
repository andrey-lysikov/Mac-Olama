//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import Foundation
import Observation

// Core state and lifecycle; features live in AppContainer+<Area>.swift extensions.
@MainActor
@Observable
final class AppContainer {
    let paths: AppPaths
    let settings: AppSettings
    let catalog: ModelCatalog
    let engineManager: EngineManager
    private let remoteEngine: RemoteEngine
    private let routingEngine: RoutingEngine
    let chatStore: any ChatStore
    let conversation: ConversationService
    let hardware: HardwareProfile
    var hubClient: HubClient
    let modelScopeClient = ModelScopeClient()
    var downloader: ModelDownloader
    private let cloudStores: [CloudProvider: CloudStore]
    private(set) var updates: UpdateChecker!
    private(set) var engineState: EngineState = .unloaded
    var models: [ModelDescriptor] = []
    var brokenModels: [ModelCatalog.BrokenModel] = []
    var apiStatus: APIStatus = .disabled
    var downloads: [ActiveDownload] = [] { didSet { persistDownloads() } }
    enum Section: Equatable {
        case chat, cloud(CloudProvider), models, apiModels, settings, about
        var cloudProvider: CloudProvider? {
            if case .cloud(let provider) = self { return provider }
            return nil
        }
    }
    var section: Section = .chat
    var tokenPromptRequested = false
    private(set) var answersFinished = 0
    private(set) var localTokenStatistics = CloudTokenStatistics()
    private(set) var apiTokenStatistics = CloudTokenStatistics()
    private(set) var unreadChatIDs: Set<UUID> = []
    // Chats awaiting a tool approval: marked in the list like unread ones.
    private(set) var approvalChatIDs: Set<UUID> = []
    var attentionChatIDs: Set<UUID> { unreadChatIDs.union(approvalChatIDs) }
    var panelIsVisible: () -> Bool = { false }
    private var titleTasks: [UUID: Task<Void, Never>] = [:]
    private var chatStoreTask: Task<Void, Never>?

    var liveProgress: [UUID: GenerationProgress] = [:]
    var toolSpecs: [ToolSpec] = []
    // One draft per chat, shared by panel and window; drafts of deleted chats are dropped.
    private var drafts: [UUID: ComposerDraft] = [:]
    // Panel with no chat yet: a scratch draft, not tied to any history.
    let activeDraft = ComposerDraft()
    let spotlightApps = SpotlightApplicationIndex()
    let spotlightCommands = SpotlightCommandIndex()
    @ObservationIgnored lazy var spotlightIndexes = SpotlightIndexCoordinator(
        applications: spotlightApps, commands: spotlightCommands, settings: settings)
    @ObservationIgnored lazy var session = ChatSession(container: self)

    func draft(for chatID: UUID) -> ComposerDraft {
        if let existing = drafts[chatID] { return existing }
        let draft = ComposerDraft()
        drafts[chatID] = draft
        return draft
    }

    var unavailableModelIDs: Set<String> = []
    var lastAvailabilityCheck: ContinuousClock.Instant?
    var availabilityTask: Task<Void, Never>?
    var cloudPropertiesTasks: [String: Task<RemoteEngine.Properties?, Never>] = [:]
    var activeModel: ModelDescriptor? { models.first { $0.id == settings.activeModelID } }
    var modelsBySource: [(source: ModelSource, models: [ModelDescriptor])] {
        ModelSource.allCases.compactMap { src in
            let list = models.filter { $0.source == src }
            return list.isEmpty ? nil : (src, list)
        }
    }

    enum APIStatus: Equatable {
        case disabled, starting
        case running(port: Int)
        case portBusy(port: Int)
    }

    struct ActiveDownload: Identifiable, Equatable {
        enum Phase: Equatable { case queued, running, paused, finished, failed(String), needsToken, needsAccess }
        var id: String { repoID }
        var repoID: String
        // Display metadata for the download row.
        var title: String?
        var quantization: String?
        var sizeBytes: Int64?
        var progress: DownloadProgress?
        var phase: Phase = .queued
        var drafterFor: String?
        var error: String? { if case .failed(let message) = phase { message } else { nil } }
        var finished: Bool { phase == .finished }
        var isRunning: Bool { phase == .running }
        var isActive: Bool { phase == .queued || phase == .running || phase == .paused }
    }

    struct StoreFailure: Equatable {
        var message: String
        var backup: URL?
        var recovered = false
    }

    let storeFailure: StoreFailure?

    var apiServer: APIServer?
    var apiRestartTask: Task<Void, Never>?
    var apiGeneration = 0
    var apiPortBusy = false
    private var stateTask: Task<Void, Never>?
    private var networkPathMonitor: NetworkPathMonitor?
    private var networkChangeDebouncer: NetworkChangeDebouncer?
    private var watcher: DirectoryWatcher?
    var downloadTasks: [String: Task<Void, Never>] = [:]
    var downloaderNeedsRebuild = false
    var persistedDownloads: [StoredDownload] = []

    struct StoredDownload: Codable, Equatable {
        var repoID: String
        var title: String?
        var quantization: String?
        var sizeBytes: Int64?
        var paused: Bool
        var drafterFor: String?
    }

    var checkpointSampling: [String: SamplingParams] = [:]
    var strayDrafters: [ModelDescriptor] = []
    var drafterVerdicts: [String: String] = [:]
    var baseModelLookups: Set<String> = []

    var hotkeyChanged: (() -> Void)?
    @ObservationIgnored lazy var codingSnapshots = CodingSnapshotStore(directory: paths.coding)
    @ObservationIgnored lazy var codingTasks = CodingTaskManager(directory: paths.coding)
    @ObservationIgnored lazy var skills = SkillStore(directory: paths.skills)
    @ObservationIgnored lazy var codingProjects = CodingProjectStore(
        projects: settings.chatProjectPaths, states: settings.codingTaskStates, verification: settings.codingVerificationStatus,
        saveProjects: { [weak self] values in Task { @MainActor in self?.settings.chatProjectPaths = values } },
        saveStates: { [weak self] values in Task { @MainActor in self?.settings.codingTaskStates = values } },
        saveVerification: { [weak self] values in Task { @MainActor in self?.settings.codingVerificationStatus = values } })

    init(
        paths: AppPaths = .standard(), defaults: UserDefaults = .standard,
        engine: (any InferenceEngine)? = nil, chatStore providedStore: (any ChatStore)? = nil
    ) {
        try? paths.createAll()
        self.paths = paths
        self.settings = AppSettings(defaults: defaults)
        self.hardware = HardwareProfile.current(recommendedWorkingSetBytes: MLXEngine.recommendedWorkingSetBytes())
        self.catalog = ModelCatalog(modelsDirectory: paths.models)
        let remote = RemoteEngine()
        self.remoteEngine = remote
        let routing = RoutingEngine(local: MLXEngine(), remote: remote)
        self.routingEngine = routing
        self.engineManager = EngineManager(
            engine: engine ?? routing,
            configuration: .init(idleUnloadSeconds: settings.idleUnloadSeconds))

        let store: any ChatStore
        if let providedStore {
            store = providedStore
            self.storeFailure = nil
        } else {
            do {
                store = try SwiftDataChatStore(directory: paths.database)
                self.storeFailure = nil
            } catch {
                print("Chat store failed to open: \(error)")
                // Move the broken files aside and retry with a fresh database; memory is the last resort.
                let backup = SwiftDataChatStore.backUpStore(in: paths.database)
                if backup != nil, let fresh = try? SwiftDataChatStore(directory: paths.database) {
                    store = fresh
                    self.storeFailure = StoreFailure(message: error.localizedDescription, backup: backup, recovered: true)
                } else {
                    self.storeFailure = StoreFailure(message: error.localizedDescription, backup: backup, recovered: false)
                    store = InMemoryChatStore()
                }
            }
        }
        self.chatStore = store
        self.conversation = ConversationService(
            engineManager: engineManager, store: store, catalog: catalog, attachmentsDirectory: paths.attachments,
            activeChatID: settings.activeChatID, activeModelID: settings.activeModelID
        )
        let client = HubClient(token: settings.huggingFaceToken)
        self.hubClient = client
        self.downloader = ModelDownloader(client: client, paths: paths)
        let appSettings = self.settings
        self.cloudStores = Dictionary(uniqueKeysWithValues: CloudProvider.allCases.map {
            ($0, CloudStore(provider: $0, settings: appSettings, modelsDirectory: paths.models))
        })
        self.updates = UpdateChecker(container: self)
        // Restore local and API token statistics from settings.
        let saved = settings.tokenStatistics
        if let data = saved["local"], let stats = try? JSONCoding.decoder.decode(CloudTokenStatistics.self, from: data) {
            localTokenStatistics = stats
        }
        if let data = saved["api"], let stats = try? JSONCoding.decoder.decode(CloudTokenStatistics.self, from: data) {
            apiTokenStatistics = stats
        }
        for store in cloudStores.values {
            store.onChange = { [weak self] in Task { await self?.refreshModels() } }
            store.onRefresh = { [weak self] in self?.updateCloudAvailability(for: store.provider) }
        }
    }

    func cloudStore(for provider: CloudProvider) -> CloudStore { cloudStores[provider]! }

    // Token statistics for locally generated answers.
    func recordLocalTokenUsage(_ usage: GenerationUsage) {
        localTokenStatistics.record(usage)
        persistTokenStatistics("local", localTokenStatistics)
    }

    func resetLocalTokenUsage() {
        localTokenStatistics = CloudTokenStatistics()
        persistTokenStatistics("local", localTokenStatistics)
    }

    func recordAPIUsage(_ usage: GenerationUsage) {
        apiTokenStatistics.record(usage)
        persistTokenStatistics("api", apiTokenStatistics)
    }

    func resetAPIUsage() {
        apiTokenStatistics = CloudTokenStatistics()
        persistTokenStatistics("api", apiTokenStatistics)
    }

    private func persistTokenStatistics(_ key: String, _ stats: CloudTokenStatistics) {
        guard let data = try? JSONCoding.encoder.encode(stats) else { return }
        var saved = settings.tokenStatistics
        saved[key] = data
        settings.tokenStatistics = saved
    }

    func start() {
        observeChatStore()
        spotlightIndexes.start()
        // Local generations report their tokens here; API models are counted below.
        let routing = routingEngine
        Task { [weak self] in
            await routing.setOnUsage { [weak self] usage in
                Task { @MainActor [weak self] in self?.recordLocalTokenUsage(usage) }
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.requestEnabledPermissions()
        }
        stateTask = Task { [engineManager] in
            for await state in await engineManager.states() { self.engineState = state }
        }
        watcher = DirectoryWatcher(url: paths.models) { [weak self] in Task { await self?.refreshModels() } }
        for store in cloudStores.values { store.start() }
        Task { [weak self, remoteEngine, cloudStores] in
            for store in cloudStores.values {
                await remoteEngine.setTokenRefresher({ [store] in try await store.validToken() }, for: store.provider.source)
                await remoteEngine.setQuotaExhaustedHandler({ [store] in
                    await MainActor.run { store.markQuotaExhausted() }
                }, for: store.provider.source)
                await remoteEngine.setModelUnavailableHandler({ [weak self] model in
                    await self?.refreshCloudModels(store.provider, includeProperties: true, modelID: model.id)
                }, for: store.provider.source)
                await remoteEngine.setUsageHandler({ [store] usage in
                    await MainActor.run { store.recordTokenUsage(usage) }
                }, for: store.provider.source)
            }
            // API models share one statistics counter of their own.
            await remoteEngine.setUsageHandler({ [weak self] usage in
                await MainActor.run { self?.recordAPIUsage(usage) }
            }, for: .remote)
        }
        Task {
            let chats = (try? await chatStore.allChats(includeArchived: true)) ?? []
            unreadChatIDs = Set(chats.filter(\.isUnread).map(\.id))
            let chatIDs = Set(chats.map(\.id))
            await codingProjects.cleanupTemporaryDirectories(keeping: chatIDs)
            await codingSnapshots.prune(keeping: chatIDs)
            await codingTasks.prune(keeping: chatIDs)
            await refreshModels()
            updateTools()
            applyConversationConfiguration()
            keepModelLoadedIfPinned()
            restoreDownloads()
            removeOrphanedStaging()
            checkModelAvailability(force: true)
            applyDownloadLimits()
            restartAPI()
            updates.start()
        }
        // Re-check remote servers after wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkModelAvailability(force: true)
                self?.spotlightIndexes.refresh()
                Task { await self?.refreshCloudCatalogs() }
            }
        }
        let debouncer = NetworkChangeDebouncer { [weak self] in await self?.refreshCloudCatalogs() }
        networkChangeDebouncer = debouncer
        networkPathMonitor = NetworkPathMonitor { [weak self] in self?.networkChangeDebouncer?.schedule() }
        networkPathMonitor?.start()
    }

    func shutdown() {
        stateTask?.cancel()
        chatStoreTask?.cancel()
        networkPathMonitor?.stop()
        networkChangeDebouncer?.stop()
        for task in cloudPropertiesTasks.values { task.cancel() }
        cloudPropertiesTasks = [:]
        watcher = nil
        apiServer?.stop()
        for store in cloudStores.values { store.stop() }
        updates.stop()
        Task { await engineManager.unload() }
    }

    func answerFinished(_ message: Message) {
        guard !message.isPartial else { return }
        answersFinished += 1
        markAnswerUnread(chatID: message.chatID)
        titleTasks[message.chatID]?.cancel()
        titleTasks[message.chatID] = Task { try? await conversation.refineTitle(chatID: message.chatID) }
    }

    func answerFailed() {
        answersFinished += 1
    }

    private func markAnswerUnread(chatID: UUID) {
        guard !isChatVisible(chatID) else {
            markChatRead(chatID)
            return
        }
        unreadChatIDs.insert(chatID)
        Task { [weak self] in
            guard let self else { return }
            guard !self.isChatVisible(chatID) else {
                self.markChatRead(chatID)
                return
            }
            try? await self.chatStore.setUnread(true, chatID: chatID)
            if self.isChatVisible(chatID) { self.markChatRead(chatID) }
        }
    }

    func markChatReadIfVisible(_ chatID: UUID) {
        guard isChatVisible(chatID) else { return }
        markChatRead(chatID)
        approvalChatIDs.remove(chatID)
    }

    func markChatRead(_ chatID: UUID) {
        unreadChatIDs.remove(chatID)
        Task { [weak self] in
            try? await self?.chatStore.setUnread(false, chatID: chatID)
        }
    }

    // A pending approval needs attention even mid-generation: the row reads like unread.
    func markChatAwaitingApproval(_ chatID: UUID) {
        guard !isChatVisible(chatID) else { return }
        approvalChatIDs.insert(chatID)
    }

    func clearChatAwaitingApproval(_ chatID: UUID) {
        approvalChatIDs.remove(chatID)
    }

    private func isChatVisible(_ chatID: UUID) -> Bool {
        if panelIsVisible(), session.displayedChatID(for: .panel) == chatID { return true }
        guard section == .chat, session.displayedChatID(for: .window) == chatID,
            let window = WindowManager.shared.window(.chats)
        else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    private func observeChatStore() {
        chatStoreTask = Task { [weak self] in
            guard let self else { return }
            for await change in self.chatStore.changes {
                if case .chatDeleted(let chatID) = change {
                    self.unreadChatIDs.remove(chatID)
                    self.approvalChatIDs.remove(chatID)
                }
            }
        }
    }

    func setActiveChat(_ id: UUID?) {
        settings.activeChatID = id
        Task { await conversation.setActiveChat(id: id) }
    }

    func isQuotaExhausted(_ model: ModelDescriptor) -> Bool {
        CloudProvider(source: model.source).flatMap { cloudStores[$0] }?.isExhausted == true
    }

    func exhaustedText(for model: ModelDescriptor) -> String {
        CloudProvider(source: model.source).flatMap { cloudStores[$0] }?.exhaustedText ?? ""
    }
}

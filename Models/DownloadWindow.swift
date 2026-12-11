//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import Observation
import SwiftUI

// DownloadViewModel

@MainActor
@Observable
final class DownloadViewModel {
    enum Hub: String, CaseIterable, Identifiable {
        case huggingFace, modelScope, link, api
        var id: String { rawValue }
        var source: ModelSource? {
            switch self {
            case .huggingFace: .huggingFace
            case .modelScope: .modelScope
            case .link, .api: nil
            }
        }
        var title: String {
            switch self {
            case .huggingFace, .modelScope: source?.displayName ?? ""
            case .link: String(localized: "By Link", table: "Models")
            case .api: String(localized: "Connect by API", table: "App")
            }
        }
        @MainActor var icon: Image {
            if let owner = source?.avatarOwner, let avatar = ModelIcons.shared.avatar(owner) {
                return Image(nsImage: ModelIcons.rounded(avatar, side: 14))
            }
            switch self {
            case .huggingFace, .modelScope: return Image(systemName: "shippingbox")
            case .link: return Image(systemName: "link")
            case .api: return Image(systemName: "network")
            }
        }
        var prompt: String {
            switch self {
            case .huggingFace, .modelScope: ""
            case .link: String(localized: "Repository or link", table: "Models")
            case .api: String(localized: "Model name", table: "Models")
            }
        }

    }

    struct Row: Identifiable, Equatable {
        var id: String { repoID }
        var repoID: String  // `org/repo` or `modelscope:org/repo`
        var source: ModelSource
        var owners: ModelOwners
        var title: String
        var sizeBytes: Int64?
        var quantization: String?
        var kind: ModelKind?
        var contextLength: Int?
        var isGated = false
        var detailsLoaded = false
        var isMLX = true
        var lastModified: Date?
        var kvCache: KVCacheProfile?
        var baseModel: String?
        var summary: String?
        var pageURL: URL? { ModelReference.parse(repoID)?.pageURL }
    }

    enum Verdict: Equatable {
        case fits(String), unknown(String), tooLarge(String)
        var symbol: String {
            switch self {
            case .fits: "checkmark.circle.fill"
            case .unknown: "questionmark.circle.fill"
            case .tooLarge: "exclamationmark.triangle.fill"
            }
        }
        var detail: String {
            switch self {
            case .fits(let s), .unknown(let s), .tooLarge(let s): s
            }
        }
    }

    struct RemoteDraft: Identifiable {
        let id = UUID()
        var name: String
        var address = "http://localhost:8080"
        var token = ""
        var isSaving = false
        var error: String?
    }

    private let container: AppContainer
    var hub: Hub = .huggingFace
    var remoteDrafts: [RemoteDraft] = []
    var query = ""
    private(set) var rows: [Row] = []
    private(set) var isSearching = false
    private(set) var searchError: String?
    private(set) var hasSearched = false
    private var searchTask: Task<Void, Never>?
    private var detailTasks: [String: Task<Void, Never>] = [:]
    private var summaryTasks: [String: Task<String?, Never>] = [:]

    init(container: AppContainer) {
        self.container = container
    }

    func clearQuery() {
        query = ""
        if hub != .api { search() }
    }

    func search() {
        if hub == .api { return addRemoteDraft() }
        searchTask?.cancel()
        detailTasks.values.forEach { $0.cancel() }
        detailTasks = [:]
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchError = nil
        guard !q.isEmpty else {
            rows = []
            hasSearched = false
            isSearching = false
            return
        }
        isSearching = true
        hasSearched = true
        rows = []
        let hub = hub
        searchTask = Task {
            do {
                switch hub {
                case .huggingFace: try await searchHuggingFace(q)
                case .modelScope: try await searchModelScope(q)
                case .link: try await resolveLink(q)
                case .api: break
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                // Gated repo while searching asks for the token like a download.
                if case HubError.gatedRepositoryRequiresToken = error, container.hubClient.token == nil {
                    container.tokenPromptRequested = true
                } else {
                    searchError = AppContainer.describe(error)
                }
            }
            guard !Task.isCancelled else { return }
            isSearching = false
        }
    }

    // Connect by API

    private func addRemoteDraft() {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            searchError = String(localized: "Type the model's name as the server knows it, e.g. qwen3:8b.", table: "Models")
            return
        }
        searchError = nil
        remoteDrafts.append(RemoteDraft(name: name))
        query = ""
    }

    func saveRemote(_ id: UUID) {
        guard let index = remoteDrafts.firstIndex(where: { $0.id == id }) else { return }
        remoteDrafts[index].isSaving = true
        remoteDrafts[index].error = nil
        let draft = remoteDrafts[index]
        Task {
            do {
                try await container.connectRemote(model: draft.name, address: draft.address, token: draft.token)
                remoteDrafts.removeAll { $0.id == id }
            } catch {
                guard let i = remoteDrafts.firstIndex(where: { $0.id == id }) else { return }
                remoteDrafts[i].isSaving = false
                remoteDrafts[i].error = "\(error)"
            }
        }
    }

    // `org/name` narrows the search to that author.
    private func searchHuggingFace(_ q: String) async throws {
        let parts = q.split(separator: "/", maxSplits: 1).map(String.init)
        let found =
            parts.count == 2
            ? try await container.hubClient.search(query: parts[1], author: parts[0], limit: 40)
            : try await container.hubClient.search(query: q, limit: 40)
        try Task.checkCancellation()
        rows = found.filter(\.isMLX).map {
            let baseModel = ModelOwners.baseModel(fromTags: $0.tags ?? [])
            return Row(
                repoID: $0.id, source: .huggingFace, owners: ModelOwners(repoID: $0.id, baseModel: baseModel),
                title: $0.displayName, isGated: $0.isGated, isMLX: $0.isMLX, lastModified: $0.lastModified, baseModel: baseModel)
        }
        // Fetch details for all rows up front; ordering depends on every verdict.
        for row in rows {
            loadDetails(for: row.repoID)
            loadSummary(for: row.repoID)
        }
    }

    // ModelScope search has size and base model; config per row.
    private func searchModelScope(_ q: String) async throws {
        let found = try await container.modelScopeClient.search(query: q, limit: 40)
        try Task.checkCancellation()
        rows = found.map { Self.row(modelScope: $0) }
        for row in rows {
            loadDetails(for: row.repoID)
            loadSummary(for: row.repoID)
        }
    }

    private static func row(modelScope model: ModelScopeModel) -> Row {
        let repoID = ModelScopeClient.prefix + model.id
        return Row(
            repoID: repoID, source: .modelScope, owners: ModelOwners(repoID: repoID, baseModel: model.baseModel),
            title: model.displayName, sizeBytes: model.storageSize, isMLX: model.isMLX, lastModified: model.lastUpdated,
            baseModel: model.baseModel)
    }

    private func resolveLink(_ q: String) async throws {
        guard let reference = ModelReference.parse(q) else {
            searchError = String(localized: "Enter mlx-community/Qwen3.5-9B-MLX-4bit or a huggingface.co / modelscope.cn link", table: "Models")
            return
        }
        switch reference {
        case .huggingFace(let repoID):
            let info = try await container.hubClient.info(repoID: repoID)
            try Task.checkCancellation()
            let baseModel = ModelOwners.baseModel(fromTags: info.tags ?? [])
            var row = Row(
                repoID: info.id, source: .huggingFace, owners: ModelOwners(repoID: info.id, baseModel: baseModel),
                title: info.id.split(separator: "/").last.map(String.init) ?? info.id, isGated: info.gated?.isGated ?? false,
                isMLX: info.tags?.contains("mlx") == true, baseModel: baseModel)
            apply(info: info, classification: try? await container.hubClient.classify(repoID: repoID), to: &row)
            rows = [row]
        case .modelScope(let repoID):
            let info = try await container.modelScopeClient.info(repoID: repoID)
            try Task.checkCancellation()
            rows = [Self.row(modelScope: info)]
            loadDetails(for: rows[0].repoID)
        }
        loadSummary(for: rows[0].repoID)
    }

    func loadDetails(for repoID: String) {
        guard detailTasks[repoID] == nil, let row = rows.first(where: { $0.repoID == repoID }), !row.detailsLoaded else { return }
        if case .modelScope(let id) = ModelReference.parse(repoID) { return loadModelScopeDetails(for: repoID, hubRepoID: id) }
        detailTasks[repoID] = Task {
            defer { detailTasks[repoID] = nil }
            async let info = container.hubClient.info(repoID: repoID)
            async let cls = container.hubClient.classify(repoID: repoID)
            let loadedInfo = try? await info
            let classification = try? await cls
            guard !Task.isCancelled, let i = rows.firstIndex(where: { $0.repoID == repoID }) else { return }
            if let loadedInfo {
                apply(info: loadedInfo, classification: classification, to: &rows[i])
            } else {
                rows[i].detailsLoaded = true
            }
        }
    }

    func loadSummary(for repoID: String) {
        guard let row = rows.first(where: { $0.repoID == repoID }), row.summary == nil else { return }
        var sources = [row.baseModel].compactMap { $0 }
        if case .huggingFace(let id) = ModelReference.parse(repoID), !sources.contains(id) { sources.append(id) }
        Task {
            for source in sources {
                guard let text = await summary(of: source) else { continue }
                if let i = rows.firstIndex(where: { $0.repoID == repoID }) { rows[i].summary = text }
                return
            }
        }
    }

    private func summary(of repoID: String) async -> String? {
        if let task = summaryTasks[repoID] { return await task.value }
        let client = container.hubClient
        let task = Task { (try? await client.cardSummary(repoID: repoID)) ?? nil }
        summaryTasks[repoID] = task
        return await task.value
    }

    private func loadModelScopeDetails(for repoID: String, hubRepoID: String) {
        detailTasks[repoID] = Task {
            defer { detailTasks[repoID] = nil }
            let classification = (try? await container.modelScopeClient.config(repoID: hubRepoID)).map {
                HubModelClassification.classify(configJSON: $0)
            }
            guard !Task.isCancelled, let i = rows.firstIndex(where: { $0.repoID == repoID }) else { return }
            rows[i].quantization = classification?.quantization
            rows[i].kind = classification?.kind
            rows[i].contextLength = classification?.contextLength
            rows[i].kvCache = classification?.kvCache
            rows[i].detailsLoaded = true
        }
    }

    private func apply(info: HubModelInfo, classification: HubModelClassification?, to row: inout Row) {
        row.sizeBytes = info.totalBytes
        row.quantization = classification?.quantization
        row.kind = classification?.kind
        row.contextLength = classification?.contextLength
        row.kvCache = classification?.kvCache
        row.detailsLoaded = true
    }

    // Order: fits, uncertain, too large; newest first.

    var sortedRows: [Row] {
        func rank(_ row: Row) -> Int {
            switch verdict(for: row) {
            case .fits: 0
            case .unknown: 1
            case .tooLarge: 2
            }
        }
        return rows.enumerated().sorted { a, b in
            let (ra, rb) = (rank(a.element), rank(b.element))
            if ra != rb { return ra < rb }
            let (da, db) = (a.element.lastModified ?? .distantPast, b.element.lastModified ?? .distantPast)
            return da != db ? da > db : a.offset < b.offset
        }
        .map(\.element)
    }

    // Verdict

    func fit(for row: Row) -> ModelFitReport? {
        guard row.detailsLoaded, let bytes = row.sizeBytes, bytes > 0 else { return nil }
        return ModelFitReport.evaluate(
            modelBytes: bytes, contextLength: row.contextLength, hardware: container.hardware, kvCache: row.kvCache,
            availableBytes: HardwareProfile.availableMemoryBytes())
    }

    func verdict(for row: Row) -> Verdict {
        guard row.detailsLoaded else { return .unknown(String(localized: "Checking size and architecture…", table: "Models")) }
        guard let fit = fit(for: row) else { return .unknown(String(localized: "Model size is unknown.", table: "Models")) }
        let hardware = container.hardware
        let machine = "\(hardware.chipName), \(hardware.memoryGB) GB"
        let needed = (Int64(hardware.memoryBytes) - fit.memoryAfterLoadBytes).memorySizeText
        let limit = Int64(hardware.wiredLimitBytes).memorySizeText
        if fit.fit == .no {
            return .tooLarge(String(localized: "Won't fit: needs about \(needed), but \(machine) can give a model at most \(limit).", table: "Models"))
        }
        if row.isGated, container.hubClient.token == nil {
            return .unknown(
                String(localized: "Gated repository: add a Hugging Face access token (key button in the toolbar) to download it.", table: "Models"))
        }
        if !row.isMLX {
            return .unknown(
                String(localized: "Not an MLX build: it may be large and may fail to load. Prefer an MLX conversion of this model.", table: "Models"))
        }
        if fit.warnings.contains("memory-busy") {
            let free = Int64(HardwareProfile.availableMemoryBytes()).memorySizeText
            // Fits; current memory pressure is shown by stars.
            return .fits(
                String(
                    localized:
                        "Would fit (about \(needed) of \(limit)), but only \(free) is free right now: close some apps or expect swapping.",
                    table: "Models"
                ))
        }
        if fit.fit == .tight {
            return .unknown(
                String(localized: "Fits, but tightly: needs about \(needed) of \(limit); little memory will be left.", table: "Models"))
        }
        let left = max(0, fit.memoryAfterLoadBytes).memorySizeText
        return .fits(String(localized: "Fits \(machine): about \(left) left for the system.", table: "Models"))
    }

    func destination(for repoID: String) -> String {
        guard let reference = ModelReference.parse(repoID) else { return "" }
        return (container.paths.models.appendingPathComponent(reference.directoryName).path as NSString).abbreviatingWithTildeInPath
    }
}

// ModelLibraryView

// APIConnectionForm

// The API connection form: name, link and token in one row with one Connect button; edits update in place.
struct APIConnectionForm: View {
    @Bindable var viewModel: DownloadViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var draft: DownloadViewModel.RemoteDraft {
        viewModel.remoteDrafts.first ?? DownloadViewModel.RemoteDraft(name: "")
    }

    private func update(_ mutate: (inout DownloadViewModel.RemoteDraft) -> Void) {
        if viewModel.remoteDrafts.isEmpty { viewModel.remoteDrafts = [DownloadViewModel.RemoteDraft(name: "")] }
        mutate(&viewModel.remoteDrafts[0])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                TextField(String(localized: "Model name", table: "Models"), text: Binding(
                    get: { draft.name }, set: { value in update { $0.name = value } }))
                    .textFieldStyle(.plain).frame(maxWidth: 200).searchCapsule()
                    .accessibilityIdentifier("model.api.name")
                TextField(String(localized: "Address and port, e.g. http://localhost:8080", table: "Models"), text: Binding(
                    get: { draft.address }, set: { value in update { $0.address = value } }))
                    .textFieldStyle(.plain).searchCapsule()
                    .accessibilityIdentifier("model.api.address")
                SecureField(String(localized: "Token (optional)", table: "Models"), text: Binding(
                    get: { draft.token }, set: { value in update { $0.token = value } }))
                    .textFieldStyle(.plain).frame(maxWidth: 180).searchCapsule()
                    .accessibilityIdentifier("model.api.token")
                if draft.isSaving {
                    WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion).frame(width: 24)
                } else {
                    Button(String(localized: "Connect", table: "App")) { viewModel.saveRemote(draft.id) }
                        .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
                        .frame(height: 38)
                        .accessibilityIdentifier("model.api.connect")
                        .disabled(
                            draft.name.trimmingCharacters(in: .whitespaces).isEmpty
                                || draft.address.trimmingCharacters(in: .whitespaces).isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
            if let error = draft.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red).lineLimit(3)
            }
        }
    }
}

// ModelLibraryHeader

struct ModelLibraryHeader: View {
    @Bindable var viewModel: DownloadViewModel
    @Environment(AppContainer.self) private var container
    @State private var showsToken = false
    @FocusState private var searchFocused: Bool
    // Which hubs this section offers: the local library hides "Connect by API".
    var hubs: [DownloadViewModel.Hub] = DownloadViewModel.Hub.allCases

    private var confirmsName: Bool { viewModel.hub == .api || viewModel.hub == .link }

    var body: some View {
        HStack(spacing: 10) {
            // Glass capsule hub menu with system check marks.
            Menu {
                Picker(String(localized: "Hub", table: "Models"), selection: $viewModel.hub) {
                    ForEach(hubs) { hub in
                        Label {
                            Text(verbatim: hub.title)
                        } icon: {
                            hub.icon
                        }
                        .labelStyle(.titleAndIcon)
                        .tag(hub)
                    }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    viewModel.hub.icon
                    Text(verbatim: viewModel.hub.title)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
                .contentShape(Capsule())
                .glassEffect(.regular.interactive(), in: Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(String(localized: "Hub", table: "Models"))
            // Search capsule: magnifier left, clear right; exact-name modes confirm on the right.
            HStack(spacing: 6) {
                if !confirmsName { actionButton }
                TextField(viewModel.hub.prompt, text: $viewModel.query)
                    .textFieldStyle(.plain).frame(minWidth: 120, maxWidth: .infinity)
                    .focused($searchFocused)
                    .accessibilityLabel(String(localized: "Search", table: "Models"))
                    .onSubmit { viewModel.search() }
                    .onExitCommand { clearQuery() }
                if !viewModel.query.isEmpty {
                    Button {
                        clearQuery()
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                    }
                    .buttonStyle(.plain).foregroundStyle(.tertiary)
                    .accessibilityLabel(String(localized: "Clear", table: "Models"))
                }
                if confirmsName { actionButton.padding(.leading, 4) }
            }
            .searchCapsule()
            Button {
                showsToken.toggle()
            } label: {
                Image(systemName: "key").font(.system(size: 16)).frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(String(localized: "Hugging Face Token", table: "Models"))
            .popover(isPresented: $showsToken, arrowEdge: .bottom) {
                TokenSettingsView(isPresented: $showsToken).environment(container)
            }
        }
        // A gated repo opens the token popover.
        .onChange(of: container.tokenPromptRequested, initial: true) { _, requested in
            guard requested else { return }
            showsToken = true
            container.tokenPromptRequested = false
        }
    }

    private var actionButton: some View {
        Button {
            viewModel.search()
        } label: {
            Image(systemName: confirmsName ? "checkmark.circle" : "magnifyingglass").font(.system(size: 16))
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .accessibilityLabel(viewModel.hub == .api ? String(localized: "Add", table: "App") : String(localized: "Search", table: "Models"))
    }

    private func clearQuery() {
        viewModel.clearQuery()
        searchFocused = true
    }
}

// ModelLibraryView

struct ModelLibraryView: View {
    @Bindable var viewModel: DownloadViewModel
    @Environment(AppContainer.self) private var container
    @State private var drafterTarget: String?
    @State private var drafterCandidates: [String: [String]] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // The API section lists only remote models and connection drafts.
    var apiOnly = false

    var body: some View {
        content(viewModel)
            // Re-check remote servers once a minute, only here.
            .task {
                while !Task.isCancelled {
                    container.checkModelAvailability(force: true)
                    try? await Task.sleep(for: .seconds(60))
                }
            }
    }

    private func content(_ vm: DownloadViewModel) -> some View {
        @Bindable var vm = vm
        return VStack(spacing: 0) {
            if !apiOnly, let error = vm.searchError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor).font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
            }
            if !apiOnly, vm.hasSearched {
                ScrollView {
                    LazyVStack(spacing: 0) { results(vm) }.padding(.horizontal, 16).padding(.vertical, 4)
                }
                .frame(minHeight: 80, maxHeight: .infinity)
                .scrollEdgeEffectHidden(true, for: .top)  // no band under the toolbar, as in the chat
            } else {
                Spacer(minLength: 0)
            }
            // Token statistics above the connected models card, as in the cloud sections.
            tokenUsageCard
            // Card first; results take what is left.
            library.layoutPriority(1)
        }
    }

    private var tokenUsageCard: some View {
        TokenUsageCard(
            stats: apiOnly ? container.apiTokenStatistics : container.localTokenStatistics,
            intervals: [.day, .week, .month],
            showsCache: apiOnly,
            totals: { (apiOnly ? container.apiTokenStatistics : container.localTokenStatistics).totals(for: $0) },
            onReset: { apiOnly ? container.resetAPIUsage() : container.resetLocalTokenUsage() })
            .padding(.horizontal, 16).padding(.top, 8)
    }

    // Results

    @ViewBuilder
    private func results(_ vm: DownloadViewModel) -> some View {
        // A row that is downloading lives at the top of the library list instead.
        let visible = vm.sortedRows.filter { row in !container.downloads.contains { $0.repoID == row.repoID } }
        ForEach(visible) { row in
            resultRow(row, vm)
            Divider()
        }
        if vm.isSearching {
            WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion).frame(maxWidth: .infinity).padding(12)
        } else if visible.isEmpty, vm.searchError == nil {
            Text(String(localized: "Nothing found.", table: "Models")).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(24)
        }
    }

    private func resultRow(_ row: DownloadViewModel.Row, _ vm: DownloadViewModel) -> some View {
        let verdict = vm.verdict(for: row)
        let installed = container.models.contains { $0.repoID.lowercased() == row.repoID.lowercased() }
        return HStack(spacing: 14) {
            rowText(
                source: row.source, owners: row.owners, repoID: row.repoID, sizeBytes: row.sizeBytes, quantization: row.quantization,
                detail: detail(repoID: row.repoID, kind: row.kind, contextLength: row.contextLength), gated: row.isGated,
                stars: vm.fit(for: row)?.stars, summary: row.summary, pageURL: row.pageURL)
            Spacer(minLength: 8)
            // The reason is a plain tooltip.
            Image(systemName: verdict.symbol)
                .font(.system(size: Self.pictogramSize))
                .foregroundStyle(.secondary)  // monochrome: the shape carries the verdict
                .accessibilityLabel(verdict.detail)
            if installed {
                Image(systemName: "checkmark").font(.system(size: Self.pictogramSize)).foregroundStyle(.secondary).frame(width: 24)
            } else {
                symbolButton("arrow.down.circle", String(localized: "Download", table: "App")) {
                    container.download(repoID: row.repoID, title: row.title, quantization: row.quantization, sizeBytes: row.sizeBytes)
                }
            }
        }
        .padding(.vertical, 12)
    }

    private func rowText(
        source: ModelSource?, owners: ModelOwners?, repoID: String, sizeBytes: Int64?, quantization: String?, detail: String,
        gated: Bool = false, stars: Int? = nil, summary: String? = nil, pageURL: URL? = nil
    ) -> some View {
        var line = AttributedString()
        var name = AttributedString(repoID.split(separator: "/").last.map(String.init) ?? repoID)
        name.font = .title3.weight(.semibold)
        var facts: [String] = []
        if let sizeBytes, sizeBytes > 0 { facts.append(sizeBytes.fileSizeText) }
        if let stars { facts.append(String(repeating: "★", count: stars)) }
        if let quantization, !quantization.isEmpty { facts.append(quantization) }
        var tail = AttributedString(facts.isEmpty ? "" : "   " + facts.joined(separator: "   "))
        tail.font = .body
        tail.foregroundColor = .secondary
        line.append(name)
        line.append(tail)
        return HStack(alignment: .center, spacing: 12) {
            if let source { ModelIconView(owners: owners, source: source, size: 24) }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(line).font(.title3).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if gated { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
                }
                if !detail.isEmpty {
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if summary != nil || pageURL != nil { summaryText(summary, pageURL: pageURL) }
            }
        }
    }

    private func summaryText(_ summary: String?, pageURL: URL?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let summary {
                Text(verbatim: summary).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let pageURL, let host = pageURL.host() {
                Link(destination: pageURL) { Text(verbatim: host.replacingOccurrences(of: "www.", with: "") + " ↗") }
                    .fixedSize()
            }
        }
        .font(.caption)
    }

    enum DrafterMark { case none, off, on }

    private func detail(repoID: String, kind: ModelKind?, contextLength: Int?, drafter: DrafterMark = .none) -> String {
        var parts = [repoID]
        if let kind { parts.append(kind == .vlm ? String(localized: "text, images → text", table: "Models") : String(localized: "text → text", table: "Models")) }
        if let contextLength, contextLength > 0 { parts.append(String(localized: "up to \(contextLength / 1024)k context", table: "Models")) }
        switch drafter {
        case .none: break
        case .off: parts.append(String(localized: "MTP off", table: "Models"))
        case .on: parts.append("MTP")
        }
        return parts.joined(separator: " · ")
    }

    // Downloads first, then installed models.

    private var library: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(apiOnly ? String(localized: "Connected models", table: "Models") : String(localized: "Connected Models", table: "App")).font(.headline).padding(.bottom, 4)
            ViewThatFits(in: .vertical) {
                libraryRows
                ScrollView { libraryRows }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .glassCard(radius: 22)
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 16)
    }

    private var newDownloads: [AppContainer.ActiveDownload] {
        guard !apiOnly else { return [] }  // API models are not downloaded.
        let installed = Set(container.models.map { $0.repoID.lowercased() })
        return container.orderedDownloads.filter { !installed.contains($0.repoID.lowercased()) }
    }

    private var installedModels: [ModelDescriptor] {
        if apiOnly { return container.models.filter { $0.source == .remote } }
        // The local library keeps hub downloads; API models live in their own section.
        return container.models.filter { !$0.source.isCloud && $0.source != .remote }
    }

    private var libraryRows: some View {
        VStack(spacing: 0) {
            let downloads = newDownloads
            ForEach(Array(downloads.enumerated()), id: \.element.id) { index, download in
                if index > 0 { Divider() }
                downloadRow(download)
            }
            ForEach(Array(installedModels.enumerated()), id: \.element.id) { index, model in
                if index > 0 || !downloads.isEmpty { Divider() }
                installedRow(model)
            }
            // A broken model being downloaded again already has its row above.
            let broken = apiOnly ? [] : container.brokenModels.filter { model in
                let repoID = ModelReference(directoryName: model.id)?.repoID.lowercased()
                return !downloads.contains { $0.repoID.lowercased() == repoID }
            }
            ForEach(Array(broken.enumerated()), id: \.element.id) { index, model in
                if index > 0 || !downloads.isEmpty || !installedModels.isEmpty { Divider() }
                brokenRow(model)
            }
            if !apiOnly {
                ForEach(Array(container.strayDrafters.enumerated()), id: \.element.id) { _, drafter in
                    Divider()
                    strayDrafterRow(drafter)
                }
            }
            if installedModels.isEmpty, downloads.isEmpty, broken.isEmpty {
                Text(
                    apiOnly
                        ? String(localized: "No API models yet. Connect one above by name or add a server by link.", table: "Models")
                        : String(localized: "No models yet. Click the empty search field to see recommended models, or search a hub.", table: "Models")
                )
                .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 16)
            }
        }
    }

    private func strayDrafterRow(_ drafter: ModelDescriptor) -> some View {
        HStack(alignment: .center, spacing: 14) {
            rowText(
                source: drafter.source, owners: drafter.owners, repoID: drafter.repoID, sizeBytes: drafter.sizeBytes,
                quantization: drafter.quantization,
                detail: drafter.baseModel.map { String(localized: "MTP drafter · attaches itself to \($0)", table: "Models") }
                    ?? String(localized: "MTP drafter · not a chat model", table: "Models"))
            Spacer(minLength: 8)
            Self.mtpMark().frame(width: 24, height: 24).contentShape(Rectangle())
            symbolButton("trash", String(localized: "Delete Model", table: "Models"), role: .destructive) { container.deleteStrayDrafter(drafter) }
        }
        .padding(.vertical, 12)
    }

    private func brokenRow(_ model: ModelCatalog.BrokenModel) -> some View {
        let reference = ModelReference(directoryName: model.id)
        return HStack(alignment: .center, spacing: 14) {
            rowText(
                source: reference?.source, owners: reference.map { ModelOwners(repoID: $0.repoID, baseModel: nil) },
                repoID: reference?.repoID ?? model.id, sizeBytes: nil, quantization: nil,
                detail: String(localized: "Damaged — download again or delete", table: "Models"))
            Spacer(minLength: 8)
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: Self.pictogramSize)).foregroundStyle(.secondary)
            if reference != nil {
                symbolButton("arrow.down.circle", String(localized: "Download Again", table: "Models")) { container.redownload(model) }
            }
            symbolButton("trash", String(localized: "Delete Model", table: "Models"), role: .destructive) { container.deleteBroken(model) }
        }
        .padding(.vertical, 12)
    }

    private func installedRow(_ model: ModelDescriptor) -> some View {
        let update = container.downloads.first { $0.repoID.lowercased() == model.repoID.lowercased() }
        // Unreachable remote model: greyed out, with a re-check button.
        let unavailable = !container.isAvailable(model)
        // Split out for the type checker.
        var drafter = DrafterMark.none
        if container.drafterIsInstalled(for: model) { drafter = container.isSpeculative(model) ? .on : .off }
        // Show context only for remote models; local ones have a menu.
        let detailText = detail(
            repoID: model.repoID, kind: model.kind, contextLength: model.source.isRemote ? model.contextLength : nil,
            drafter: drafter)
        return HStack(alignment: .center, spacing: 14) {
            rowText(
                source: model.source, owners: model.owners, repoID: model.repoID, sizeBytes: model.sizeBytes,
                quantization: model.quantization, detail: detailText,
                stars: model.sizeBytes > 0 ? container.fit(for: model).stars : nil
            )
            .opacity(unavailable ? 0.4 : 1)
            .layoutPriority(1)  // narrow window shortens controls, not the name
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 14) {
                    // Remote models: server decides context and temperature.
                    if model.source != .remote {
                        contextPicker(model).disabled(unavailable)
                            .accessibilityIdentifier("model.context")
                        temperaturePicker(model).disabled(unavailable)
                            .accessibilityIdentifier("model.temperature")
                    }
                    reasoningButton(model)
                    if container.canSpeculate(model) { speculationButton(model) }
                    if model.source == .remote {
                        // API models: availability check, reasoning eye, delete.
                        if unavailable {
                            let checking = container.isCheckingAvailability
                            symbolButton("arrow.clockwise", String(localized: "Check whether the server answers", table: "Models")) {
                                container.checkModelAvailability(force: true)
                            }
                            .symbolEffect(.rotate, isActive: checking)
                            .disabled(checking)
                        }
                    } else if let update {
                        // During an update download: pause/continue and cancel.
                        transferControls(update)
                        symbolButton("xmark.circle", String(localized: "Cancel Update", table: "Models")) { container.cancelDownload(repoID: update.repoID) }
                    } else {
                        // Check for a newer revision and download it.
                        let checking = container.updates.checkingModels.contains(model.repoID)
                        symbolButton(
                            "arrow.triangle.2.circlepath",
                            container.updates.pendingModelUpdates[model.repoID] != nil
                                ? String(localized: "Update available: click to download", table: "Models")
                                : String(localized: "Check for an update and download it", table: "Models")
                        ) {
                            container.updates.checkAndUpdate(model)
                        }
                        .symbolEffect(.rotate, isActive: checking)
                        .disabled(checking)
                    }
                    symbolButton("trash", String(localized: "Delete Model", table: "Models"), role: .destructive) { container.deleteModel(model) }
                        .disabled(update != nil)
                        .accessibilityIdentifier("model.delete.\(model.id)")
                }
                if let update { updateProgress(update) }
                if unavailable {
                    Text(String(localized: "The server does not answer", table: "Models")).font(.caption).foregroundStyle(.secondary)
                }
                if let status = updateStatus(model) {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func updateProgress(_ update: AppContainer.ActiveDownload) -> some View {
        HStack(spacing: 8) {
            switch update.phase {
            case .running:
                Text(
                    update.progress.map { $0.fraction.formatted(.percent.precision(.fractionLength(0))) } ?? String(localized: "Starting…", table: "Models"))
                ProgressView(value: update.progress?.fraction ?? 0).frame(width: 160)
            case .queued:
                Text(String(localized: "Waiting for the current download to finish", table: "Models"))
            case .paused:
                Text(String(localized: "Paused", table: "Models"))
                ProgressView(value: update.progress?.fraction ?? 0).frame(width: 160)
            case .failed(let message):
                Text(message).foregroundStyle(.red).lineLimit(1).truncationMode(.middle)
            case .needsToken, .needsAccess:
                Text(String(localized: "Waiting for a Hugging Face access token", table: "Models"))
            case .finished:
                EmptyView()
            }
        }
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).controlSize(.small)
    }

    private func contextPicker(_ model: ModelDescriptor) -> some View {
        let maximum = model.contextLength
        let sizes = [131_072, 65536, 32768, 16384, 8192, 4096].filter { size in maximum.map { size < $0 } ?? true }
        let saved = container.settings.modelContextTokens[model.id] ?? 0
        let chosen = sizes.contains(saved) ? saved : 0
        let maximumTitle = maximum.map { String(localized: "Maximum (\($0 / 1024)k)", table: "Models") } ?? String(localized: "Maximum", table: "Models")
        // 0 stands for the maximum.
        return ChoiceMenu(
            items: [0] + sizes,
            choose: { container.setContextTokens($0, for: model) },
            row: { size in size == 0 ? Text(maximumTitle) : Text(verbatim: "\(size / 1024)k") }
        ) {
            Text(verbatim: chosen == 0 ? (maximum.map { "\($0 / 1024)k" } ?? String(localized: "Maximum", table: "Models")) : "\(chosen / 1024)k")
                .font(.callout)
        }
        .fixedSize()
    }

    private func updateStatus(_ model: ModelDescriptor) -> String? {
        if container.updates.checkingModels.contains(model.repoID) { return String(localized: "Checking for an update…", table: "Models") }
        if container.updates.pendingModelUpdates[model.repoID] != nil { return String(localized: "An update is available", table: "Models") }
        switch container.updates.modelCheckResults[model.repoID] {
        case .upToDate: return String(localized: "No update: the hub has the same revision", table: "Models")
        case .unreachable: return String(localized: "The hub did not answer", table: "Models")
        case .noRevision: return String(localized: "No recorded revision: download the model again to compare", table: "Models")
        case nil: return nil
        }
    }

    private func temperaturePicker(_ model: ModelDescriptor) -> some View {
        let standard = container.defaultTemperature(for: model)
        let chosen = container.temperature(for: model)
        // Greedy-only drafters fix the temperature at 0.
        let greedy = container.isSpeculative(model) && container.drafterNeedsGreedy(model)
        let shown = greedy ? 0 : (chosen ?? standard?.value)
        let choices: [Double?] = [nil] + Self.temperatures.map { Optional($0) }
        return ChoiceMenu(
            items: choices,
            choose: { container.setTemperature($0, for: model) },
            row: { value in
                // A model served elsewhere keeps no config here, so there is nothing of its own to follow.
                value.map { Text(verbatim: Self.temperatureText($0)) }
                    ?? Text(
                        standard.map {
                            let text = Self.temperatureText($0.value)
                            return $0.fromModel ? String(localized: "From the model (\(text))", table: "Models") : String(localized: "Default (\(text))", table: "Models")
                        } ?? String(localized: "Set by the server", table: "Models"))
            }
        ) {
            Text(verbatim: (shown.map(Self.temperatureText) ?? "–") + "t").font(.callout)
        }
        .fixedSize()
        .disabled(greedy)
    }

    private static let temperatures: [Double] = [0, 0.2, 0.4, 0.6, 0.8, 1.0, 1.2]

    private static func temperatureText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US")))
    }

    private func reasoningButton(_ model: ModelDescriptor) -> some View {
        let shown = container.showsReasoning(modelID: model.id)
        return symbolButton(
            shown ? "eye" : "eye.slash",
            shown ? String(localized: "The chat shows how this model thinks", table: "App") : String(localized: "Show how this model thinks", table: "App"),
            style: shown ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary)
        ) {
            container.setShowsReasoning(!shown, for: model)
        }
    }

    private func speculationButton(_ model: ModelDescriptor) -> some View {
        let installed = container.drafterIsInstalled(for: model)
        let on = installed && container.isSpeculative(model)
        let help =
            installed
            ? (on ? String(localized: "Faster answers are on", table: "App") : String(localized: "A drafter is installed, MTP is off", table: "Models"))
            : String(localized: "Faster answers (MTP): needs a drafter for this model", table: "Models")
        return Button {
            drafterTarget = drafterTarget == model.id ? nil : model.id
        } label: {
            Self.mtpMark().frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        .accessibilityLabel(help)
        .popover(
            isPresented: Binding(get: { drafterTarget == model.id }, set: { if !$0 { drafterTarget = nil } }), arrowEdge: .bottom
        ) {
            speculationSettings(model, installed: installed)
        }
    }

    private func speculationSettings(_ model: ModelDescriptor, installed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Faster answers (MTP)", table: "Models")).font(.headline)
            if installed {
                // Installed drafter and how to remove it.
                HStack(spacing: 8) {
                    Text(verbatim: container.installedDrafterRepo(for: model) ?? String(localized: "Installed drafter", table: "Models"))
                        .font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    symbolButton("trash", String(localized: "Remove Drafter", table: "Models"), role: .destructive) {
                        container.removeDrafter(for: model)
                        // State change redraws the popover without the drafter.
                        drafterCandidates[model.id] = []
                    }
                }
                Toggle(
                    String(localized: "Draft several tokens per round", table: "Models"),
                    isOn: Binding(get: { container.isSpeculative(model) }, set: { container.setSpeculative($0, for: model) })
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                Text(String(localized: "The model verifies every drafted token, so answers stay the same but stop varying.", table: "Models"))
                    .font(.caption).foregroundStyle(.secondary)
            } else if let download = container.drafterDownload(for: model) {
                // Drafter install in progress.
                HStack(spacing: 8) {
                    WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                    Text(verbatim: download.repoID).font(.callout).lineLimit(1).truncationMode(.middle)
                }
                if let error = download.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else if let progress = download.progress, progress.bytesTotal > 0 {
                    ProgressView(value: Double(progress.bytesReceived), total: Double(progress.bytesTotal))
                }
            } else {
                Text(String(localized: "Prediction heads are published as a small separate repository for this checkpoint.", table: "Models"))
                    .font(.caption).foregroundStyle(.secondary)
                if let verdict = container.drafterVerdict(for: model) {
                    Text(verdict).font(.caption).foregroundStyle(.red)
                }
                if let candidates = drafterCandidates[model.id] {
                    if candidates.isEmpty {
                        Text(String(localized: "The hub lists no MLX drafter for this model.", table: "Models")).font(.callout)
                    }
                    // Drafters found by the hub's base-model tag.
                    ForEach(candidates, id: \.self) { candidate in
                        HStack(spacing: 8) {
                            Text(verbatim: candidate).font(.callout).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            symbolButton("arrow.down.circle", String(localized: "Download", table: "App")) {
                                container.installDrafter(repoID: candidate, for: model)
                                drafterTarget = nil
                            }
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                        Text(String(localized: "Looking for a drafter…", table: "Models")).font(.callout)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 640, alignment: .leading)
        // Each opening queries the hub; closing cancels.
        .task(id: installed) {
            guard !installed else { return }
            drafterCandidates[model.id] = nil
            let found = await container.drafterCandidates(for: model)
            guard !Task.isCancelled else { return }
            drafterCandidates[model.id] = found
        }
    }

    private func downloadRow(_ download: AppContainer.ActiveDownload) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 14) {
                // While downloading, the second line says where the files are going.
                rowText(
                    source: ModelReference.parse(download.repoID)?.source,
                    owners: ModelOwners(repoID: download.repoID, baseModel: nil), repoID: download.repoID,
                    sizeBytes: download.sizeBytes ?? download.progress?.bytesTotal, quantization: download.quantization,
                    detail: download.drafterFor.map { String(localized: "MTP drafter for \($0)", table: "Models") }
                        ?? viewModel.destination(for: download.repoID))
                Spacer(minLength: 8)
                downloadControls(download)
            }
            downloadStatus(download)
        }
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func downloadControls(_ download: AppContainer.ActiveDownload) -> some View {
        HStack(spacing: 12) {
            transferControls(download)
            switch download.phase {
            case .failed, .needsToken, .needsAccess:
                symbolButton("arrow.clockwise.circle", String(localized: "Try Again", table: "Models")) {
                    container.download(
                        repoID: download.repoID, title: download.title, quantization: download.quantization, sizeBytes: download.sizeBytes)
                }
            case .running, .paused, .queued, .finished:
                EmptyView()
            }
            symbolButton("xmark.circle", String(localized: "Cancel", table: "App")) { container.cancelDownload(repoID: download.repoID) }
        }
    }

    @ViewBuilder
    private func transferControls(_ download: AppContainer.ActiveDownload) -> some View {
        switch download.phase {
        case .running:
            symbolButton("pause.circle", String(localized: "Pause", table: "Models")) { container.pauseDownload(repoID: download.repoID) }
        case .paused:
            symbolButton("play.circle", String(localized: "Continue", table: "Models")) { container.resumeDownload(repoID: download.repoID) }
        case .queued:
            symbolButton("play.circle", String(localized: "Download this one first", table: "Models")) { container.resumeDownload(repoID: download.repoID) }
            symbolButton("pause.circle", String(localized: "Pause", table: "Models")) { container.pauseDownload(repoID: download.repoID) }
        case .failed, .needsToken, .needsAccess, .finished:
            EmptyView()
        }
    }

    @ViewBuilder
    private func downloadStatus(_ download: AppContainer.ActiveDownload) -> some View {
        switch download.phase {
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red)
        case .needsToken:
            Text(String(localized: "Waiting for a Hugging Face access token", table: "Models")).font(.caption).foregroundStyle(.secondary)
        case .needsAccess:
            redLink(
                String(localized: "Your Hugging Face account has no access to this model yet. Click to open its page and request access.", table: "Models")
            ) {
                if let url = URL(string: "https://huggingface.co/\(download.repoID)") { NSWorkspace.shared.open(url) }
            }
        case .finished:
            Text(String(localized: "Done", table: "Models")).font(.caption).foregroundStyle(.green)
        case .queued:
            Text(String(localized: "Waiting for the current download to finish", table: "Models")).font(.caption).foregroundStyle(.secondary)
        case .paused:
            ProgressView(value: download.progress?.fraction ?? 0)
            Text(String(localized: "Paused", table: "Models")).font(.caption).foregroundStyle(.secondary)
        case .running:
            if let p = download.progress, p.bytesTotal > 0 {  // nothing to show until the size is known
                ProgressView(value: p.fraction)
                Text(
                    verbatim:
                        "\(p.fraction.formatted(.percent.precision(.fractionLength(0)))) · \(p.bytesReceived.fileSizeText) / \(p.bytesTotal.fileSizeText) · \(Int64(p.bytesPerSecond).fileSizeText)/s · \(p.currentFile)"
                )
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            } else {
                ProgressView().progressViewStyle(.linear)
                Text(String(localized: "Starting…", table: "Models")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func redLink(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.caption).foregroundStyle(.red).underline().multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
    }

    private static let pictogramSize: CGFloat = 14

    private static func mtpMark() -> some View {
        Text(verbatim: "MTP")
            .font(.system(size: 8, weight: .semibold, design: .rounded))
            .fixedSize()
            .padding(.horizontal, 3).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.foreground, lineWidth: 1))
    }

    private func symbolButton(
        _ symbol: String, _ help: String, role: ButtonRole? = nil, style: AnyShapeStyle = AnyShapeStyle(.secondary),
        action: @escaping () -> Void
    ) -> some View {
        SymbolButton(symbol: symbol, help: help, role: role, size: Self.pictogramSize, style: style, action: action)
    }
}

// TokenSettingsView

struct TokenSettingsView: View {
    @Binding var isPresented: Bool
    @Environment(AppContainer.self) private var container
    @State private var hfToken = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(String(localized: "Hugging Face Access Token", table: "Models")).font(.headline)
                Spacer()
                // The globe opens the page where a token is created.
                Button {
                    if let url = URL(string: "https://huggingface.co/settings/tokens") { NSWorkspace.shared.open(url) }
                } label: {
                    Image(systemName: "globe").font(.title3)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .foregroundStyle(.secondary)
                .accessibilityLabel(String(localized: "Get a token on huggingface.co", table: "Models"))
            }
            Text(String(localized: "Needed only for gated models. Create a token with the Read role and paste it here.", table: "Models"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField(String(localized: "Access token", table: "Models"), text: $hfToken, prompt: Text(verbatim: "hf_…"))
                .glassField()
                .onSubmit(save)
            HStack {
                Spacer()
                Button(String(localized: "Save Token", table: "Models"), action: save).buttonStyle(.glass)
            }
        }
        .padding(16)
        .frame(width: 380)
        .onAppear { hfToken = container.settings.huggingFaceToken ?? "" }
        // Coming back from the browser with a copied token: offer it right away.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if hfToken.isEmpty, let copied = NSPasteboard.general.string(forType: .string), copied.hasPrefix("hf_") {
                hfToken = copied.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func save() {
        container.saveHuggingFaceTokenAndRetry(hfToken)
        isPresented = false
    }
}

// RemoteDraftRow

private struct RemoteDraftRow: View {
    @Binding var draft: DownloadViewModel.RemoteDraft
    var onSave: () -> Void
    var onCancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "network").font(.system(size: 16)).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 6) {
                TextField(String(localized: "Model name", table: "Models"), text: $draft.name)
                    .glassField().font(.title3)
                HStack(spacing: 8) {
                    TextField(String(localized: "Address and port, e.g. http://localhost:8080", table: "Models"), text: $draft.address)
                        .glassField()
                    SecureField(String(localized: "Token (optional)", table: "Models"), text: $draft.token)
                        .glassField().frame(maxWidth: 220)
                }
                if let error = draft.error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red).lineLimit(3)
                }
            }
            .disabled(draft.isSaving)
            if draft.isSaving {
                WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion).frame(width: 24)
            } else {
                SymbolButton(
                    symbol: "checkmark.circle", help: String(localized: "Save: check the model on the server and add it", table: "Models"),
                    action: onSave
                )
                .disabled(
                    draft.name.trimmingCharacters(in: .whitespaces).isEmpty || draft.address.trimmingCharacters(in: .whitespaces).isEmpty
                )
                .keyboardShortcut(.defaultAction)
            }
            SymbolButton(symbol: "xmark.circle", help: String(localized: "Cancel", table: "App"), action: onCancel)
        }
        .padding(.vertical, 12)
    }
}

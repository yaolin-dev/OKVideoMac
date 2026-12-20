import Foundation
import OKVideoCore

/// Opt-in timings contain only opaque IDs, counts and durations.
enum SearchLatencyTrace {
    static let enabled = ProcessInfo.processInfo.environment["OKVIDEOMAC_SEARCH_DIAGNOSTICS"] == "1"
    static func record(_ phase: String, id: String, started: TimeInterval, count: Int = 0) {
        guard enabled else { return }
        let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
        let line = "search_timing phase=\(phase) id=\(id) ms=\(ms) count=\(count)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}

/// Lives with one Dex provider, so changing its configuration/JAR/account
/// cannot carry a stale ranking into a replacement provider. No results cached.
final class TVBoxSearchPerformance: @unchecked Sendable {
    private let lock = NSLock()
    private let now: @Sendable () -> TimeInterval
    private var sample: (rank: Int, elapsed: TimeInterval, recorded: TimeInterval)?
    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }
    func record(elapsed: TimeInterval, resultCount: Int, succeeded: Bool) {
        lock.lock(); defer { lock.unlock() }
        sample = (succeeded ? (resultCount > 0 ? 0 : 2) : 3, max(0, elapsed), now())
    }
    var priority: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        guard let sample, now() - sample.recorded < 1_800 else { return 100 }
        return Double(sample.rank) * 100 + min(sample.elapsed, 99)
    }
}

/// Publish the first result immediately and the trailing batch on a timer,
/// even when no further providers return. Cancel when the search owner leaves.
@MainActor final class SearchSnapshotPublisher<Value: Equatable> {
    private let interval: TimeInterval
    private let publish: (Value) -> Void
    private var lastPublication: TimeInterval?
    private var lastValue: Value?
    private var pending: Value?
    private var timer: Task<Void, Never>?
    init(interval: TimeInterval = 0.12, publish: @escaping (Value) -> Void) {
        self.interval = interval; self.publish = publish
    }
    func submit(_ value: Value, immediately: Bool = false) {
        pending = value
        if immediately { flush(); return }
        let remaining = interval - (ProcessInfo.processInfo.systemUptime - (lastPublication ?? -.infinity))
        if remaining <= 0 { flush(); return }
        guard timer == nil else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
    func flush() {
        timer?.cancel(); timer = nil
        guard let value = pending else { return }
        pending = nil
        guard lastValue != value else { return }
        lastValue = value
        lastPublication = ProcessInfo.processInfo.systemUptime
        publish(value)
    }
    func cancel() { timer?.cancel(); timer = nil; pending = nil }
    deinit { timer?.cancel() }
}

/// Bounded, memory-only CatPaw search data. Profile/account edits advance the
/// generation so an old request cannot repopulate the new account's cache.
final class CatPawSearchMemory: @unchecked Sendable {
    struct Key: Hashable {
        let owner: String
        let keyword: String
        let page: Int
        let quick: Bool
    }
    private struct Entry { let page: VideoPage; let expires: TimeInterval; var accessed: TimeInterval }
    private let lock = NSLock()
    private let now: () -> TimeInterval
    private let lifetime: TimeInterval
    private var generation = UUID()
    private var entries: [Key: Entry] = [:]
    private var costs: [String: (seconds: TimeInterval, recorded: TimeInterval)] = [:]
    init(lifetime: TimeInterval = 30, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.lifetime = lifetime; self.now = now
    }
    func lookup(_ key: Key) -> (UUID, VideoPage?) {
        lock.lock(); defer { lock.unlock() }
        guard var entry = entries[key], entry.expires > now() else {
            entries[key] = nil; return (generation, nil)
        }
        entry.accessed = now(); entries[key] = entry
        return (generation, entry.page)
    }
    func insert(_ page: VideoPage, for key: Key, generation expected: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard expected == generation, !page.items.isEmpty, page.items.count <= 200 else { return }
        entries[key] = Entry(page: page, expires: now() + lifetime, accessed: now())
        while entries.count > 64 || entries.values.reduce(0, { $0 + $1.page.items.count }) > 5_000 {
            guard let oldest = entries.min(by: { $0.value.accessed < $1.value.accessed })?.key else { break }
            entries[oldest] = nil
        }
    }
    func invalidate(clearPerformance: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        generation = UUID(); entries.removeAll()
        if clearPerformance { costs.removeAll() }
    }
    func record(owner: String, elapsed: TimeInterval, succeeded: Bool) {
        lock.lock(); defer { lock.unlock() }
        let sample = succeeded ? max(0, elapsed) : max(20, elapsed)
        costs[owner] = ((costs[owner]?.seconds ?? sample) * 0.3 + sample * 0.7, now())
        if costs.count > 512, let oldest = costs.min(by: { $0.value.recorded < $1.value.recorded })?.key { costs[oldest] = nil }
    }
    func priority(owner: String) -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        guard let cost = costs[owner], now() - cost.recorded < 1_800 else { return 2 }
        return cost.seconds
    }
}

/// No scroll-position publication: recording an anchor must not invalidate the
/// SwiftUI graph during native scrolling. Keys belong to one search session.
@MainActor final class SearchBrowseMemory {
    var anchors: [String: PosterBrowseAnchor] = [:]
    private var presentations: [String: SearchStablePresentation] = [:]
    func presentation(for key: String) -> SearchStablePresentation {
        if let existing = presentations[key] { return existing }
        let result = SearchStablePresentation()
        presentations[key] = result
        return result
    }
    func acceptPendingOrders() { presentations.values.forEach { $0.acceptOrder() } }
    private var sourceOrder: [String] = []
    func orderedSources(_ sources: [SearchSiteOption]) -> [SearchSiteOption] {
        let byKey = Dictionary(uniqueKeysWithValues: sources.map { ($0.key, $0) })
        for item in sources where !sourceOrder.contains(item.key) { sourceOrder.append(item.key) }
        return sourceOrder.compactMap { byKey[$0] }
    }
    func reset() { sourceOrder.removeAll(); anchors = anchors.filter { $0.key.hasPrefix("folder:") }; presentations.removeAll() }
}

struct SearchPagingState: Equatable {
    static let initialMaximumResults = 600
    static let initialMaximumPerSite = 120
    var deferredPages: [String: Int] = [:]
    var cursors: [String: SearchPageCursor] = [:]
    var order: [String] = []
    var restricted: Set<String> = []
    var loading = false
    var stopped = false
    var lastServed: String?
    var revision = 0

    mutating func deferResults(_ pages: [String: Int]) {
        for (key, page) in pages { deferredPages[key] = min(deferredPages[key] ?? page, page) }
    }

    func cursorForLoading(_ key: String) -> SearchPageCursor? {
        guard let cursor = cursors[key] else { return nil }
        return deferredPages[key].map { cursor.replaying(from: $0) } ?? cursor
    }

    func keys(selected: String?) -> [String] {
        if let selected { return order.contains(selected) ? [selected] : [] }
        return order
    }

    func eligible(selected: String?, retry: Bool) -> [String] {
        let keys = keys(selected: selected)
        let pivot = lastServed.flatMap { keys.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        let rotated = Array(keys.dropFirst(pivot)) + Array(keys.prefix(pivot))
        return rotated.filter { key in
            guard let cursor = cursors[key], retry || (cursor.error == nil && !cursor.uncertain) else { return false }
            if deferredPages[key] != nil { return true }
            guard !cursor.ended,
                  !restricted.contains(key) || cursor.nextPage == 1 else { return false }
            return true
        }
    }
}

/// Keeps the reading order and representative poster stable while new providers
/// arrive. This object never publishes native scroll events into SwiftUI.
final class SearchStablePresentation {
    var atTop = true
    private(set) var hasPendingOrder = false
    private(set) var displayed: [SearchResultCluster] = []
    private var lastInput: [SearchResultCluster]?
    private var lastCanReorder = true
    private var latest: [SearchResultCluster] = []

    func acceptOrder() { displayed = latest; hasPendingOrder = false }

    func update(_ incoming: [SearchResultCluster], isLoading: Bool = false) -> [SearchResultCluster] {
        let canReorder = atTop && !isLoading
        if lastInput == incoming && lastCanReorder == canReorder { return displayed }
        lastInput = incoming
        lastCanReorder = canReorder
        let previous = Dictionary(uniqueKeysWithValues: displayed.map { ($0.id, $0) })
        latest = incoming.map { cluster in
            var cluster = cluster
            if let primary = previous[cluster.id]?.primary,
               let index = cluster.sources.firstIndex(where: { $0.id == primary.id }) {
                let retained = cluster.sources.remove(at: index)
                cluster.sources.insert(retained, at: 0)
            }
            return cluster
        }
        if canReorder || displayed.isEmpty { displayed = latest; hasPendingOrder = false }
        else {
            let byID = Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0) })
            let retained = displayed.compactMap { byID[$0.id] }
            let retainedIDs = Set(retained.map(\.id))
            displayed = retained + latest.filter { !retainedIDs.contains($0.id) }
            hasPendingOrder = displayed.map(\.id) != latest.map(\.id)
        }
        return displayed
    }
}

struct SearchPresentationInput: Equatable, Sendable {
    let key: String
    let items: [VideoSummary]
    let keyword: String
    let mergesDuplicates: Bool
    let sortOrder: SearchResultSortOrder
}

actor SearchPresentationWorker {
    func clusters(_ input: SearchPresentationInput) -> [SearchResultCluster] {
        guard !Task.isCancelled else { return [] }
        return SearchResultPresentation.clusters(from: input.items, keyword: input.keyword,
            mergesDuplicates: input.mergesDuplicates, sortOrder: input.sortOrder)
    }
}

/// A refreshing provider commits atomically on success, including a valid empty
/// result. A failed or unfinished provider keeps every previously loaded page.
enum SearchRefreshSnapshot {
    static func merge(retained: [VideoSummary], incoming: [VideoSummary], successfulKeys: Set<String>) -> [VideoSummary] {
        retained.filter { !successfulKeys.contains($0.siteKey) }
            + incoming.filter { successfulKeys.contains($0.siteKey) }
    }
}

@MainActor enum SearchPagingPresentation {
    static func footer(searchPaging: SearchPagingState, selectedSearchSiteKey: String?, isSearching: Bool,
                       resultCount: Int, sourceNames: [String: String]) -> PosterNativeFooterKey {
        let keys = searchPaging.keys(selected: selectedSearchSiteKey)
        let cursors = keys.compactMap { searchPaging.cursors[$0] }
        let ready = searchPaging.eligible(selected: selectedSearchSiteKey, retry: false)
        let retry = searchPaging.eligible(selected: selectedSearchSiteKey, retry: true)
        let busy = isSearching || searchPaging.loading
        let stopped = searchPaging.stopped
        let uncertain = cursors.contains { $0.uncertain }
        let failed = cursors.contains { $0.error != nil }
        let restricted = keys.contains { searchPaging.restricted.contains($0) && searchPaging.cursors[$0]?.ended != true }
        let text: String
        if busy {
            text = resultCount == 0
                ? L10n.string("search.browse.loading", fallback: "Searching for more results…")
                : L10n.string("search.browse.waiting-providers", fallback: "Results are ready; some providers are still searching…")
        }
        else if searchPaging.stopped { text = L10n.string("search.browse.stopped", fallback: "Search stopped; results retained") }
        else if keys.contains(where: { searchPaging.deferredPages[$0] != nil }) {
            text = L10n.string("search.browse.budget", fallback: "Scroll down to load more results")
        }
        else if !ready.isEmpty {
            text = failed || uncertain
                ? L10n.string("search.browse.partial", fallback: "Some providers need attention; other results can continue")
                : L10n.string("search.browse.continue", fallback: "More results are available")
        } else if uncertain { text = L10n.string("pagination.uncertain", fallback: "No new titles; the end of results is not confirmed") }
        else if failed { text = L10n.string("search.browse.failed", fallback: "Some providers failed; results retained") }
        else if restricted { text = L10n.string("search.browse.limited", fallback: "Further paging is not confirmed for this provider") }
        else if !cursors.isEmpty && cursors.allSatisfy({ $0.ended }) {
            text = L10n.string("search.browse.complete", fallback: "All results in this scope have loaded")
        } else { text = L10n.string("search.browse.pending", fallback: "No further page has been confirmed") }
        let details = keys.compactMap { key -> String? in
            guard let message = searchPaging.cursors[key]?.error else { return nil }
            return "\(sourceNames[key] ?? key): \(message)"
        }.joined(separator: "\n")
        return PosterNativeFooterKey(hasMore: !retry.isEmpty, isLoading: busy, isRefreshing: false,
            errorMessage: details.isEmpty ? nil : details, itemCount: resultCount, hasPendingUpdate: false,
            statusText: text,
            actionTitle: (failed || uncertain) && !retry.isEmpty ? L10n.string("common.retry", fallback: "Try Again") : nil,
            automaticLoading: !busy && !stopped && !ready.isEmpty,
            scrollDrivenLoading: true)
        }
}

@MainActor struct SearchScreenActions {
    let open: (VideoSummary) -> Void
    let selectSite: (String?) -> Void
    let loadMore: (Bool, Bool) async -> Bool
    let refresh: (Bool) async -> Void
    let cancel: () -> Void
    let scopeChanged: () -> Void
}

@MainActor struct SearchScreenSnapshot {
    let id: UUID
    let keyword: String
    let results: [VideoSummary]
    let selectedSiteKey: String?
    let sites: [SearchSiteOption]
    let memory: SearchBrowseMemory
    let footer: PosterNativeFooterKey
    let pagingRevision: Int
    let isLoading: Bool
    let error: String?
    let refreshTitle: String
    let completedSites: Int
    let totalSites: Int
    let failures: [SearchFailure]
    let termination: MultiSiteSearchTermination?
    var candidate: TMDBCandidate? = nil

    init(state: AppState) {
        id = state.searchBrowseSessionID; keyword = state.activeSearchKeyword
        results = state.searchResults; selectedSiteKey = state.selectedSearchSiteKey
        sites = state.searchSiteOptions; memory = state.searchBrowseMemory
        footer = state.searchPaginationFooter; pagingRevision = state.searchPaging.revision
        isLoading = state.searchPageIsLoading; error = state.searchPageError
        refreshTitle = state.searchRefreshTitle; completedSites = state.searchFirstPageCompletedSiteCount
        totalSites = state.searchTotalSiteCount; failures = state.searchFailures; termination = state.searchTermination
    }
    init(page: TMDBRelatedPage) {
        id = page.id; keyword = page.title; results = page.results
        selectedSiteKey = page.selectedSearchSiteKey; sites = Self.siteOptions(page.results, catalog: page.searchSites)
        memory = page.searchBrowseMemory; pagingRevision = page.searchPaging.revision
        isLoading = page.isLoading; completedSites = page.completedSites; totalSites = page.totalSites
        failures = page.failures; termination = page.termination; candidate = page.candidate
        footer = SearchPagingPresentation.footer(searchPaging: page.searchPaging, selectedSearchSiteKey: page.selectedSearchSiteKey,
            isSearching: page.isLoading, resultCount: page.results.count,
            sourceNames: Dictionary(uniqueKeysWithValues: page.searchSites.map { ($0.key, $0.name) }))
        error = page.error ?? footer.errorMessage
        let needsRetry = page.searchPaging.keys(selected: page.selectedSearchSiteKey).contains {
            page.searchPaging.cursors[$0]?.error != nil || page.searchPaging.cursors[$0]?.uncertain == true
        }
        refreshTitle = needsRetry ? L10n.string("browser.refresh.retry", fallback: "Retry Failed Requests") :
            (page.searchPaging.stopped ? L10n.string("browser.refresh.resume", fallback: "Continue Search") : L10n.string("common.refresh", fallback: "Refresh"))
    }
    static func siteOptions(_ results: [VideoSummary], catalog: [SiteConfiguration]) -> [SearchSiteOption] {
        let grouped = Dictionary(grouping: results, by: \.siteKey)
        var seen = Set<String>(), options: [SearchSiteOption] = []
        for site in catalog where grouped[site.key]?.isEmpty == false && seen.insert(site.key).inserted {
            options.append(.init(key: site.key, name: site.name, resultCount: grouped[site.key]?.count ?? 0))
        }
        for item in results where seen.insert(item.siteKey).inserted {
            options.append(.init(key: item.siteKey, name: item.siteName, resultCount: grouped[item.siteKey]?.count ?? 0))
        }
        return options
    }
}

/// Artwork is a presentation copy only. Source IDs, URLs used for playback,
/// source-picker entries and persisted match decisions keep their original owner.
enum SearchArtworkPresentation {
    static func summary(_ original: VideoSummary, candidate: TMDBCandidate?) -> VideoSummary {
        guard !original.isFolder, original.resolvedContentKind == .media, let candidate,
              let url = TMDBClient.imageURL(path: candidate.work.posterPath, size: "w500") else { return original }
        let input = TMDBMatchInput(detail: VideoDetail(summary: original,
            director: original.identityDirector, actors: original.identityActors))
        guard input.year != nil, input.type == candidate.reference.type,
              TMDBMatcher.assess(candidate, input: input).acceptsAutomatically else { return original }
        var display = original; display.posterURL = url
        return display
    }
}

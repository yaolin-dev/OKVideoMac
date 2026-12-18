import AppKit
import Foundation
import OKVideoCore
import SwiftUI

private enum DetailPageLayout {
    static let maximumContentWidth: CGFloat = 1600
    static let horizontalPadding: CGFloat = 28
    static let readingWidth: CGFloat = 620
    static let posterWidth: CGFloat = 192
    static let coordinateSpaceName = "browser-detail-scroll"
}

struct DetailLoadingView: View {
    let summary: VideoSummary

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                BrowserToolbarScrollMarker(
                    coordinateSpaceName: DetailPageLayout.coordinateSpaceName
                )
                DetailHeroHeader(summary: summary, availableWidth: min(viewport.size.width, DetailPageLayout.maximumContentWidth), description: {
                    DetailRequestStatusView()
                    .padding(.top, 12)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("detail.loading-status")
                }, actions: {
                    Color.clear.frame(height: 32).accessibilityHidden(true)
                })
                .frame(maxWidth: DetailPageLayout.maximumContentWidth)
                .frame(maxWidth: .infinity, alignment: .top)
              }
            }
            .browserToolbarScrollSurface(named: DetailPageLayout.coordinateSpaceName)
        }
        .background(AppSurfacePalette.background, ignoresSafeAreaEdges: [.horizontal, .bottom])
    }
}

struct DetailRequestStatusView: View {
    var streamsOnly = false
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.detailLoadState == .loading {
                HStack(spacing: 12) {
                    ProgressView().progressViewStyle(.circular).controlSize(.small).frame(width: 16, height: 16)
                    Text(streamsOnly
                        ? L10n.string("detail.streams.loading", fallback: "Loading streams…")
                        : L10n.string("detail.loading", fallback: "Loading details and streams…"))
                }
            } else if let message = state.detailLoadState.message {
                Text(message).textSelection(.enabled)
                if let details = state.detailFailureDetails {
                    ConfigurationDisclosureGroup("诊断详情") {
                        Text(details).font(.caption).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("复制诊断") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(details, forType: .string)
                        }
                    }.accessibilityIdentifier("detail.failure-diagnostics")
                }
                HStack {
                    Button(L10n.string("common.retry", fallback: "Retry")) {
                        Task { await state.refreshDetail() }
                    }
                    .disabled(state.isRefreshingDetail)
                    if state.detailSuggestedSearch != nil {
                        Button(L10n.string("detail.continue-search", fallback: "Continue Searching")) {
                            state.continueDetailSearch()
                        }
                    }
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: 620, alignment: .leading)
        .accessibilityIdentifier("detail.request-status")
    }
}

/// A secondary action beside the primary Play button.
struct DetailFavoriteButton: View {
    @EnvironmentObject private var state: AppState
    let detail: VideoDetail

    private var isFavorite: Bool {
        state.isFavorite(detail)
    }

    private var title: String {
        isFavorite
            ? L10n.string("detail.unfavorite", fallback: "Remove from Favorites")
            : L10n.string("detail.favorite", fallback: "Add to Favorites")
    }

    var body: some View {
        Button {
            let desired = !isFavorite
            Task { await state.setFavorite(detail, isFavorite: desired) }
        } label: {
            Label(title, systemImage: isFavorite ? "star.fill" : "star")
        }
        .disabled(!state.canChangeFavorite(detail))
        .help(title)
        .accessibilityLabel(title)
        if state.pendingFavoriteRepairID != nil {
            Button(L10n.string("favorites.repair.link", fallback: "Associate with Saved Favorite")) { state.confirmFavoriteRepair(detail) }
            Button(L10n.string(.commonCancel)) { state.cancelFavoriteRepair() }
        }
    }
}

/// Stable native refresh control with shared toolbar hover feedback.
struct DetailRefreshButton: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let isLoading: Bool
    var title: String = L10n.string("common.refresh", fallback: "Refresh")
    let action: () -> Void

    func makeNSView(context: Context) -> DetailRefreshControl {
        let view = DetailRefreshControl()
        view.update(isLoading: isLoading, title: title, enabled: isEnabled, action: action)
        return view
    }

    func updateNSView(_ view: DetailRefreshControl, context: Context) {
        view.update(isLoading: isLoading, title: title, enabled: isEnabled, action: action)
    }
}

/// Keep a single toolbar view across state changes. Replacing a SwiftUI
/// toolbar's root Button with ProgressView can leave its AppKit item stale.
final class DetailRefreshControl: NSView {
    let refreshButton = BrowserToolbarHoverButton()
    let progressIndicator = NSProgressIndicator()
    private var onRefresh: () -> Void = {}

    init() {
        let size = PrimaryToolbarMetrics.iconControlSize
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        refreshButton.title = ""
        refreshButton.bezelStyle = .texturedRounded
        refreshButton.isBordered = false
        refreshButton.imagePosition = .imageOnly
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        refreshButton.toolTip = L10n.string("common.refresh", fallback: "Refresh")
        refreshButton.setAccessibilityLabel(refreshButton.toolTip)
        refreshButton.setAccessibilityIdentifier("detail.refresh")
        refreshButton.target = self
        refreshButton.action = #selector(refresh)
        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isIndeterminate = true
        progressIndicator.isDisplayedWhenStopped = false
        progressIndicator.setAccessibilityLabel(L10n.string("browser.refresh.loading", fallback: "Loading…"))
        for child in [refreshButton, progressIndicator] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
            NSLayoutConstraint.activate([
                child.centerXAnchor.constraint(equalTo: centerXAnchor),
                child.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
        NSLayoutConstraint.activate([
            refreshButton.widthAnchor.constraint(equalToConstant: size),
            refreshButton.heightAnchor.constraint(equalToConstant: size)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: PrimaryToolbarMetrics.iconControlSize, height: PrimaryToolbarMetrics.iconControlSize)
    }

    func update(isLoading: Bool, title: String = L10n.string("common.refresh", fallback: "Refresh"), enabled: Bool = true, action: @escaping () -> Void) {
        onRefresh = action
        refreshButton.toolTip = title
        refreshButton.setAccessibilityLabel(title)
        refreshButton.isHidden = isLoading
        refreshButton.isEnabled = enabled && !isLoading
        progressIndicator.isHidden = !isLoading
        if isLoading { progressIndicator.startAnimation(nil) }
        else { progressIndicator.stopAnimation(nil) }
    }

    @objc private func refresh() { onRefresh() }
}

struct DetailView: View {
    @StateObject private var sourceIdentities = TMDBSourceIdentityCache()
    @EnvironmentObject private var state: AppState
    let detail: VideoDetail
    @AppStorage("detail.lastPlaySourceName") private var lastPlaySourceName = ""
    @State private var selectedSourceIndex = 0
    @State private var episodeSearchKeyword = ""
    @State private var episodeSortOrder: EpisodeSortOrder = .episodeAscending
    @State private var selectedRangeID: String?
    @State private var preparedPresentations: [EpisodePresentation] = []
    @State private var preparedRangeOptions: [EpisodeRangeOption] = []
    @State private var isPreparingEpisodes = false
    @State private var preparedSource: PlaySource?
    @State private var showsPlaybackStatus = false
    @State private var showsAllActors = false
    @State private var showsFullSynopsis = false
    @ObservedObject private var tmdbRuntime: TMDBNetworkRuntime
    @AppStorage(TMDBMatchingPreferences.key) private var relaxedMatching = false
    @StateObject private var tmdb: TMDBDetailModel
    @State private var showsMatchSheet = false
    @State private var selectedTMDBEpisodes: [String: String] = [:]
    @State private var synopsis: TMDBSynopsis?
    @State private var didChooseInitialEpisode = false
    @State private var lastTMDBPlayTime: TimeInterval = -.infinity
    private let injectedMetadata: Bool

    init(detail: VideoDetail, metadata: TMDBDetailModel? = nil, runtime: TMDBNetworkRuntime? = nil) {
        self.detail = detail
        tmdbRuntime = runtime ?? .shared
        injectedMetadata = metadata != nil
        _tmdb = StateObject(wrappedValue: metadata ?? TMDBDetailModel())
    }

    private var usesTMDBLayout: Bool { tmdbRuntime.preference != .original && tmdb.usesUnifiedLayout }

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                BrowserToolbarScrollMarker(
                    coordinateSpaceName: DetailPageLayout.coordinateSpaceName
                )
                VStack(alignment: .leading, spacing: 0) {
                    if usesTMDBLayout {
                        TMDBHeroView(metadata: tmdb, detail: detail, information: currentEpisodeInformation,
                            width: viewport.size.width, viewportHeight: viewport.size.height,
                            onSynopsis: { synopsis = $0 }) { tmdbActions }
                    } else {
                        detailHero(availableWidth: min(viewport.size.width, DetailPageLayout.maximumContentWidth))
                    }

                    if !usesTMDBLayout, !detail.playSources.isEmpty, state.detailLoadState.message != nil {
                        DetailRequestStatusView(streamsOnly: usesTMDBLayout).padding(.horizontal, 28).padding(.vertical, 12)
                    }
                    if !usesTMDBLayout && !detailFacts.isEmpty {
                        Divider().padding(.horizontal, DetailPageLayout.horizontalPadding)
                        detailFactStrip(availableWidth: min(viewport.size.width, DetailPageLayout.maximumContentWidth))
                    }

                    if !usesTMDBLayout { Divider().padding(.horizontal, DetailPageLayout.horizontalPadding) }

                    if usesTMDBLayout {
                        tmdbPlaybackBrowser(width: viewport.size.width)
                    } else if detail.playSources.isEmpty, state.detailLoadState == .loading || state.detailLoadState.message != nil {
                        DetailRequestStatusView().padding(.horizontal, 28).frame(minHeight: 160)
                    } else if detail.playSources.isEmpty {
                        EmptyStateView(
                            systemImage: "play.slash",
                            title: L10n.string("detail.no-streams.title", fallback: "No Streams"),
                            message: L10n.string("detail.no-streams.message", fallback: "This provider did not return any playable episodes.")
                        )
                        .frame(minHeight: 260)
                    } else {
                        playbackBrowser
                    }
                    if usesTMDBLayout {
                        TMDBCastView(metadata: tmdb, source: detail.summary)
                        DetailResourceFooter(originalName: primaryEpisode?.name, reservesSpace: true)
                    }
                }
                .frame(maxWidth: !usesTMDBLayout ? DetailPageLayout.maximumContentWidth : .infinity)
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.bottom, 30)
              }
            }
            .browserToolbarScrollSurface(named: DetailPageLayout.coordinateSpaceName)
        }
        .background(AppSurfacePalette.background, ignoresSafeAreaEdges: [.horizontal, .bottom])
        .background(TMDBSynopsisPresenter(synopsis: $synopsis))
        .onReceive(NotificationCenter.default.publisher(for: .tmdbSessionWillChange, object: tmdbRuntime)) { _ in
            if tmdbRuntime.preference == .original { tmdb.setPresentationEnabled(false, detail: detail) }
            else { tmdb.suspendNetworkRequests() }
        }
        .onChange(of: relaxedMatching) { enabled in
            tmdb.setMatchPolicy(enabled ? .relaxed : .strict, detail: detail)
        }
        .onChange(of: tmdbRuntime.preference) { preference in
            if preference == .original { tmdb.setPresentationEnabled(false, detail: detail) }
            else if tmdbRuntime.decisionForEntry().usesTMDB { tmdb.setPresentationEnabled(true, detail: detail) }
        }
        .task(id: "\(tmdb.selection?.id ?? ""):\(selectedSourceIndex):\(state.detailRevision):\(tmdb.binding?.seasons.description ?? "")") {
            await tmdb.loadSeason(source: selectedSource, category: detail.summary.categoryName)
        }
        .task(id: tmdb.selection?.id) { await tmdb.loadImageConfiguration() }
        .task(id: "\(tmdb.episodeMappingInputRevision):\(state.detailRevision):\(selectedSourceIndex)") {
            await tmdb.prepareEpisodeMapping(source: selectedSource, category: detail.summary.categoryName)
        }

        .sheet(isPresented: $showsMatchSheet) {
            TMDBMatchSheet(metadata: tmdb, originalTitle: detail.summary.title)
        }
        .onAppear {
            tmdb.setMatchPolicy(relaxedMatching ? .relaxed : .strict, detail: detail)
            if tmdbRuntime.preference == .original {
                tmdb.setPresentationEnabled(false, detail: detail)
            } else if !injectedMetadata && !tmdb.hasStartedEntry {
                tmdb.beginEntry(repository: state.tmdbRepository, key: state.tmdbSourceKey(for: detail), summary: detail.summary,
                    availability: tmdbRuntime.availability, enabled: tmdbRuntime.decisionForEntry().usesTMDB,
                    policy: TMDBMatchingPreferences.policy())
                tmdb.receive(detail: detail, key: state.tmdbSourceKey(for: detail))
            }
            performInitialSelection()
            // Report after SwiftUI has mounted the real detail tree and the
            // main run loop gets its next display opportunity.
            DispatchQueue.main.async {
                state.recordDetailFirstRender(detail)
            }
        }
        .task(id: "\(state.detailRevision):\(selectedSource?.id ?? ""):\(usesTMDBLayout ? tmdb.season?.seasonNumber ?? -1 : -1)") {
            await prepareSelectedSourceEpisodes()
        }
        .onChange(of: state.detailRevision) { _ in
            DispatchQueue.main.async { state.recordDetailFirstRender(detail) }
            if let index = detail.playSources.firstIndex(where: { $0.name == lastPlaySourceName }) {
                if selectedSourceIndex != index { selectedSourceIndex = index }
            } else { performInitialSelection() }
        }
        .onChange(of: selectedSourceIndex) { newValue in
            guard detail.playSources.indices.contains(newValue) else { return }
            lastPlaySourceName = detail.playSources[newValue].name
            episodeSearchKeyword = ""
            episodeSortOrder = .episodeAscending
            selectedRangeID = nil
            preparedPresentations = []
            preparedRangeOptions = []
            preparedSource = nil
            isPreparingEpisodes = true
        }
    }

    private func detailHero(availableWidth: CGFloat) -> some View {
        DetailHeroHeader(summary: detail.summary, availableWidth: availableWidth, description: {
            detailDescription
        }, actions: { detailActions(immersive: false) })
    }


    private func detailActions(immersive: Bool) -> some View {
            HStack(spacing: 10) {
                Button(action: playPrimaryEpisode) {
                    Label(L10n.string("common.play", fallback: "Play"), systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(immersive ? Color.white : Color.accentColor)
                .foregroundColor(immersive ? .black : .white)
                .controlSize(.large)
                .disabled(primaryEpisode == nil)
                .help(
                    primaryEpisode == nil
                        ? L10n.string("detail.no-playable-episode", fallback: "No playable episodes")
                        : L10n.string("detail.presentation.play-selection", fallback: "Play the selected episode")
                )
                DetailFavoriteButton(detail: detail)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                detailMoreMenu
            }
            .accessibilityIdentifier("detail.primary-actions")
    }

    private var detailMoreItems: [TMDBDetailMenuItem] {
        var items = [TMDBDetailMenuItem]()
        if state.pendingFavoriteRepairID != nil {
            items.append(.action(L10n.string("favorites.repair.link", fallback: "Associate with Saved Favorite")) { state.confirmFavoriteRepair(detail) })
            items.append(.action(L10n.string(.commonCancel)) { state.cancelFavoriteRepair() })
            items.append(.separator)
        }
        let eligible = tmdbRuntime.presentationDecision.usesTMDB
        if tmdbRuntime.preference == .original {
            items.append(.action(L10n.string("detail.presentation.enable-automatic", fallback: "Enable Automatic Selection")) {
                tmdbRuntime.setPreference(.automatic)
            })
        }
        if !eligible {
            items.append(.status(TMDBPresentationStatus.title(tmdbRuntime.presentationDecision)))
        } else {
            if !usesTMDBLayout {
                items.append(.action(L10n.string("detail.presentation.use-tmdb-here", fallback: "Use TMDB on This Page")) {
                    guard tmdbRuntime.decisionForEntry().usesTMDB else { return }
                    tmdb.setPresentationEnabled(true, detail: detail)
                })
            }
            if tmdb.binding?.isRelaxed == true {
                items.append(.status(L10n.string("tmdb.match.relaxed.status", fallback: "Matched using the unique title")))
            }
            items.append(.action(tmdb.needsMatchConfirmation ? L10n.string("tmdb.match.confirm", fallback: "Review TMDB Match…") : L10n.string("tmdb.match.title", fallback: "Match Movie or Series"),
                enabled: state.tmdbRepository != nil || injectedMetadata) {
                    guard tmdbRuntime.decisionForEntry().usesTMDB else { return }
                    if tmdb.networkRequestsSuspended { tmdb.setPresentationEnabled(true, detail: detail) }
                    showsMatchSheet = true
                })
            if usesTMDBLayout {
                items.append(.action(L10n.string("detail.presentation.refresh", fallback: "Refresh TMDB Information")) {
                    guard tmdbRuntime.decisionForEntry().usesTMDB else { return }
                    tmdb.setPresentationEnabled(true, detail: detail)
                })
            }
        }
        if tmdbRuntime.credentialKind != nil && tmdbRuntime.enabled {
            items.append(.action(L10n.string("tmdb.direct.check", fallback: "Check API & Images"), enabled: !tmdbRuntime.busy && !tmdbRuntime.isChangingNetwork) {
                Task { await tmdbRuntime.checkConnections() }
            })
        }
        if usesTMDBLayout {
            items.append(.action(L10n.string("tmdb.original", fallback: "Use Original Details")) {
                tmdb.setPresentationEnabled(false, detail: detail)
                Task { await tmdb.useOriginal() }
            })
        }
        items.append(.action(L10n.string("detail.presentation.settings", fallback: "TMDB Settings…")) {
            state.selectedSettingsPane = .details; state.selectSection(.settings)
        })
        return items
    }

    @ViewBuilder private var detailMoreActions: some View {
        ForEach(Array(detailMoreItems.enumerated()), id: \.offset) { _, item in
            switch item {
            case let .action(title, enabled, action): Button(title, action: action).disabled(!enabled)
            case let .status(title): Text(title)
            case .separator: Divider()
            }
        }
    }
    private var detailMoreMenu: some View {
        Menu { detailMoreActions } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityIdentifier("tmdb.match-menu")
    }

    private var currentEpisodeInformation: TMDBEpisodeInformation {
        .make(detail: detail, work: tmdb.selection?.work, season: tmdb.season, source: selectedSource, episode: primaryEpisode,
              mapping: .prepared(primaryEpisode.flatMap { item in selectedSource?.episodes.firstIndex(where: { $0.id == item.id }) }.flatMap { tmdb.episodeMapping(source: selectedSource, category: detail.summary.categoryName)[$0] }))
    }

    private func showWorkSynopsis() {
        let work = tmdb.selection?.work
        let overview = work?.chineseOverview ?? detail.synopsis ?? work?.overview ?? ""
        let facts = [detail.summary.year, detail.summary.categoryName].compactMap { $0 }.joined(separator: " · ")
        synopsis = TMDBSynopsis(title: work?.displayTitle ?? detail.summary.title, facts: facts, overview: overview)
    }

    private var tmdbActions: some View {
        VStack(spacing: 6) {
            tmdbPlayButton
            tmdbSecondaryActions
        }.accessibilityIdentifier("detail.primary-actions")
    }

    private var tmdbPlayButton: some View {
        TMDBNativeActionButton(title: L10n.string("common.play", fallback: "Play"),
            identifier: "tmdb.play-selected", prominent: true, action: playPrimaryEpisode)
            .frame(maxWidth: .infinity).frame(height: 44)
            .disabled(primaryEpisode == nil)
    }

    private var tmdbSecondaryActions: some View {
        HStack(spacing: 8) {
            TMDBNativeActionButton(title: state.isFavorite(detail) ? L10n.string("tmdb.favorite.saved", fallback: "Saved") : L10n.string("tmdb.favorite", fallback: "Favorite"),
                symbol: state.isFavorite(detail) ? "star.fill" : "star", identifier: "tmdb.favorite") {
                    Task { await state.setFavorite(detail, isFavorite: !state.isFavorite(detail)) }
                }
                .frame(maxWidth: .infinity).frame(height: 42).disabled(!state.canChangeFavorite(detail))
            TMDBNativeActionButton(title: L10n.string("tmdb.details", fallback: "Details"),
                symbol: "info.circle", identifier: "tmdb.work-synopsis", action: showWorkSynopsis)
                .frame(maxWidth: .infinity).frame(height: 42)
            TMDBNativeActionButton(title: tmdb.needsMatchConfirmation ? L10n.string("tmdb.match.pending", fallback: "Review") : L10n.string("tmdb.actions.more", fallback: "More"),
                symbol: tmdb.needsMatchConfirmation ? "questionmark.circle" : "ellipsis", identifier: "tmdb.match-menu",
                help: tmdb.needsMatchConfirmation ? tmdb.matchConfirmationMessage : nil,
                menuItems: detailMoreItems)
                .frame(maxWidth: .infinity).frame(height: 42)
        }.frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder private var tmdbSourceControls: some View {
        Picker(L10n.string("detail.streams", fallback: "Streams"), selection: $selectedSourceIndex) {
            ForEach(detail.playSources.indices, id: \.self) { index in Text(detail.playSources[index].name).tag(index) }
        }.labelsHidden().frame(width: 170).accessibilityIdentifier("tmdb.source-picker")
        // Metadata can identify a TV series after the source controls appear.
        // Its reserved slot must not move the existing source/search controls.
        Color.clear.frame(width: 180, height: 32).overlay(alignment: .leading) {
            if tmdb.selection?.reference.type == .tv { tmdbSeasonPicker.labelsHidden().frame(width: 180) }
        }
    }
    private var tmdbSearchControls: some View {
        HStack(spacing: 8) {
            TextField(L10n.string("tmdb.episode.search", fallback: "Search this stream’s episodes"), text: $episodeSearchKeyword)
                .textFieldStyle(.roundedBorder).frame(minWidth: 140, idealWidth: 190, maxWidth: 220)
                .accessibilityIdentifier("tmdb.episode.search")
            Menu {
                Picker(L10n.string("common.sort", fallback: "Sort"), selection: $episodeSortOrder) {
                    ForEach(EpisodeSortOrder.allCases) { option in Text(option.title).tag(option) }
                }
            } label: { Image(systemName: "arrow.up.arrow.down") }
                .menuStyle(.borderlessButton).fixedSize().disabled(!canSortEpisodes)
        }
    }

    private func tmdbPlaybackBrowser(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Every phase uses the same shell, including no streams and errors.
            // Changing document height can clamp an NSClipView near its bottom.
            Color.clear.frame(height: width < 650 ? 72 : 32).overlay(alignment: .topLeading) {
                if !detail.playSources.isEmpty { tmdbPlaybackControls(width: width) }
                else if state.detailLoadState == .loading { DetailRequestStatusView(streamsOnly: true) }
            }
            HStack(spacing: 8) {
                Color.clear.frame(height: 32).overlay(alignment: .leading) {
                    if !detail.playSources.isEmpty, rangeOptions.count > 1 {
                        EpisodeRangePicker(options: rangeOptions, selectedID: $selectedRangeID).frame(height: 32)
                    }
                }
                Color.clear.frame(width: 32, height: 32).overlay {
                    if !detail.playSources.isEmpty, hasTMDBPlaybackStatus {
                        Button { showsPlaybackStatus = true } label: { Image(systemName: "exclamationmark.circle") }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tmdbPlaybackStatusText)
                            .help(tmdbPlaybackStatusText)
                            .popover(isPresented: $showsPlaybackStatus) { tmdbPlaybackStatus.padding(16).frame(width: 340) }
                    }
                }
            }.padding(.top, 8)
            Color.clear.frame(height: TMDBEpisodeLayout.shelfHeight).overlay(alignment: .topLeading) {
                tmdbEpisodeContent
            }.padding(.top, 18).padding(.bottom, 18)
        }
        .padding(.horizontal, 28).padding(.top, 7)
    }

    private var hasTMDBPlaybackStatus: Bool {
        state.detailLoadState.message != nil || tmdb.seasonError != nil || tmdb.actionError != nil
    }
    private var tmdbPlaybackStatusText: String {
        [state.detailLoadState.message, tmdb.seasonError, tmdb.actionError].compactMap { $0 }.joined(separator: "\n")
    }
    private var tmdbPlaybackStatus: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if state.detailLoadState.message != nil { DetailRequestStatusView(streamsOnly: true) }
                if let error = tmdb.seasonError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button(L10n.string("common.retry", fallback: "Retry")) {
                        Task { await tmdb.loadSeason(source: selectedSource, category: detail.summary.categoryName) }
                    }
                }
                if let error = tmdb.actionError { Text(error).font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 200)
    }

    private func tmdbPlaybackControls(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if width < 650 {
                HStack(spacing: 8) { tmdbSourceControls; Spacer(minLength: 0) }.frame(minHeight: 32)
                HStack(spacing: 8) { tmdbSearchControls; Spacer(minLength: 0) }.frame(minHeight: 32)
            } else {
                HStack(spacing: 8) { tmdbSourceControls; Spacer(minLength: 0); tmdbSearchControls }.frame(minHeight: 32)
            }

        }
    }

    @ViewBuilder private var tmdbEpisodeContent: some View {
        if detail.playSources.isEmpty {
            if state.detailLoadState == .loading { TMDBEpisodeSkeleton() }
            else {
                ScrollView {
                    if state.detailLoadState.message != nil { DetailRequestStatusView(streamsOnly: true) }
                    else {
                        EmptyStateView(systemImage: "play.slash",
                            title: L10n.string("detail.no-streams.title", fallback: "No Streams"),
                            message: L10n.string("detail.no-streams.message", fallback: "This provider did not return any playable episodes."))
                    }
                }.frame(height: TMDBEpisodeLayout.shelfHeight)
            }
        } else if preparedSource != selectedSource || isPreparingEpisodes {
            // The provider can publish its source before the preparation task
            // starts. That frame is loading, not a completed empty search.
            TMDBEpisodeSkeleton()
        } else if filteredPresentations.isEmpty {
            ScrollView {
                EmptyStateView(systemImage: "magnifyingglass",
                    title: L10n.string("detail.no-matching-episodes.title", fallback: "No Matching Episodes"),
                    message: L10n.string("detail.no-matching-episodes.message", fallback: "Try another search term or episode range."))
            }.frame(height: TMDBEpisodeLayout.shelfHeight)
        } else {
            TMDBEpisodeCards(metadata: tmdb, episodes: filteredPresentations, sourceIdentity: selectedSource.map { sourceIdentities.identity($0) } ?? "", sourceEpisodes: selectedSource?.episodes ?? [], sourceName: selectedSource?.name ?? "", sourceReferenceIdentity: selectedSource?.referenceIdentity, category: detail.summary.categoryName,
                selectedID: primaryEpisode?.id, fallbackURL: detail.summary.posterURL,
                onSelect: { selectedTMDBEpisodeID = $0.episode.id }, onPlay: playSelectedEpisode)
        }
    }

    private var detailDescription: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let synopsis = detail.synopsis?.trimmedNonEmpty {
                DetailSummaryText(title: L10n.string("detail.synopsis-title", fallback: "Synopsis"), text: synopsis, lines: 3,
                    isExpanded: $showsFullSynopsis)
                    .accessibilityIdentifier("detail.synopsis")
            }
            if let actors = displayActors {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("detail.cast", fallback: "Cast"))
                        .font(.callout.weight(.semibold))
                    DetailSummaryText(title: L10n.string("detail.cast", fallback: "Cast"), text: actors, lines: 1,
                        isExpanded: $showsAllActors)
                }
            }

        }
        .frame(maxWidth: DetailPageLayout.readingWidth, alignment: .leading)
    }

    private func detailFactStrip(availableWidth: CGFloat) -> some View {
        let facts = detailFacts
        let cellWidth = max(154, (availableWidth - 2 * DetailPageLayout.horizontalPadding) / CGFloat(max(1, facts.count)))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(facts.enumerated()), id: \.element.id) { index, fact in
                    DetailFactCell(fact: fact)
                        .frame(width: cellWidth)
                        .overlay(alignment: .trailing) {
                            if index < facts.count - 1 {
                                Color(nsColor: .separatorColor).frame(width: 1, height: 54)
                            }
                        }
                }
            }
            .padding(.vertical, 16)
            .padding(.horizontal, DetailPageLayout.horizontalPadding)
        }
    }

    private var displayActors: String? {
        SpiderDisplayTextNormalizer.people(detail.actors)
    }

    private var playbackBrowser: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.string("detail.streams", fallback: "Streams"))
                        .font(.title3.weight(.semibold))
                    Text(L10n.string("detail.stream-count", fallback: "%d streams", detail.playSources.count))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    if usesTMDBLayout, tmdb.selection?.reference.type == .tv { tmdbSeasonPicker }
                }
                if let error = tmdb.actionError { Text(error).font(.caption).foregroundStyle(.secondary) }

                ScrollViewReader { sourceProxy in
                    ScrollView(.horizontal, showsIndicators: true) {
                        HStack(spacing: 8) {
                            ForEach(detail.playSources.indices, id: \.self) { index in
                                Button {
                                    selectedSourceIndex = index
                                } label: {
                                    HStack(spacing: 6) {
                                        if selectedSourceIndex == index {
                                            Image(systemName: "checkmark")
                                        }
                                        Text(detail.playSources[index].name)
                                        Text("\(detail.playSources[index].episodes.count)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundColor(
                                                selectedSourceIndex == index
                                                    ? .white.opacity(0.8)
                                                    : .secondary
                                            )
                                    }
                                }
                                .buttonStyle(
                                    DetailSourceButtonStyle(
                                        isSelected: selectedSourceIndex == index
                                    )
                                )
                                .accessibilityIdentifier("detail.source.\(index)")
                                .id(index)
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 8)
                    }
                    .onAppear {
                        sourceProxy.scrollTo(selectedSourceIndex, anchor: .center)
                    }
                    .onChange(of: selectedSourceIndex) { selectedIndex in
                        sourceProxy.scrollTo(selectedIndex, anchor: .center)
                    }
                }

                episodeControls

                if rangeOptions.count > 1 {
                    EpisodeRangePicker(
                        options: rangeOptions,
                        selectedID: $selectedRangeID
                    )
                }
            }
            .padding(.horizontal, DetailPageLayout.horizontalPadding)
            .padding(.top, 22)
            .padding(.bottom, 16)

            Divider()
                .padding(.horizontal, DetailPageLayout.horizontalPadding)

            episodeContent
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var tmdbSeasonPicker: some View {
        if let source = selectedSource {
            Picker(L10n.string("tmdb.season", fallback: "Season"), selection: Binding(
                get: { tmdb.binding?.seasons[sourceIdentities.identity(source)] ?? -1 },
                set: { number in Task { await tmdb.selectSeason(number < 0 ? nil : number, source: source) } }
            )) {
                Text(tmdb.season.map { L10n.string("tmdb.season.auto-number", fallback: "Automatic · Season %d", $0.seasonNumber) }
                    ?? L10n.string("tmdb.season.auto", fallback: "Choose Season…")).tag(-1)
                ForEach(tmdb.selection?.work.seasons ?? [], id: \.seasonNumber) { season in
                    Text(season.seasonNumber == 0 ? L10n.string("tmdb.specials", fallback: "Specials")
                        : L10n.string("tmdb.season.number", fallback: "Season %d", season.seasonNumber)).tag(season.seasonNumber)
                }
            }.frame(maxWidth: 240)
            .accessibilityIdentifier("tmdb.season-picker")
        }
    }

    @ViewBuilder
    private var episodeControls: some View {
        if let source = selectedSource, source.episodes.count > 1 {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField(L10n.string("detail.episode-search", fallback: "Search episodes or original names"), text: $episodeSearchKeyword)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: 360, minHeight: 30)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.secondary.opacity(0.18))
                }

                Spacer(minLength: 8)

                Picker(L10n.string("common.sort", fallback: "Sort"), selection: $episodeSortOrder) {
                    ForEach(EpisodeSortOrder.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 126)
                .disabled(!canSortEpisodes)
                .help(
                    canSortEpisodes
                        ? L10n.string("detail.sort.available", fallback: "Sort using reliably detected episode numbers")
                        : L10n.string("detail.sort.unavailable", fallback: "This stream does not contain enough reliable episode numbers")
                )
            }
        }
    }

    @ViewBuilder
    private var episodeContent: some View {
        let visible = filteredPresentations
        let regular = visible.filter { $0.episodeNumber != nil }
        let other = visible.filter { $0.episodeNumber == nil }
        if isPreparingEpisodes {
            VStack(spacing: 10) {
                ProgressView().progressViewStyle(.circular).controlSize(.small)
                Text(L10n.string("detail.organizing-episodes", fallback: "Organizing %d episodes…", selectedSource?.episodes.count ?? 0))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
        } else if visible.isEmpty {
            EmptyStateView(
                systemImage: "magnifyingglass",
                title: L10n.string("detail.no-matching-episodes.title", fallback: "No Matching Episodes"),
                message: L10n.string("detail.no-matching-episodes.message", fallback: "Try another search term or episode range.")
            )
        } else {
            VStack(alignment: .leading, spacing: 18) {
                if !regular.isEmpty {
                    EpisodeSection(
                        title: L10n.string("detail.episodes", fallback: "Episodes"),
                        episodes: regular,
                        onPlay: playSelectedEpisode
                    )
                }

                if !other.isEmpty {
                    EpisodeSection(
                        title: isSingleEpisode
                            ? L10n.string("common.play", fallback: "Play")
                            : regular.isEmpty
                                ? L10n.string("detail.playable-resources", fallback: "Playable Resources")
                                : L10n.string("detail.other-resources", fallback: "Other Resources"),
                        episodes: other,
                        onPlay: playSelectedEpisode
                    )
                }
            }
            .padding(.horizontal, DetailPageLayout.horizontalPadding)
            .padding(.top, 18)
            .padding(.bottom, 24)
        }
    }

    private var detailFacts: [DetailFact] {
        var facts = [
            DetailFact(
                title: L10n.string("detail.provider", fallback: "Provider"),
                value: detail.summary.siteName,
                systemImage: "network"
            )
        ]
        if let area = detail.area?.trimmedNonEmpty {
            facts.append(DetailFact(title: L10n.string("detail.area", fallback: "Region"),
                value: area, systemImage: "globe"))
        }
        if let director = SpiderDisplayTextNormalizer.people(detail.director) {
            facts.append(DetailFact(title: L10n.string("detail.director", fallback: "Director"),
                value: director, systemImage: "person"))
        }
        if let year = detail.summary.year?.trimmedNonEmpty {
            facts.append(
                DetailFact(title: L10n.string("detail.year", fallback: "Year"), value: year, systemImage: "calendar")
            )
        }
        if let category = detail.summary.categoryName?.trimmedNonEmpty {
            facts.append(
                DetailFact(title: L10n.string("detail.genre", fallback: "Genre"), value: category, systemImage: "tag")
            )
        }
        if let remarks = VideoCardMetadata.secondaryText(
            from: detail.summary.remarks
        ) {
            facts.append(
                DetailFact(
                    title: L10n.string("common.status", fallback: "Status"),
                    value: remarks,
                    systemImage: "text.badge.checkmark"
                )
            )
        }
        facts.append(
            DetailFact(
                title: L10n.string("detail.streams", fallback: "Streams"),
                value: "\(detail.playSources.count)",
                systemImage: "point.3.connected.trianglepath.dotted"
            )
        )
        return facts
    }

    private var selectedSource: PlaySource? {
        guard detail.playSources.indices.contains(selectedSourceIndex) else {
            return detail.playSources.first
        }
        return detail.playSources[selectedSourceIndex]
    }

    private var isSingleEpisode: Bool {
        selectedSource?.episodes.count == 1
    }

    private var allPresentations: [EpisodePresentation] {
        EpisodeListPresentation.filterAndSort(
            preparedPresentations,
            query: episodeSearchKeyword,
            sortOrder: episodeSortOrder
        )
    }

    private var filteredPresentations: [EpisodePresentation] {
        guard let selectedRangeID,
              let option = rangeOptions.first(where: { $0.id == selectedRangeID }) else {
            return allPresentations
        }
        return allPresentations.filter {
            $0.episodeNumber == nil || option.episodeIDs.contains($0.id)
        }
    }

    private var rangeOptions: [EpisodeRangeOption] {
        preparedRangeOptions
    }

    private var canSortEpisodes: Bool {
        allPresentations.lazy.filter { $0.episodeNumber != nil }.prefix(2).count == 2
    }

    private var selectedTMDBEpisodeID: String? {
        get { selectedSource.flatMap { selectedTMDBEpisodes[sourceIdentities.identity($0)] } }
        nonmutating set { if let source = selectedSource { selectedTMDBEpisodes[sourceIdentities.identity(source)] = newValue } }
    }

    private var primaryEpisode: PlayEpisode? {
        guard let source = selectedSource else { return nil }
        // Read once, before scanning. The source identity normalizes every URL;
        // evaluating it inside first(where:) previously made this quadratic.
        guard let selectedID = selectedTMDBEpisodeID else { return source.episodes.first }
        return source.episodes.first(where: { $0.id == selectedID }) ?? source.episodes.first
    }

    private func performInitialSelection() {
        guard !detail.playSources.isEmpty else { return }
        if usesTMDBLayout, !didChooseInitialEpisode {
            didChooseInitialEpisode = true
            for record in state.history where record.configurationID == state.activeConfigurationRecord?.id {
                if let match = AppState.historyPlaybackSelection(in: detail, record: record),
                   let index = detail.playSources.firstIndex(where: { $0.id == match.source.id }) {
                    selectedSourceIndex = index
                    selectedTMDBEpisodes[sourceIdentities.identity(match.source)] = match.episode.id
                    return
                }
            }
        }
        if let index = detail.playSources.firstIndex(where: {
            $0.name == lastPlaySourceName
        }) {
            selectedSourceIndex = index
        } else {
            selectedSourceIndex = 0
        }
    }

    @MainActor
    private func prepareSelectedSourceEpisodes() async {
        guard let source = selectedSource else {
            preparedPresentations = []
            preparedRangeOptions = []
            preparedSource = nil
            isPreparingEpisodes = false
            return
        }
        let sourceID = source.id
        // Late season metadata enriches an already mounted shelf. Replacing it
        // with a skeleton resets horizontal scrolling and shifts the page.
        isPreparingEpisodes = preparedPresentations.isEmpty
        let snapshot = await EpisodePresentationRepository.shared.snapshot(
            videoID: detail.summary.id,
            source: source,
            categoryName: detail.summary.categoryName,
            displaySeason: usesTMDBLayout ? tmdb.season?.seasonNumber : nil
        )
        guard !Task.isCancelled, selectedSource?.id == sourceID else { return }
        preparedPresentations = snapshot.values
        preparedRangeOptions = snapshot.rangeOptions
        preparedSource = source
        if let rangeID = selectedRangeID,
           !snapshot.rangeOptions.contains(where: { $0.id == rangeID }) {
            selectedRangeID = nil
        }
        if selectedRangeID == nil,
           EpisodeInitialRangePolicy.shouldSelectRecentRange(
               episodeCount: snapshot.values.count,
               rangeCount: snapshot.rangeOptions.count
           ) {
            selectedRangeID = snapshot.rangeOptions.last?.id
        }
        isPreparingEpisodes = false
    }

    private func playSelectedEpisode(_ presentation: EpisodePresentation) {
        guard let source = selectedSource else { return }
        selectedTMDBEpisodeID = presentation.episode.id
        play(source: source, episode: presentation.episode)
    }

    private func playPrimaryEpisode() {
        guard let source = selectedSource,
              let episode = primaryEpisode else { return }
        play(source: source, episode: episode)
    }

    private func play(source: PlaySource, episode: PlayEpisode) {
        if usesTMDBLayout {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastTMDBPlayTime > 0.55 else { return }
            lastTMDBPlayTime = now
        }
        Task {
            await state.startPlayback(
                detail: detail,
                source: source,
                episode: episode
            )
        }
    }
}

private struct DetailPosterView: View {
    let summary: VideoSummary

    var body: some View {
        VideoPosterView(item: summary)
            .compositingGroup()
            .shadow(color: .black.opacity(0.10), radius: 3, y: 2)
            .shadow(color: .black.opacity(0.20), radius: 15, y: 9)
    }
}

private struct DetailFact: Identifiable {
    let title: String
    let value: String
    let systemImage: String

    var id: String { "\(title):\(value)" }
}

private struct DetailFactCell: View {
    let fact: DetailFact

    var body: some View {
        VStack(spacing: 5) {
            Label(fact.title, systemImage: fact.systemImage)
                .font(.caption)
                .foregroundColor(.secondary)
            TruncationAwareText(text: fact.value, font: .headline)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 54)
    }
}

private struct DetailMetadataBadge: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption)
            .foregroundColor(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.09), in: Capsule())
    }
}

private struct DetailExpandButton: View {
    let isExpanded: Bool
    let expandTitle: String
    let collapseTitle: String
    let action: () -> Void

    var body: some View {
        Button(isExpanded ? collapseTitle : expandTitle, action: action)
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundColor(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .appInteractiveHover(cornerRadius: 6)
    }
}

private struct DetailSourceButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        DetailSourceButtonBody(
            configuration: configuration,
            isSelected: isSelected
        )
    }
}

private struct DetailSourceButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isSelected: Bool
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .font(.callout.weight(isSelected ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .foregroundColor(isSelected ? .white : .primary)
            .background(
                isSelected
                    ? Color.accentColor.opacity(configuration.isPressed ? 0.78 : 1)
                    : isHovering
                        ? Color(nsColor: .controlBackgroundColor)
                        : Color.secondary.opacity(configuration.isPressed ? 0.16 : 0.09),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .stroke(
                        isHovering
                            ? (isSelected
                                ? Color.white.opacity(0.18)
                                : Color.secondary.opacity(0.18))
                            : Color.secondary.opacity(isSelected ? 0 : 0.16),
                        lineWidth: 1
                    )
            }
            .scaleEffect(
                configuration.isPressed ? 0.98 : (isHovering ? 1.018 : 1)
            )
            .shadow(
                color: Color.black.opacity(isHovering ? 0.18 : 0),
                radius: isHovering ? 10 : 0,
                y: isHovering ? 5 : 0
            )
            .zIndex(isHovering ? 1 : 0)
            .animation(.easeOut(duration: 0.16), value: isHovering)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
            .onHover { isHovering = $0 }
    }
}

enum EpisodeSortOrder: String, CaseIterable, Identifiable {
    case sourceOrder
    case episodeAscending
    case episodeDescending

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sourceOrder:
            return L10n.string("detail.sort.source-order", fallback: "Provider Order")
        case .episodeAscending:
            return L10n.string("detail.sort.episode-ascending", fallback: "Episode Number: Ascending")
        case .episodeDescending:
            return L10n.string("detail.sort.episode-descending", fallback: "Episode Number: Descending")
        }
    }
}

struct EpisodePresentation: Identifiable, Equatable, Sendable {
    let episode: PlayEpisode
    let displayName: String
    let originalName: String
    /// Local display/grouping context; the original provider metadata remains
    /// unchanged on `episode` and must be used for persistent identity.
    let seasonNumber: Int?
    let episodeNumber: Int?
    let isSpecial: Bool
    let sourceIndex: Int

    var id: String { episode.id }
}

struct EpisodeRangeOption: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let episodeIDs: Set<String>
}

struct EpisodePresentationSnapshot: Sendable {
    let values: [EpisodePresentation]
    let valuesByEpisodeID: [String: EpisodePresentation]
    let rangeOptions: [EpisodeRangeOption]
    let playbackOrder: [PlayEpisode]
    let versionOrders: [String: [PlayEpisode]]
    let navigation: PlayerEpisodeNavigationIndex
}

private struct EpisodePresentationRepositoryKey: Hashable, Sendable {
    let rulesVersion: Int = PlaybackResourceAnalyzer.rulesVersion
    let localeIdentifier: String = L10n.locale.identifier
    let categoryName: String?
    let displaySeason: Int?
    let videoID: String
    let sourceID: String
    let episodeCount: Int
    let firstEpisodeID: String?
    let lastEpisodeID: String?
}

actor EpisodePresentationRepository {
    static let shared = EpisodePresentationRepository()

    private struct CachedSnapshot {
        let source: PlaySource
        let snapshot: EpisodePresentationSnapshot
    }
    private var snapshots: [
        EpisodePresentationRepositoryKey: CachedSnapshot
    ] = [:]
    private let capacity = 24

    func snapshot(
        videoID: String,
        source: PlaySource,
        categoryName: String? = nil,
        displaySeason: Int? = nil
    ) -> EpisodePresentationSnapshot {
        let key = EpisodePresentationRepositoryKey(
            categoryName: categoryName,
            displaySeason: displaySeason,
            videoID: videoID,
            sourceID: source.id,
            episodeCount: source.episodes.count,
            firstEpisodeID: source.episodes.first?.id,
            lastEpisodeID: source.episodes.last?.id
        )
        if let cached = snapshots[key], cached.source == source {
            return cached.snapshot
        }

        let values = EpisodeListPresentation.presentations(
            from: source.episodes,
            query: "",
            sortOrder: .episodeAscending,
            categoryName: categoryName
        )
        let snapshot = EpisodePresentationSnapshot(
            values: values,
            valuesByEpisodeID: Dictionary(
                values.map { ($0.id, $0) },
                uniquingKeysWith: { current, _ in current }
            ),
            rangeOptions: EpisodeListPresentation.rangeOptions(from: values, verifiedSeason: displaySeason),
            playbackOrder: PlayerEpisodeAdvancePolicy.orderedEpisodes(in: source.episodes, categoryName: categoryName),
            versionOrders: PlayerEpisodeAdvancePolicy.versionOrders(in: source.episodes, categoryName: categoryName),
            navigation: PlayerEpisodeNavigationIndex(episodes: source.episodes, categoryName: categoryName)
        )
        if snapshots.count >= capacity, let oldestKey = snapshots.keys.first {
            snapshots.removeValue(forKey: oldestKey)
        }
        snapshots[key] = CachedSnapshot(source: source, snapshot: snapshot)
        return snapshot
    }
}

enum EpisodeInitialRangePolicy {
    static let largeEpisodeThreshold = 200

    static func shouldSelectRecentRange(
        episodeCount: Int,
        rangeCount: Int
    ) -> Bool {
        episodeCount > largeEpisodeThreshold && rangeCount > 1
    }
}

private struct EpisodeRangePicker: View {
    let options: [EpisodeRangeOption]
    @Binding var selectedID: String?

    private var presentationMode: EpisodeRangePickerPresentationMode {
        EpisodeRangePickerPolicy.presentationMode(optionCount: options.count)
    }

    var body: some View {
        switch presentationMode {
        case .chips:
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 7) {
                    rangeButton(title: L10n.string("common.all", fallback: "All"), id: nil)
                    ForEach(options) { option in
                        rangeButton(title: option.title, id: option.id)
                    }
                }
                .padding(.trailing, 4)
            }
        case .compactMenu:
            compactPicker
        }
    }

    private var compactPicker: some View {
        HStack(spacing: 8) {
            rangeButton(title: L10n.string("common.all", fallback: "All"), id: nil)

            Text(L10n.string("detail.episode-range", fallback: "Episode Range"))
                .font(.caption)
                .foregroundColor(.secondary)

            Picker(L10n.string("detail.episode-range", fallback: "Episode Range"), selection: $selectedID) {
                Text(L10n.string("detail.choose-range", fallback: "Choose a Range")).tag(String?.none)
                ForEach(options) { option in
                    Text(option.title).tag(Optional(option.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 190)

            Button {
                selectedID = EpisodeRangePickerPolicy.adjacentID(
                    options: options,
                    selectedID: selectedID,
                    offset: -1
                )
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!EpisodeRangePickerPolicy.canMove(
                options: options,
                selectedID: selectedID,
                offset: -1
            ))
            .help(L10n.string("detail.previous-range", fallback: "Previous Episode Range"))

            Button {
                selectedID = EpisodeRangePickerPolicy.adjacentID(
                    options: options,
                    selectedID: selectedID,
                    offset: 1
                )
            } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!EpisodeRangePickerPolicy.canMove(
                options: options,
                selectedID: selectedID,
                offset: 1
            ))
            .help(L10n.string("detail.next-range", fallback: "Next Episode Range"))

            Spacer(minLength: 0)
        }
    }

    private func rangeButton(title: String, id: String?) -> some View {
        let isSelected = selectedID == id
        return Button(title) {
            selectedID = id
        }
        .buttonStyle(.plain)
        .font(.caption.weight(isSelected ? .semibold : .regular))
        .foregroundColor(isSelected ? .white : .primary)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            isSelected ? Color.accentColor : Color.secondary.opacity(0.09),
            in: Capsule()
        )
        .appInteractiveHover(cornerRadius: 14, selected: isSelected)
    }
}

enum EpisodeRangePickerPresentationMode: Equatable {
    case chips
    case compactMenu
}

enum EpisodeRangePickerPolicy {
    static let compactThreshold = 8

    static func presentationMode(
        optionCount: Int
    ) -> EpisodeRangePickerPresentationMode {
        optionCount > compactThreshold ? .compactMenu : .chips
    }

    static func canMove(
        options: [EpisodeRangeOption],
        selectedID: String?,
        offset: Int
    ) -> Bool {
        adjacentID(
            options: options,
            selectedID: selectedID,
            offset: offset
        ) != selectedID
    }

    static func adjacentID(
        options: [EpisodeRangeOption],
        selectedID: String?,
        offset: Int
    ) -> String? {
        guard !options.isEmpty, offset != 0 else { return selectedID }
        guard let selectedID else {
            return offset > 0 ? options.first?.id : nil
        }
        guard let index = options.firstIndex(where: { $0.id == selectedID }) else {
            return offset > 0 ? options.first?.id : nil
        }
        let target = index + offset
        guard options.indices.contains(target) else { return selectedID }
        return options[target].id
    }
}

private struct EpisodeSection: View {
    let title: String
    let episodes: [EpisodePresentation]
    let onPlay: (EpisodePresentation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.headline)
                Text("\(episodes.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 132, maximum: 220), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(episodes) { presentation in
                    DetailEpisodeButton(
                        presentation: presentation,
                        onPlay: onPlay
                    )
                }
            }
        }
    }
}

struct DetailEpisodeButton: View {
    let presentation: EpisodePresentation
    let onPlay: (EpisodePresentation) -> Void
    let originalNamePresentationMode: DetailEpisodeOriginalNamePresentationMode = .anchoredPopover

    @ViewBuilder
    var body: some View {
        switch originalNamePresentationMode {
        case .anchoredPopover:
            DetailEpisodeButtonPopoverInteraction(
                presentation: presentation,
                onPlay: onPlay
            )
        }
    }
}

enum DetailEpisodeOriginalNamePresentationMode: Equatable {
    case anchoredPopover
}

private struct DetailEpisodeButtonPopoverInteraction: View {
    let presentation: EpisodePresentation
    let onPlay: (EpisodePresentation) -> Void
    @State private var showsOriginalNamePopover = false

    var body: some View {
        Button {
            onPlay(presentation)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "play.fill")
                    .font(.caption2)
                    .foregroundColor(.accentColor)
                Text(presentation.displayName)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(DetailEpisodeButtonStyle())
        .contextMenu {
            Button(L10n.string("detail.original-name.view", fallback: "View Original Name…")) {
                DispatchQueue.main.async {
                    showsOriginalNamePopover = true
                }
            }
            Button(L10n.string("detail.original-name.copy", fallback: "Copy Original Name")) {
                DetailEpisodeOriginalNameActions.copy(presentation.originalName)
            }
        }
        .popover(
            isPresented: $showsOriginalNamePopover,
            arrowEdge: .bottom
        ) {
            DetailEpisodeOriginalNamePopover(
                originalName: presentation.originalName,
                onClose: { showsOriginalNamePopover = false }
            )
        }
        .accessibilityLabel(L10n.string("detail.play-episode", fallback: "Play %@", presentation.displayName))
        .accessibilityHint(L10n.string("detail.original-name.hint", fallback: "Right-click to view or copy the original name"))
    }
}

struct DetailEpisodeOriginalNamePopover: View {
    let originalName: String
    let onClose: () -> Void
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "doc.text")
                    .foregroundColor(.secondary)
                Text(L10n.string("detail.file-info", fallback: "File Information"))
                    .font(.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .help(L10n.string("common.close", fallback: "Close"))
                .accessibilityLabel(L10n.string("detail.file-info.close", fallback: "Close File Information"))
            }

            Text(L10n.string("detail.original-name", fallback: "Original Name"))
                .font(.caption)
                .foregroundColor(.secondary)

            ScrollView {
                Text(originalName)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(9)
            }
            .frame(minHeight: 42, maxHeight: 120)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
            }

            HStack(spacing: 10) {
                Button {
                    DetailEpisodeOriginalNameActions.copy(originalName)
                    didCopy = true
                } label: {
                    Label(
                        didCopy
                            ? L10n.string("common.copied", fallback: "Copied")
                            : L10n.string("detail.copy-name", fallback: "Copy Name"),
                        systemImage: didCopy ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Text(L10n.string("detail.popover-dismiss-hint", fallback: "Click outside or press Esc to close"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .frame(width: 370)
        .task(id: didCopy) {
            guard didCopy else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            didCopy = false
        }
    }
}

enum DetailEpisodeOriginalNameActions {
    static func copy(
        _ originalName: String,
        to pasteboard: NSPasteboard = .general
    ) {
        pasteboard.clearContents()
        pasteboard.setString(originalName, forType: .string)
    }
}

private struct DetailEpisodeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DetailEpisodeButtonBody(configuration: configuration)
    }
}

private struct DetailEpisodeButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .font(.body)
            .padding(.horizontal, 10)
            .frame(minHeight: 31)
            .foregroundColor(.primary)
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        isHovering
                            ? Color.secondary.opacity(0.18)
                            : Color.secondary.opacity(0.16),
                        lineWidth: 1
                    )
            }
            .scaleEffect(
                configuration.isPressed ? 0.98 : (isHovering ? 1.018 : 1)
            )
            .shadow(
                color: Color.black.opacity(isHovering ? 0.18 : 0),
                radius: isHovering ? 10 : 0,
                y: isHovering ? 5 : 0
            )
            .zIndex(isHovering ? 1 : 0)
            .animation(.easeOut(duration: 0.16), value: isHovering)
            .animation(.easeOut(duration: 0.09), value: configuration.isPressed)
            .onHover { isHovering = $0 }
    }
}

enum EpisodeNameParser {
    static func compactName(_ value: String) -> String {
        let name = PlaybackResourceAnalyzer.compactName(value)
        return name.isEmpty ? L10n.string("detail.unnamed-resource", fallback: "Unnamed Resource") : name
    }

    static func presentation(for episode: PlayEpisode, sourceIndex: Int = 0,
                             categoryName: String? = nil, semantics: PlaybackResourceSemantics? = nil) -> EpisodePresentation {
        let value = semantics ?? PlaybackResourceAnalyzer.analyze(episode, categoryName: categoryName)
        var title = compactName(episode.name)
        if value.role == .main, let number = value.episode {
            if let end = value.endEpisode {
                title = value.season.map { L10n.string("episode.range.season", fallback: "Season %d · Episodes %d–%d", $0, number, end) }
                    ?? L10n.string("episode.range", fallback: "Episodes %d–%d", number, end)
            } else if let season = value.season {
                title = L10n.string("episode.season-and-number", fallback: "Season %d · Episode %d", season, number)
            } else {
                title = L10n.string(value.unit == "话" ? "episode.number.chapter" : "episode.number",
                    fallback: value.unit == "话" ? "Chapter %d" : "Episode %d", number)
            }
            if value.finale { title += " · " + L10n.string("episode.finale", fallback: "Finale") }
        } else if value.role == .main, let issue = value.issue {
            title = L10n.string("episode.issue", fallback: "Issue %d", issue)
        } else if let date = value.date {
            title = date
        }
        return EpisodePresentation(episode: episode, displayName: title,
            originalName: episode.name, seasonNumber: value.season,
            episodeNumber: value.role == .main && value.endEpisode == nil ? value.episode : nil,
            isSpecial: value.role != .main, sourceIndex: sourceIndex)
    }
}

enum EpisodeContentPresentationKind: Equatable {
    case movie, series, unknown
    init(categoryName: String?) {
        switch PlaybackContentForm.category(categoryName) {
        case .movie: self = .movie
        case .series: self = .series
        default: self = .unknown
        }
    }
}

enum EpisodeListPresentation {
    static func presentations(from episodes: [PlayEpisode], query: String,
                              sortOrder: EpisodeSortOrder, categoryName: String? = nil) -> [EpisodePresentation] {
        let semantics = PlaybackResourceAnalyzer.analyzeList(episodes, categoryName: categoryName)
        let mainCount = semantics.filter { $0.role == .main }.count
        var values = episodes.enumerated().map { index, episode in
            let parsed = EpisodeNameParser.presentation(for: episode, sourceIndex: index, categoryName: categoryName, semantics: semantics[index])
            let value = semantics[index]
            guard value.form == .movie, value.role == .main else { return parsed }
            let labels = value.versionLabels.joined(separator: " · ")
            let title: String
            if mainCount == 1 {
                title = L10n.string("episode.feature", fallback: "Feature") + (labels.isEmpty ? "" : " · " + labels)
            } else {
                title = labels.isEmpty ? parsed.displayName : labels
            }
            return renaming(parsed, title)
        }
        // Resolve once on the complete source, before filtering or pagination.
        // Every display consumer must see the same season membership, including
        // the player's 50-item page policy. Keep the original episode untouched.
        if let season = inferredFirstSeason(in: values) {
            values = values.map { value in
                guard !value.isSpecial, value.episodeNumber != nil else { return value }
                return EpisodePresentation(episode: value.episode, displayName: value.displayName,
                    originalName: value.originalName, seasonNumber: value.seasonNumber ?? season,
                    episodeNumber: value.episodeNumber, isSpecial: value.isSpecial, sourceIndex: value.sourceIndex)
            }
        }
        // Two versions of the same episode must remain distinguishable in every UI.
        let counts = Dictionary(values.map { ($0.displayName, 1) }, uniquingKeysWith: +)
        values = values.map { value in
            guard counts[value.displayName, default: 0] > 1 else { return value }
            return renaming(value, compactOriginal(value))
        }
        let originalCounts = Dictionary(values.map { ($0.displayName, 1) }, uniquingKeysWith: +)
        values = values.map { value in
            originalCounts[value.displayName, default: 0] > 1
                ? renaming(value, "\(value.displayName) · \(value.sourceIndex + 1)") : value
        }
        return filterAndSort(values, query: query, sortOrder: sortOrder)
    }

    private static func compactOriginal(_ value: EpisodePresentation) -> String {
        EpisodeNameParser.compactName(value.originalName)
    }

    private static func renaming(_ value: EpisodePresentation, _ title: String) -> EpisodePresentation {
        EpisodePresentation(episode: value.episode, displayName: title, originalName: value.originalName,
            seasonNumber: value.seasonNumber, episodeNumber: value.episodeNumber,
            isSpecial: value.isSpecial, sourceIndex: value.sourceIndex)
    }

    static func filterAndSort(
        _ presentations: [EpisodePresentation],
        query: String,
        sortOrder: EpisodeSortOrder
    ) -> [EpisodePresentation] {
        // Resolve against the full list, before search filtering, so a query
        // cannot change the relative ordering of the same resources.
        let inferredSeason = inferredFirstSeason(in: presentations)
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let values: [EpisodePresentation]
        if keyword.isEmpty {
            values = presentations
        } else {
            values = presentations.filter {
                $0.displayName.localizedCaseInsensitiveContains(keyword)
                    || $0.originalName.localizedCaseInsensitiveContains(keyword)
            }
        }

        switch sortOrder {
        case .sourceOrder:
            return values.sorted { $0.sourceIndex < $1.sourceIndex }
        case .episodeAscending:
            return values.sorted { compare($0, $1, ascending: true, inferredSeason: inferredSeason) }
        case .episodeDescending:
            return values.sorted { compare($0, $1, ascending: false, inferredSeason: inferredSeason) }
        }
    }

    static func rangeOptions(
        from presentations: [EpisodePresentation], verifiedSeason: Int? = nil
    ) -> [EpisodeRangeOption] {
        let inferredSeason = verifiedSeason ?? inferredFirstSeason(in: presentations)
        let numbered = presentations
            .filter { $0.episodeNumber != nil }
            .sorted { compare($0, $1, ascending: true, inferredSeason: inferredSeason) }
        guard numbered.count > 40 else { return [] }

        let seasons = Dictionary(grouping: numbered, by: { $0.seasonNumber ?? inferredSeason ?? -1 })
        return seasons.keys.sorted().flatMap { seasonKey in
            let items = seasons[seasonKey]!
            // All encodes of a logical episode belong to the same range.
            // A TMDB season affects only these display groups, never the queue.
            let numbers = Set(items.compactMap(\.episodeNumber)).sorted()
            return stride(from: 0, to: numbers.count, by: 20).map { start in
                let chunk = Array(numbers[start..<min(start + 20, numbers.count)])
                let included = Set(chunk)
                let first = chunk.first!, last = chunk.last!
                let title = seasonKey >= 0
                    ? L10n.string("episode.range.season", fallback: "Season %d · Episodes %d–%d", seasonKey, first, last)
                    : L10n.string("episode.range", fallback: "Episodes %d–%d", first, last)
                return EpisodeRangeOption(id: "\(seasonKey)-\(start)", title: title,
                    episodeIDs: Set(items.filter { included.contains($0.episodeNumber!) }.map(\.id)))
            }
        }
    }

    private static func inferredFirstSeason(in presentations: [EpisodePresentation]) -> Int? {
        EpisodeListSeasonContext.inferredFirstSeason(in: presentations.compactMap { value in
            guard !value.isSpecial, let number = value.episodeNumber else { return nil }
            return (season: value.seasonNumber, episode: number)
        })
    }

    private static func compare(
        _ lhs: EpisodePresentation,
        _ rhs: EpisodePresentation,
        ascending: Bool,
        inferredSeason: Int?
    ) -> Bool {
        guard let lhsEpisode = lhs.episodeNumber else {
            return rhs.episodeNumber == nil && lhs.sourceIndex < rhs.sourceIndex
        }
        guard let rhsEpisode = rhs.episodeNumber else { return true }
        let lhsKey = (lhs.seasonNumber ?? inferredSeason ?? 0, lhsEpisode)
        let rhsKey = (rhs.seasonNumber ?? inferredSeason ?? 0, rhsEpisode)
        if lhsKey == rhsKey {
            return lhs.sourceIndex < rhs.sourceIndex
        }
        return ascending ? lhsKey < rhsKey : lhsKey > rhsKey
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

/// Loading and loaded pages share viewport-based geometry. No content measurement
/// writes back to state while resizing; expansion state belongs to DetailView.
private struct DetailHeroHeader<Description: View, Actions: View>: View {
    let summary: VideoSummary
    let availableWidth: CGFloat
    @ViewBuilder var description: () -> Description
    @ViewBuilder var actions: () -> Actions

    private var isStacked: Bool { availableWidth < 560 }
    private var posterWidth: CGFloat { DetailPageLayout.posterWidth }
    private var informationWidth: CGFloat {
        min(DetailPageLayout.readingWidth, max(1, availableWidth - 2 * DetailPageLayout.horizontalPadding
            - (isStacked ? 0 : posterWidth + 26)))
    }

    var body: some View {
        Group {
            if isStacked {
                VStack(alignment: .leading, spacing: 20) {
                    poster
                    information
                }
            } else {
                HStack(alignment: .top, spacing: 26) {
                    poster
                    information
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, DetailPageLayout.horizontalPadding)
        .padding(.vertical, 26)
    }

    private var poster: some View {
        DetailPosterView(summary: summary)
            .frame(width: posterWidth, height: posterWidth * 1.5)
            .accessibilityIdentifier("detail.poster")
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 8) {
            TruncationAwareText(text: summary.title, font: .system(size: 28, weight: .bold), lineLimit: 2)
                .frame(height: 68, alignment: .topLeading)
            description()
                .frame(maxHeight: .infinity, alignment: .topLeading)
            actions()
                .frame(height: 32, alignment: .bottomLeading)
        }
        .frame(width: informationWidth, height: posterWidth * 1.5, alignment: .topLeading)
    }
}

/// Measure text at its actual reading width; opening the popover never changes
/// the poster/action geometry or pushes the playback list down the page.
private struct DetailSummaryText: View {
    let title: String
    let text: String
    let lines: Int
    @Binding var isExpanded: Bool

    var body: some View {
        GeometryReader { geometry in
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let lineHeight = ceil(font.ascender - font.descender + font.leading)
            let height = (text as NSString).boundingRect(with: NSSize(width: max(1, geometry.size.width), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                    .font(.system(size: NSFont.systemFontSize))
                    .lineLimit(lines)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: lineHeight * CGFloat(lines), alignment: .topLeading)
                if height > lineHeight * CGFloat(lines) + 1 {
                    Button(L10n.string("common.more", fallback: "More")) { isExpanded = true }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .popover(isPresented: $isExpanded, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Text(title).font(.headline)
                                    Spacer()
                                    Button { isExpanded = false } label: { Image(systemName: "xmark") }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(L10n.string("common.close", fallback: "Close"))
                                }
                                ScrollView {
                                    Text(text).font(.body).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding(20)
                            .frame(width: 440, height: 330)
                        }
                }
            }
            .foregroundStyle(.secondary)
        }
        .frame(height: CGFloat(lines) * ceil(NSFont.systemFont(ofSize: NSFont.systemFontSize).ascender
            - NSFont.systemFont(ofSize: NSFont.systemFontSize).descender
            + NSFont.systemFont(ofSize: NSFont.systemFontSize).leading) + 22)
    }
}

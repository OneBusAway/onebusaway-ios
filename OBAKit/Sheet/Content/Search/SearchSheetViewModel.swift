//
//  SearchSheetViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import OBAKitCore
import Observation

/// A one-shot search outcome, surfaced by the view as an alert.
///
/// Identity is fresh per message, so two identical failures in a row are two
/// distinct values. A plain `String?` or `Bool` would coalesce when the reset and
/// the re-set land in the same update pass, silently swallowing the second alert.
struct SearchSheetMessage: Identifiable, Equatable {
    enum Kind: Equatable {
        /// The search ran and matched nothing.
        case noResults
        /// The search failed, or could not be attempted.
        case error
    }

    let id = UUID()
    let kind: Kind
    let text: String

    /// The alert title. An empty result isn't a failure, so it isn't titled "Error".
    var title: String {
        switch kind {
        case .noResults: SearchResultsSheetView.noResultsTitle
        case .error: Strings.error
        }
    }
}

/// Owns a search session: the query, the `SearchInteractor` that turns it into
/// sections, and the `SearchDelegate` callbacks those sections fire.
///
/// This is the role `MapFloatingPanelController` plays for the UIKit panel. It's a
/// class (not view state) because `SearchDelegate` is a class protocol that
/// `SearchInteractor` holds weakly — the view retains this via `ViewModelOwner`.
@Observable
@MainActor
final class SearchSheetViewModel: NSObject, SearchDelegate {

    var query: String = ""

    var scope: SearchScope = .all {
        didSet {
            guard scope != oldValue else { return }
            message = nil
            searchInteractor.searchModeObjects(text: query, scope: scope)
        }
    }

    private(set) var message: SearchSheetMessage? {
        didSet {
            if let message { messageTitle = message.title }
        }
    }

    /// The title of the most recent message. Kept after `message` clears so the
    /// alert's title doesn't change under it while it animates away.
    private(set) var messageTitle = Strings.error

    private(set) var isSearching = false

    @ObservationIgnored private(set) lazy var searchInteractor = SearchInteractor(application: application, delegate: self)

    @ObservationIgnored private let application: Application
    @ObservationIgnored private let coordinator: SheetCoordinator<AppSheetRoute>
    @ObservationIgnored private let router: SearchResultRouter
    @ObservationIgnored private let voiceSearch: VoiceSearchControlling
    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?
    @ObservationIgnored private var voiceTask: Task<Void, Never>?
    @ObservationIgnored private weak var queryInbox: SearchQueryInbox?
    @ObservationIgnored private var queryInboxObserverID: UUID?

    /// `true` while the mic is open and partial transcripts may rewrite `query`.
    private(set) var isListening = false

    init(
        application: Application,
        coordinator: SheetCoordinator<AppSheetRoute>,
        router: SearchResultRouter,
        voiceSearch: VoiceSearchControlling = SpeechVoiceSearchController(),
        queryInbox: SearchQueryInbox? = nil
    ) {
        self.application = application
        self.coordinator = coordinator
        self.router = router
        self.voiceSearch = voiceSearch
        super.init()

        // Text the Search intent sent before this sheet existed opens it, and
        // text sent while it's open replaces what's typed, as typing would.
        guard let queryInbox else { return }
        self.queryInbox = queryInbox
        if let text = queryInbox.take() {
            query = text
        }
        queryInboxObserverID = queryInbox.addObserver { [weak self, weak queryInbox] in
            guard let text = queryInbox?.take() else { return }
            self?.updateQuery(text)
        }
    }

    isolated deinit {
        if let queryInboxObserverID {
            queryInbox?.removeObserver(queryInboxObserverID)
        }
        searchTask?.cancel()
        voiceTask?.cancel()
        voiceSearch.stop()
        pendingPresentation?.cancel()
    }

    /// Hidden when speech or the microphone cannot run (or was permanently denied).
    var isVoiceSearchAvailable: Bool {
        voiceSearch.isAvailable
    }

    // MARK: - Session

    /// Guards `reportSearchOpened()`. It lives here rather than on the view because
    /// the sheet system tears a sheet's content view down and rebuilds it without the
    /// user going anywhere — see `MapSearchDisplayModel.owner` — so `onAppear` can fire
    /// more than once per entry into search. This object survives that via
    /// `ViewModelOwner`, so the flag is accurate no matter how the container behaves.
    @ObservationIgnored private var hasReportedOpen = false

    /// Reported once per entry into search, matching the UIKit panel's
    /// `inSearchMode` analytics.
    func reportSearchOpened() {
        guard !hasReportedOpen else { return }
        hasReportedOpen = true
        searchInteractor.searchModeObjects(text: query, scope: scope)

        application.analytics?.reportEvent(
            pageURL: "app://localhost/map",
            label: AnalyticsLabels.searchSelected,
            value: nil
        )
    }

    func updateQuery(_ text: String) {
        query = text
        message = nil
        searchInteractor.searchModeObjects(text: text, scope: scope)
        // Any UI edit (clear or type) stops the mic — otherwise the next partial
        // overwrites what the rider just typed.
        if isListening {
            stopVoiceSearch()
        }
    }

    /// Runs a direct search on keyboard submit when a single-type scope
    /// (`Stops`, `Routes`, or `Places`) is active.
    func submitSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let searchType = scope.submitSearchType else {
            return
        }
        performSearch(request: SearchRequest(query: trimmed, type: searchType))
    }

    /// Called when the view dismisses the alert, so a repeat of the same failing
    /// search presents again rather than being swallowed as "no change".
    func dismissMessage() {
        message = nil
    }

    /// Leaves search and returns the base sheet to home.
    func close() {
        stopVoiceSearch()
        cancelSearch()
        // A resolving stop or map item has to go too. Without this it lands after the
        // user has already backed out of search and pushes a detail sheet they
        // dismissed. The handle is kept rather than cleared so callers can still await
        // the cancelled task's completion.
        pendingPresentation?.cancel()
        coordinator.pop()
    }

    /// Cancels any in-flight search without starting a replacement.
    ///
    /// `performSearchAndWait` leaves `isSearching` alone when cancelled so a
    /// superseded search doesn't dismiss the HUD for its replacement, so callers
    /// abandoning search have to clear it here.
    private func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        cancelRouteRequest()
    }

    /// The app loads a picked route, so it would still open after the rider moved on.
    private func cancelRouteRequest() {
        if let requestedRoute { application.cancelOpeningRoute(requestedRoute) }
        requestedRoute = nil
    }

    // MARK: - Voice search (#1129)

    /// Toggles the mic. Partial results fill the field; a final result runs search.
    func toggleVoiceSearch() {
        if isListening {
            stopVoiceSearch()
        } else {
            startVoiceSearch()
        }
    }

    func startVoiceSearch() {
        stopVoiceSearch()
        isListening = true
        message = nil

        voiceTask = Task { [weak self] in
            guard let self else { return }
            // `stopVoiceSearch()` may have cancelled us before we first ran — same
            // race `pendingPresentation` guards against in `close()`.
            guard !Task.isCancelled else { return }
            for await event in self.voiceSearch.start() {
                guard !Task.isCancelled else { break }
                switch event {
                case .partial(let text):
                    self.updateQueryPreservingListen(text)
                case .final(let text):
                    self.isListening = false
                    self.updateQueryPreservingListen(text)
                    let request = self.voiceSearchRequest(from: text)
                    guard !request.query.isEmpty else { return }
                    // Go through `performSearch` so an in-flight keyboard `searchTask`
                    // is cancelled instead of presenting stale results over voice.
                    self.performSearch(request: request)
                case .failed(let text):
                    self.isListening = false
                    self.message = SearchSheetMessage(kind: .error, text: text)
                }
            }
            if !Task.isCancelled {
                self.isListening = false
            }
        }
    }

    func stopVoiceSearch() {
        voiceTask?.cancel()
        voiceTask = nil
        voiceSearch.stop()
        isListening = false
    }

    /// Maps a spoken utterance to a search request, honoring any active non-`all` scope.
    /// Internal for tests.
    func voiceSearchRequest(from text: String) -> SearchRequest {
        if let scopedType = scope.submitSearchType {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Route and stop lookups take bare identifiers, so strip a matching
            // spoken cue (e.g. "Route 44" -> "44", "Stop 75403" -> "75403").
            let query: String
            if scopedType == .route || scopedType == .stopNumber {
                let classified = VoiceSearchQueryClassifier.request(from: trimmed, allowsVehicleSearch: false)
                query = classified.searchType == scopedType ? classified.query : trimmed
            } else {
                query = trimmed
            }
            return SearchRequest(query: query, type: scopedType)
        }
        return VoiceSearchQueryClassifier.request(from: text, allowsVehicleSearch: isVehicleSearchAvailable)
    }

    /// Same as `updateQuery` without cancelling an in-flight listen (partials rewrite
    /// the field while the mic is still open).
    private func updateQueryPreservingListen(_ text: String) {
        query = text
        message = nil
        searchInteractor.searchModeObjects(text: text, scope: scope)
    }

    // MARK: - SearchDelegate

    func performSearch(request: SearchRequest) {
        // A quick-search row leaves through this path. Stop before the fetch so
        // a later `.final` cannot search a sheet the rider already left.
        stopVoiceSearch()
        pendingPresentation?.cancel()
        cancelRouteRequest()
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.performSearchAndWait(request: request)
        }
    }

    /// What a finished `fetchResults` call means for the screen.
    ///
    /// Split out as a pure function because the interesting distinction —
    /// `nil` (the search never ran) versus an empty result set (it ran and matched
    /// nothing) — isn't reachable through the test `Application`, which always has a
    /// region, an API service, and an Obaco service.
    enum SearchOutcome: Equatable {
        /// No API service, no Obaco service, or no map rect. The query was never sent.
        case unavailable
        /// The search ran and matched nothing.
        case noResults
        case single(SearchResponse)
        case disambiguate(SearchResponse)

        init(response: SearchResponse?) {
            guard let response else {
                self = .unavailable
                return
            }
            if response.results.isEmpty {
                self = .noResults
            } else if response.results.count == 1 {
                self = .single(response)
            } else {
                self = .disambiguate(response)
            }
        }
    }

    /// The awaitable body of `performSearch`, so tests don't have to poll a
    /// fire-and-forget task.
    func performSearchAndWait(request: SearchRequest) async {
        application.analytics?.reportSearchQuery(request.query)

        isSearching = true
        message = nil
        // Cancelling `searchTask` doesn't stop the request already in flight, so a
        // superseded search still runs to completion. It must not clear `isSearching`
        // — the HUD belongs to the search that replaced it, which is still running —
        // and the `Task.isCancelled` checks below stop it reporting or navigating for
        // a query the user has already moved on from.
        defer {
            if !Task.isCancelled {
                isSearching = false
            }
        }

        let response: SearchResponse?
        do {
            response = try await application.searchManager.fetchResults(for: request)
        } catch {
            guard !Task.isCancelled else { return }
            message = errorMessage(for: error)
            return
        }

        guard !Task.isCancelled else { return }

        await present(SearchOutcome(response: response))
    }

    /// What each outcome does to the screen. Split from `performSearchAndWait` so the
    /// request, its cancellation checks, and the four outcomes stay separately
    /// readable rather than one long function.
    private func present(_ outcome: SearchOutcome) async {
        switch outcome {
        case .unavailable:
            // The query was never sent. Saying "no results" would send the user off
            // rewording a search that never left the device.
            message = SearchSheetMessage(kind: .error, text: APIError.noRegionSelected.localizedDescription)

        case .noResults:
            message = SearchSheetMessage(kind: .noResults, text: Self.noResultsText)

        case .disambiguate(let response):
            stopVoiceSearch()
            coordinator.push(.searchResults(response))

        case .single(let response):
            // Resolve first, leave search second. Popping before the result was
            // resolved tore this view — and the alert it hosts — down mid-request, so
            // a failure had nowhere to surface and the user landed on home with no
            // explanation. It also left the stacked sheet layer empty across the call.
            guard let resolved = await router.resolveSingleResult(from: response) else {
                guard !Task.isCancelled else { return }
                if let error = router.lastError {
                    message = errorMessage(for: error)
                }
                return
            }
            guard !Task.isCancelled else { return }
            // Leave search before opening the result, so Close on the detail sheet
            // lands back on home rather than on a stale search screen.
            stopVoiceSearch()
            coordinator.pop()
            router.present(resolved)
        }
    }

    /// Classified the same way as `StopViewModel.operationErrorMessage`, so a raw
    /// `URLError` or decoding failure reads as an explanation rather than a code.
    private func errorMessage(for error: Error) -> SearchSheetMessage {
        let classified = ErrorClassifier.classify(
            error,
            regionName: application.currentRegionName,
            isCellularDataRestricted: application.isCellularDataRestricted
        )
        return SearchSheetMessage(kind: .error, text: classified.localizedDescription)
    }

    static let noResultsText = OBALoc(
        "map_controller.no_search_results_found",
        value: "No search results were found.",
        comment: "A generic message shown when the user's search query produces no search results."
    )

    /// The in-flight `router.present(...)` kicked off by a delegate callback.
    /// `SearchDelegate`'s methods are synchronous, so presentation has to be
    /// detached — this handle lets tests await it instead of polling.
    @ObservationIgnored private(set) var pendingPresentation: Task<Void, Never>?

    /// The route the rider last picked here.
    @ObservationIgnored private var requestedRoute: RouteDestination?

    func showMapItem(_ mapItem: MKMapItem) {
        application.userDataStore.addRecentMapItem(mapItem)
        startPresentation(mapItem)
    }

    func searchInteractor(_ searchInteractor: SearchInteractor, showStop stop: Stop) {
        startPresentation(stop)
    }

    /// The panel leaves search once the route has loaded, and stays on it to
    /// report a load that failed.
    func searchInteractor(_ searchInteractor: SearchInteractor, showRoute destination: RouteDestination) {
        stopVoiceSearch()
        cancelSearch()
        pendingPresentation?.cancel()
        requestedRoute = destination
        application.queueOrOpenRoute(destination)
    }

    /// Cancels any in-flight search or queued presentation before presenting `result`,
    /// so a stale search finishing after the tap cannot pop or cover the sheet the
    /// rider just opened.
    private func startPresentation(_ result: Any) {
        // Tap-to-leave. Stop before the detached task starts so a `.final` in flight
        // cannot `performSearch` onto the sheet the rider just opened.
        stopVoiceSearch()
        cancelSearch()
        pendingPresentation?.cancel()
        pendingPresentation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.leaveSearchAndPresent(result)
        }
    }

    /// Same order as the single-result path: resolve, then unwind, then present — so
    /// search is only left once there's something to show.
    private func leaveSearchAndPresent(_ result: Any) async {
        let resolved = await router.resolve(result: result)
        // Cancelling the task doesn't stop the resolve already in flight, so check
        // before touching the screen: `close()` has already popped search, and
        // presenting now would hand the rider a sheet they backed out of.
        guard !Task.isCancelled else { return }
        guard let resolved else {
            if let error = router.lastError {
                message = errorMessage(for: error)
            }
            return
        }
        coordinator.pop()
        router.present(resolved)
    }

    /// The interactor asks; the view presents the confirmation and calls
    /// `confirmClearRecentSearches()` if the user agrees.
    var isConfirmingClearRecents = false

    func searchInteractorClearRecentSearches(_ searchInteractor: SearchInteractor) {
        isConfirmingClearRecents = true
    }

    func confirmClearRecentSearches() {
        application.userDataStore.deleteAllRecentMapItems()
        searchInteractor.searchModeObjects(text: query, scope: scope)
    }

    /// As `isConfirmingClearRecents`, for the recent routes.
    var isConfirmingClearRecentRoutes = false

    func searchInteractorClearRecentRoutes(_ searchInteractor: SearchInteractor) {
        isConfirmingClearRecentRoutes = true
    }

    func confirmClearRecentRoutes() {
        application.userDataStore.deleteAllRecentRoutes()
        searchInteractor.searchModeObjects(text: query, scope: scope)
    }

    var offersSearchScopes: Bool { true }

    var isVehicleSearchAvailable: Bool {
        application.features.obaco == .running
    }
}

/// Text the Search intent asked the map panel's search to show.
///
/// The panel opens the search sheet, but SwiftUI builds its view model later,
/// so the text waits here: the next search sheet built takes it, and one
/// already open takes it at once.
@MainActor
final class SearchQueryInbox {
    private var pending: String?
    private var observers: [(id: UUID, handler: () -> Void)] = []

    func deliver(_ text: String) {
        pending = text
        for entry in observers {
            entry.handler()
        }
    }

    /// The text waiting, once: taking it empties the inbox.
    func take() -> String? {
        defer { pending = nil }
        return pending
    }

    /// Registers a callback invoked synchronously on each delivery, returning a
    /// token for `removeObserver(_:)`.
    func addObserver(_ observer: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers.append((id: id, handler: observer))
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeAll { $0.id == id }
    }
}

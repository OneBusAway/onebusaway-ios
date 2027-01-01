//
//  SearchInteractor.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore
import MapKit
import Observation

/// Scoping tags for filtering search suggestions and results.
enum SearchScope: String, CaseIterable, Identifiable, Hashable {
    case all
    case stops
    case routes
    case places

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return OBALoc("search_scope.all", value: "All", comment: "Search scope tag showing all search result types.")
        case .stops:
            return Strings.stops
        case .routes:
            return OBALoc("search_scope.routes", value: "Routes", comment: "Search scope tag filtering results to transit routes.")
        case .places:
            return OBALoc("search_scope.places", value: "Places", comment: "Search scope tag filtering results to places and addresses.")
        }
    }

    /// Quick-search rows offered under this scope, in display order.
    func quickSearchTypes(includeVehicle: Bool) -> [SearchType] {
        switch self {
        case .all:
            var types: [SearchType] = [.route, .address, .stopNumber]
            if includeVehicle {
                types.append(.vehicleID)
            }
            return types
        case .stops:
            return [.stopNumber]
        case .routes:
            return [.route]
        case .places:
            return [.address]
        }
    }

    /// Direct search type executed on keyboard submission, or `nil` when
    /// multiple types apply and the rider picks from quick-search suggestions.
    var submitSearchType: SearchType? {
        switch self {
        case .all: nil
        case .stops: .stopNumber
        case .routes: .route
        case .places: .address
        }
    }

    var includesStops: Bool {
        self == .all || self == .stops
    }

    var includesRoutes: Bool {
        self == .all || self == .routes
    }

    var includesPlaces: Bool {
        self == .all || self == .places
    }
}

protocol SearchDelegate: NSObjectProtocol {
    func performSearch(request: SearchRequest)
    func showMapItem(_ mapItem: MKMapItem)
    func searchInteractor(_ searchInteractor: SearchInteractor, showStop stop: Stop)
    func searchInteractor(_ searchInteractor: SearchInteractor, showRoute destination: RouteDestination)
    func searchInteractorClearRecentSearches(_ searchInteractor: SearchInteractor)
    func searchInteractorClearRecentRoutes(_ searchInteractor: SearchInteractor)
    var isVehicleSearchAvailable: Bool { get }

    /// Whether the rider can pick a `SearchScope`. Without scope tags the one
    /// empty page lists the routes too, which otherwise only `.routes` does.
    var offersSearchScopes: Bool { get }
}

/// This class is responsible for building all of the data objects that power the search experience without actually creating the UI.
/// The intention behind making `SearchInteractor` responsible for creating data and not a UI is that the default app
/// experience does not provide an easy path for building out a separate search view. Thus, in order to avoid having
/// to duplicate the data elements in order to provide different search experiences, `SearchInteractor` was born.

@Observable
class SearchInteractor: NSObject {

    private enum PlacemarkSearchState {
        case idle
        case loading
        case success
        case error(Error)
        case noResults
    }

    // MARK: - Properties

    let application: Application
    private let userDataStore: UserDataStore
    weak var delegate: SearchDelegate?
    @ObservationIgnored private var bookmarkedRoutesObservation: Task<Void, Never>?

    private var isUpdatingSections = false

    private var placemarkSearchState: PlacemarkSearchState = .idle {
        didSet {
            guard !isUpdatingSections else { return }
            searchModeObjects(text: lastQuery, scope: lastScope)
        }
    }

    private var lastQuery: String = ""
    private var lastScope: SearchScope = .all

    private var lastSearchText: String = ""
    private var localSearch: MKLocalSearch?
    private var debounceTimer: Timer?
    private let debounceInterval: TimeInterval = 0.35
    /// The shortest query that starts a place search.
    private static let minimumPlaceQueryLength = 2

    private var cachedPlacemarks: [MKMapItem] = []
    private var cachedStopSuggestions: [Stop] = []
    private var cachedStopSuggestionsQuery: String = ""
    private var cachedStopSuggestionsRegionID: Int?
    private var cachedStopLookupTask: Task<Void, Never>?

    private static let cachedStopDebounceInterval: Duration = .milliseconds(150)

    /// Debounce delay before running off-main cached stop lookups while typing.
    var cachedStopLookupDebounce: Duration = SearchInteractor.cachedStopDebounceInterval

    /// Runs the cached stop lookup off the main actor. This exists for tests, which replace it to hold a lookup.
    var cachedStopLookup: @Sendable (StopCacheRepository, String, Int, CLLocation?, Int) -> [Stop]

    nonisolated static func searchCachedStops(
        in repository: StopCacheRepository,
        query: String,
        regionID: Int,
        acronyms: StopSearchAcronyms = .none,
        near referenceLocation: CLLocation?,
        limit: Int
    ) -> [Stop] {
        let codeMatches = repository.stops(codePrefix: query, regionId: regionID, limit: limit)
        guard codeMatches.count < limit else { return codeMatches }

        let fuzzyMatches = repository.searchStopsMatching(
            query,
            regionId: regionID,
            acronyms: acronyms,
            around: referenceLocation?.coordinate,
            limit: limit
        )
        var seen = Set(codeMatches.map(\.id))
        var combined = codeMatches
        for stop in fuzzyMatches where seen.insert(stop.id).inserted {
            combined.append(stop)
            if combined.count == limit { break }
        }
        return combined
    }

    /// The region's routes to suggest while the rider types.
    let regionRoutes = RegionRouteList()

    private(set) var sections: [SearchListSection] = []

    // MARK: - Init
    /// Creates a new `SearchInteractor`
    /// - Parameter application: The global Application object
    /// - Parameter delegate: A delegate that will receive callbacks when events occur
    init(application: Application, delegate: SearchDelegate) {
        self.application = application
        self.userDataStore = application.userDataStore
        self.delegate = delegate

        let acronyms = application.config.stopSearchAcronyms
        self.cachedStopLookup = { repository, query, regionID, referenceLocation, limit in
            SearchInteractor.searchCachedStops(
                in: repository,
                query: query,
                regionID: regionID,
                acronyms: acronyms[regionID] ?? .none,
                near: referenceLocation,
                limit: limit
            )
        }

        super.init()

        // The rider can delete a route on another tab while this list is up.
        let savedRoutes = application.savedRoutes
        bookmarkedRoutesObservation = observeTracking(appliesInitial: false) {
            savedRoutes.routes
        } apply: { [weak self] _ in
            guard let self else { return }
            searchModeObjects(text: lastQuery, scope: lastScope)
        }
    }

    // MARK: - Deinit
    isolated deinit {
        bookmarkedRoutesObservation?.cancel()
        debounceTimer?.invalidate()
        localSearch?.cancel()
        cachedStopLookupTask?.cancel()
    }

    func searchModeObjects(text: String?, scope: SearchScope = .all) {
        isUpdatingSections = true
        defer { isUpdatingSections = false }

        lastQuery = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lastScope = scope

        if !scope.includesPlaces || lastQuery.count < Self.minimumPlaceQueryLength {
            cancelPendingPlacemarkSearch()
        }

        if lastQuery.isEmpty {
            cancelPendingCachedStopLookup()
            regionRoutes.reset()
            self.sections = emptyQuerySections(for: scope)
            return
        }

        var newSections: [SearchListSection?] = [
            quickSearchSection(searchText: lastQuery, scope: scope)
        ]

        // Before the stops: "44" can match twenty of them and push the route off
        // screen, while the routes are few here.
        if scope.includesRoutes {
            loadRegionRoutes()
            newSections += routeSections(searchText: lastQuery, scope: scope) as [SearchListSection?]
        }

        if scope.includesStops {
            newSections.append(buildRecentStopsSection(searchText: lastQuery))
            newSections.append(buildBookmarksSection(searchText: lastQuery))
            scheduleCachedStopsLookupIfNeeded(searchText: lastQuery)
            newSections.append(buildCachedStopsSection())
        } else {
            cancelPendingCachedStopLookup()
        }

        if scope.includesPlaces {
            let mapRect = LaunchMapCamera.validMapRect(application.mapRegionManager.lastVisibleMapRect) ?? .null
            placemarkSearch(searchText: lastQuery, mapRect: mapRect)
            newSections.append(buildPlacemarksSection())
        }

        self.sections = newSections.compactMap { $0 }
    }

    private func emptyQuerySections(for scope: SearchScope) -> [SearchListSection] {
        switch scope {
        case .all:
            let routes = delegate?.offersSearchScopes == false ? routeSections(searchText: "", scope: scope) : []
            return [buildRecentMapItemsSection()].compactMap { $0 } + routes
        case .places:
            return [buildRecentMapItemsSection()].compactMap { $0 }
        case .stops:
            return [
                buildRecentStopsSection(searchText: ""),
                buildBookmarksSection(searchText: "")
            ].compactMap { $0 }
        case .routes:
            return routeSections(searchText: "", scope: scope)
        }
    }

    private func loadRegionRoutes() {
        guard let regionID = application.currentRegion?.regionIdentifier else { return }
        regionRoutes.load(regionID: regionID, syncCount: application.regionSyncCount, from: application.stopCacheRepository) { [weak self] in
            guard let self else { return }
            searchModeObjects(text: lastQuery, scope: lastScope)
        }
    }

    private func cancelPendingPlacemarkSearch() {
        debounceTimer?.invalidate()
        debounceTimer = nil
        localSearch?.cancel()
        localSearch = nil
        lastSearchText = ""
        placemarkSearchState = .idle
    }

    // MARK: - Recent Stops

    /// Recents and bookmarks are kept for every region the rider has used; the
    /// list shows only the current region's.
    private func buildRecentStopsSection(searchText: String) -> SearchListSection? {
        let regionStops = userDataStore.recentStops(in: application.currentRegion)
        let matchingStops = searchText.isEmpty
            ? regionStops
            : regionStops.filter { $0.matchesQuery(searchText) }
        let recentStops = matchingStops.map { stop in
            SearchListRow(
                kind: .recentStop(id: stop.id),
                title: stop.name,
                icon: .system(Icons.recentTabSymbolName),
                accessory: .disclosureIndicator
            ) { [weak self] in
                guard let self else { return }
                self.delegate?.searchInteractor(self, showStop: stop)
            }
        }

        guard !recentStops.isEmpty else {
            return nil
        }

        return .init(id: .recentStops, title: Strings.recentStops, content: recentStops)
    }

    // MARK: - Bookmarks
    private func buildBookmarksSection(searchText: String) -> SearchListSection? {
        let regionBookmarks = userDataStore.findBookmarks(in: application.currentRegion)
        let matchingBookmarks = searchText.isEmpty
            ? regionBookmarks
            : regionBookmarks.filter { $0.matchesQuery(searchText) }
        let bookmarks = matchingBookmarks.map { bookmark in
            SearchListRow(
                kind: .bookmark(id: bookmark.id.uuidString),
                title: bookmark.name,
                icon: .system(Icons.bookmarksTabSymbolName),
                accessory: .disclosureIndicator
            ) { [weak self] in
                guard let self else { return }
                self.delegate?.searchInteractor(self, showStop: bookmark.stop)
            }
        }

        guard !bookmarks.isEmpty else {
            return nil
        }

        return .init(
            id: .bookmarks,
            title: Strings.bookmarks,
            content: bookmarks
        )
    }

    // MARK: - Cached Stops

    private static let maxCachedStopSuggestions = 20
    private static let minCachedStopSuggestionLength = 2

    private func cancelPendingCachedStopLookup() {
        cachedStopLookupTask?.cancel()
        cachedStopLookupTask = nil
        cachedStopSuggestions = []
        cachedStopSuggestionsQuery = ""
        cachedStopSuggestionsRegionID = nil
    }

    private func scheduleCachedStopsLookupIfNeeded(searchText: String) {
        guard
            searchText.count >= Self.minCachedStopSuggestionLength,
            let regionID = application.currentRegion?.regionIdentifier,
            let stopCache = application.stopCacheRepository
        else {
            cancelPendingCachedStopLookup()
            return
        }

        if cachedStopSuggestionsQuery == searchText, cachedStopSuggestionsRegionID == regionID {
            return
        }

        cachedStopLookupTask?.cancel()
        // The rows stay up until this lookup replaces them, so the section doesn't
        // blink on every keystroke. Another region's rows go at once.
        if cachedStopSuggestionsRegionID != regionID {
            cachedStopSuggestions = []
            cachedStopSuggestionsQuery = ""
            cachedStopSuggestionsRegionID = nil
        }

        let limit = Self.maxCachedStopSuggestions
        let lookup = cachedStopLookup
        let debounce = cachedStopLookupDebounce
        let referenceLocation = application.locationService.currentLocation
        cachedStopLookupTask = Task { [weak self] in
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
                guard !Task.isCancelled else { return }
            }

            let matchingStops = await Task.detached(priority: .userInitiated) {
                lookup(stopCache, searchText, regionID, referenceLocation, limit)
            }.value

            guard !Task.isCancelled, let self else { return }
            guard
                self.lastQuery == searchText,
                self.lastScope.includesStops,
                self.application.currentRegion?.regionIdentifier == regionID
            else {
                return
            }

            self.cachedStopSuggestions = matchingStops
            self.cachedStopSuggestionsQuery = searchText
            self.cachedStopSuggestionsRegionID = regionID
            self.cachedStopLookupTask = nil
            self.searchModeObjects(text: self.lastQuery, scope: self.lastScope)
        }
    }

    private func buildCachedStopsSection() -> SearchListSection? {
        let rows = cachedStopSuggestions.map { stop in
            SearchListRow.stop(stop, application: application, kind: .searchResult(id: stop.id)) { [weak self] in
                guard let self else { return }
                self.delegate?.searchInteractor(self, showStop: stop)
            }
        }

        guard !rows.isEmpty else {
            return nil
        }

        return .init(id: .cachedStops, title: Strings.stops, content: rows)
    }

    private func buildRecentMapItemsSection() -> SearchListSection? {
        let recentItems = userDataStore.recentMapItems

        guard !recentItems.isEmpty else {
            return nil
        }

        var items: [SearchListRow] = mapPlacemarkItems(recentItems)

        // Add clear button at the end
        let clearButton: SearchListRow = .init(kind: .clearRecents, title: Strings.clearRecentSearches, icon: .system("trash")) { [weak self] in
            guard let self = self else { return }
            self.delegate?.searchInteractorClearRecentSearches(self)
        }

        items.append(clearButton)

        return .init(id: .recentMapItems, title: Strings.recentSearches, content: items)
    }

    // MARK: - Placemarks Section

    // swiftlint:disable:next function_body_length
    private func placemarkSearch(searchText: String, mapRect: MKMapRect) {
        guard
            searchText != lastSearchText,
            searchText.count >= Self.minimumPlaceQueryLength
        else {
            return
        }

        lastSearchText = searchText

        debounceTimer?.invalidate()
        debounceTimer = nil

        debounceTimer = Timer.scheduledMainActorTimer(
            withTimeInterval: debounceInterval,
            repeats: false
        ) { [weak self] in
            guard let self = self else { return }

            if let localSearch = self.localSearch {
                localSearch.cancel()
            }

            // Set loading state when search starts
            self.placemarkSearchState = .loading

            let searchRequest = MKLocalSearch.Request()
            searchRequest.naturalLanguageQuery = searchText
            // Use the current OBA region's service bounds instead of the visible map area
            // to constrain search results to the transit agency's coverage area, falling
            // back to the visible map area if no valid region bounds are set. Read once,
            // so the results are filtered below by the same region they were searched in.
            let currentRegion = self.application.currentRegion
            searchRequest.region = Self.placemarkSearchRegion(currentRegion: currentRegion, mapRect: mapRect)
            let search = MKLocalSearch(request: searchRequest)
            self.localSearch = search
            search.start { [weak self, weak search] response, error in
                Task { @MainActor [weak self, weak search] in
                    guard let self, let search, self.localSearch === search else { return }
                    if let error {
                        if (error as? URLError)?.code == .cancelled {
                            return
                        }
                        self.placemarkSearchState = .error(error)
                        return
                    }

                    guard let response else {
                        let unknownError = NSError(domain: "SearchInteractor", code: -1, userInfo: [NSLocalizedDescriptionKey: "Local search response is nil"])
                        self.placemarkSearchState = .error(unknownError)
                        return
                    }

                    let filteredItems = Self.filterPlacemarks(response.mapItems, in: currentRegion)

                    if filteredItems.isEmpty {
                        self.placemarkSearchState = .noResults
                    } else {
                        self.cachedPlacemarks = filteredItems
                        self.placemarkSearchState = .success
                    }
                }
            }
        }
    }

    /// Resolves the `MKCoordinateRegion` for a placemark search, preferring valid `currentRegion` bounds
    /// and falling back to `mapRect` (or world) when the region has empty or invalid bounds.
    static func placemarkSearchRegion(currentRegion: Region?, mapRect: MKMapRect) -> MKCoordinateRegion {
        MKCoordinateRegion(LaunchMapCamera.safeSearchRect(for: currentRegion, fallback: mapRect))
    }

    /// Filters placemark search results to `currentRegion` only when its bounds are valid.
    static func filterPlacemarks(_ mapItems: [MKMapItem], in currentRegion: Region?) -> [MKMapItem] {
        guard let currentRegion, LaunchMapCamera.isValidRegion(currentRegion) else {
            return mapItems
        }
        return mapItems.filter { mapItem in
            guard let location = mapItem.placemark.location else { return false }
            return currentRegion.contains(location: location)
        }
    }

    private func buildPlacemarksSection() -> SearchListSection? {
        let sectionTitle = OBALoc("search_controller.placemarks.header", value: "Results", comment: "Placemark search header")

        var items: [SearchListRow] = []

        switch placemarkSearchState {
        case .idle:
            return nil

        case .loading:
            items = [
                .init(
                    kind: .loading,
                    title: OBALoc("search_controller.placemarks.loading", value: "Searching for places...", comment: "Loading message for placemark search"),
                    icon: .system("magnifyingglass")
                )
            ]
        case .error(let error):
            let classified = ErrorClassifier.classify(error, regionName: application.currentRegionName)
            let icon = systemImageForError(classified)
            let errorMessage = classified.localizedDescription
            items = [SearchListRow(
                kind: .error(errorMessage, systemImage: icon),
                title: errorMessage,
                subtitle: OBALoc("search_controller.placemarks.error_retry", value: "Tap to retry", comment: "Subtitle on search error row prompting the user to retry."),
                icon: .system(icon),
                action: { [weak self] in self?.retryPlacemarkSearch() }
            )]

        case .noResults:
            items = [
                .init(
                    kind: .noResults,
                    title: OBALoc("search_controller.placemarks.no_results", value: "No results found", comment: "No results message for placemark search"),
                    icon: .system("magnifyingglass")
                )
            ]

        case .success:
            items = mapPlacemarkItems(cachedPlacemarks)
        }

        return .init(id: .placemarks, title: sectionTitle, content: items)
    }

    private func retryPlacemarkSearch() {
        lastSearchText = ""
        searchModeObjects(text: lastQuery, scope: lastScope)
    }

    private func systemImageForError(_ error: Error) -> String {
        guard let apiError = error as? APIError else {
            return "exclamationmark.triangle"
        }
        switch apiError {
        case .networkFailure, .cellularDataRestricted:
            return "wifi.slash"
        case .captivePortal:
            return "wifi.exclamationmark"
        case .serverError, .serverUnavailable:
            return "server.rack"
        default:
            return "exclamationmark.triangle"
        }
    }

    // MARK: - Private/Quick Search

    private func quickSearchLabel(prefix: String, searchText: String) -> NSAttributedString {
        let string = NSMutableAttributedString(string: "\(prefix) ")
        let boldFont = UIFont.preferredFont(forTextStyle: .body).bold
        let boldSearchText = NSAttributedString(string: searchText, attributes: [.font: boldFont])
        string.append(boldSearchText)

        return string
    }

    private func quickSearchPresentation(for searchType: SearchType) -> (prefix: String, icon: UIImage) {
        switch searchType {
        case .route:
            return (OBALoc("search_interactor.quick_search.route_prefix", value: "Route:", comment: "Quick search prefix for Route."), Icons.route)
        case .address:
            return (OBALoc("search_interactor.quick_search.address_prefix", value: "Address:", comment: "Quick search prefix for Address."), Icons.place)
        case .stopNumber:
            return (OBALoc("search_interactor.quick_search.stop_prefix", value: "Stop:", comment: "Quick search prefix for Stop."), Icons.stop)
        case .vehicleID:
            return (OBALoc("search_interactor.quick_search.vehicle_prefix", value: "Vehicle:", comment: "Quick search prefix for Vehicle."), Icons.busTransport)
        }
    }

    private func quickSearchSection(searchText: String, scope: SearchScope) -> SearchListSection? {
        let includeVehicle = delegate?.isVehicleSearchAvailable ?? false
        let items = scope.quickSearchTypes(includeVehicle: includeVehicle).map { searchType in
            let (prefix, icon) = quickSearchPresentation(for: searchType)
            return SearchListRow(
                kind: .quickSearch(searchType),
                attributedTitle: quickSearchLabel(prefix: prefix, searchText: searchText),
                icon: .uiImage(icon),
                accessory: .disclosureIndicator,
                action: { [weak self] in
                    let request = SearchRequest(query: searchText, type: searchType)
                    self?.delegate?.performSearch(request: request)
                }
            )
        }

        guard !items.isEmpty else {
            return nil
        }

        return .init(
            id: .quickSearch,
            title: OBALoc("search_controller.quick_search.header", value: "Quick Search", comment: "Quick Search section header in search"),
            content: items
        )
    }

    // MARK: - Helpers

    private func mapPlacemarkItems(_ items: [MKMapItem]) -> [SearchListRow] {
        items.compactMap { [weak self] mapItem -> SearchListRow? in
            guard let self else { return nil }
            guard let title = mapItem.name ?? mapItem.placemark.title, !title.isEmpty else { return nil }
            return SearchListRow(
                kind: .placemark(mapItem),
                title: title,
                subtitle: SearchListRow.subtitleForMapItem(self.application, mapItem),
                icon: SearchListRow.systemImageForMapItem(mapItem),
                accessory: .none
            ) { [weak self] in
                self?.delegate?.showMapItem(mapItem)
            }
        }
    }

}

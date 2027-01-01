//
//  SavedRouteDepartures.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Observation
import OBAKitCore

/// Loads the next departures of the saved routes in one Bookmarks list, each
/// from the stop nearest the rider in either direction.
///
/// It polls only between `start()` and `stop()`: while the list is on screen and
/// its Routes section is expanded. Without a usable location it asks for nothing.
@MainActor
@Observable
final class SavedRouteDepartures: NSObject, RegionsServiceDelegate {

    /// One stop's departures, on every route.
    private struct StopDepartures {
        var departures: [ArrivalDeparture] = []
        /// When they were saved, if the device is offline.
        var savedAt: Date?
        var loadedAt = Date.distantPast
        var hasFailed = false
    }

    /// The fix the stops were chosen by.
    private var origin: CLLocation?
    /// By `SavedRoute.id`. A route that's too far away, or over `stopLimit`, isn't here.
    private var chosenStops: [SavedRoute.ID: [SavedRouteStop]] = [:]
    /// Only for the chosen stops, so a stop never shows times from an earlier visit.
    private var departuresByStop: [StopID: StopDepartures] = [:]
    private var failedRoutes: Set<SavedRoute.ID> = []
    /// Routes whose stops have come while the nearest routes aren't known yet, or
    /// nil when no route has to wait; see `loadMissingRoutes(using:)`.
    private var unrankedRoutes: Set<SavedRoute.ID>?

    @ObservationIgnored private(set) var lastRefreshFailed = false

    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private(set) var isLoading = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// The current region's bookmarked stops, which `bookmarkLoader` loads.
    @ObservationIgnored private var bookmarkedStopIDs: Set<StopID> = []
    @ObservationIgnored private var requestedStopIDs: Set<StopID> = []

    @ObservationIgnored private let application: Application
    @ObservationIgnored private let savedRoutes: SavedRoutesModel
    @ObservationIgnored private let bookmarkLoader: BookmarkDataLoader
    @ObservationIgnored private let networkPathPolicy: NetworkPathPolicy
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date

    /// Stops asked about in one refresh. The nearest routes come first, and the
    /// rest show no times.
    static let stopLimit = 16
    /// How long routes wait for each other's stops when there may not be room for
    /// all of them. Then those that came go ahead, so one slow answer can't keep
    /// every row empty.
    static let longestRankingWait: Duration = .seconds(3)
    /// How old a fix can be when stops are first chosen.
    static let maximumFixAge: TimeInterval = 5 * 60
    /// How much newer a fix has to be to choose stops again before the next
    /// refresh, as when the rider comes back to the app somewhere else.
    static let staleFixAge: TimeInterval = 2 * 60
    /// How old a stop's times can get when refreshes fail, or when the rider
    /// comes back to the list, before the row stops showing them.
    static let maximumDeparturesAge: TimeInterval = 2 * 60

    /// - Parameter bookmarkLoader: The list's own.
    init(
        application: Application,
        bookmarkLoader: BookmarkDataLoader,
        networkPathPolicy: NetworkPathPolicy? = nil,
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping () -> Date = { Date() }
    ) {
        self.application = application
        self.savedRoutes = application.savedRoutes
        self.bookmarkLoader = bookmarkLoader
        self.networkPathPolicy = networkPathPolicy ?? application.networkPathPolicy
        self.clock = clock
        self.now = now
        super.init()
        application.regionsService.addDelegate(self)
    }

    isolated deinit {
        application.regionsService.removeDelegate(self)
        stop()
    }

    // MARK: - Polling

    func start() {
        guard !isRunning else { return }
        isRunning = true
        beginPolling()
    }

    func stop() {
        isRunning = false
        isLoading = false
        lastRefreshFailed = false
        unrankedRoutes = nil
        pollTask?.cancel()
        loadTask?.cancel()
    }

    /// For pull to refresh. Does nothing while stopped.
    func refreshAndWait() async {
        guard isRunning else { return }
        await beginPolling().value
    }

    /// Slower only in Low Data Mode. The phone's other lists of departures don't
    /// slow down on cellular either, where a rider walking to a stop usually is.
    private var refreshInterval: Duration {
        let isConstrained = networkPathPolicy.currentConstraints.isConstrained
        return NetworkPathPolicy.scaledInterval(
            baseInterval: .seconds(30),
            isLowPower: false,
            constraints: NetworkPathConstraints(isConstrained: isConstrained)
        )
    }

    @discardableResult
    private func beginPolling() -> Task<Void, Never> {
        pollTask?.cancel()
        let firstLoad = beginLoading()
        pollTask = Task { [weak self, clock] in
            await firstLoad.value
            while let interval = self?.refreshInterval {
                try? await clock.sleep(for: interval)
                guard !Task.isCancelled, let load = self?.beginLoading() else { return }
                await load.value
            }
        }
        return firstLoad
    }

    private func beginLoading() -> Task<Void, Never> {
        loadTask?.cancel()
        isLoading = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.load()
        }
        loadTask = task
        return task
    }

    /// Every write below comes after a check that this load wasn't cancelled, so
    /// one that was retired can't leave its results behind.
    private func load() async {
        guard !Task.isCancelled else { return }
        lastRefreshFailed = false
        requestedStopIDs = []
        chooseStops()

        if origin != nil, let apiService = application.apiService {
            let nearestFirst = chosenStops.values.joined().sorted { $0.distance < $1.distance }
            await loadDepartures(at: nearestFirst, limit: BookmarkDataLoader.savedStopLoadLimit, using: apiService)
            await loadMissingRoutes(using: apiService)
        }

        guard !Task.isCancelled else { return }
        isLoading = false
        // A first fix can arrive while this ran without one.
        locationChanged()
    }

    /// What takes one of the turns in `loadMissingRoutes(using:)`. Neither case has
    /// more than one request running.
    private enum Turn {
        /// A route's stops, then their departures.
        case route(SavedRoute)
        case departures(SavedRouteStop)
    }

    /// The stops of routes not looked up yet, then their departures, in four turns
    /// at a time. When there may be more stops than `stopLimit`, the nearest
    /// routes come first instead of the first to answer.
    private func loadMissingRoutes(using apiService: RESTAPIService) async {
        let missing = savedRoutes.routes.filter { savedRoutes.stopsForRoutes[$0.id] == nil }
        guard !missing.isEmpty else { return }

        let needsRanking = savedRoutes.routes.count * SavedRouteStop.directionLimit > Self.stopLimit
        if needsRanking { unrankedRoutes = [] }
        let rankingWait = needsRanking ? Task { [clock] in _ = try? await clock.sleep(for: Self.longestRankingWait) } : nil

        // Each child says whether it held a turn.
        await withTaskGroup(of: Bool.self) { group in
            var waiting = missing.map(Turn.route)[...]
            var freeTurns = BookmarkDataLoader.savedStopLoadLimit
            func fillTurns() {
                while freeTurns > 0, let turn = waiting.popFirst() {
                    freeTurns -= 1
                    group.addTask { await self.take(turn, using: apiService); return true }
                }
            }

            if let rankingWait {
                group.addTask { await rankingWait.value; return false }
            }
            fillTurns()
            for await heldTurn in group {
                guard !Task.isCancelled else {
                    rankingWait?.cancel()
                    continue
                }
                if heldTurn {
                    freeTurns += 1
                } else {
                    waiting = chooseUnrankedRoutes().map(Turn.departures) + waiting
                }
                fillTurns()
                // Every route has answered, so there's nothing left to wait for.
                if freeTurns == BookmarkDataLoader.savedStopLoadLimit { rankingWait?.cancel() }
            }
        }
    }

    private func take(_ turn: Turn, using apiService: RESTAPIService) async {
        switch turn {
        case .route(let savedRoute): await load(savedRoute, using: apiService)
        case .departures(let stop): await loadDepartures(at: [stop], limit: 1, using: apiService)
        }
    }

    /// Gives the routes that waited their stops, and returns those, nearest route first.
    private func chooseUnrankedRoutes() -> [SavedRouteStop] {
        guard let unranked = unrankedRoutes else { return [] }
        unrankedRoutes = nil
        let ranked = nearestFirst(savedRoutes.routes.filter { unranked.contains($0.id) })
        for route in ranked { choose(route.stops, for: route.savedRoute) }
        takeBookmarkDepartures()
        return ranked.flatMap { chosenStops[$0.savedRoute.id] ?? [] }
    }

    private func load(_ savedRoute: SavedRoute, using apiService: RESTAPIService) async {
        do {
            try await savedRoutes.loadStops(for: savedRoute, using: apiService)
        } catch {
            guard !Task.isCancelled else { return }
            Logger.error("Couldn't load the stops of saved route \(savedRoute.route.id): \(error.localizedDescription)")
            failedRoutes.insert(savedRoute.id)
            lastRefreshFailed = true
            return
        }
        guard !Task.isCancelled else { return }
        failedRoutes.remove(savedRoute.id)
        guard unrankedRoutes == nil else {
            unrankedRoutes?.insert(savedRoute.id)
            return
        }
        choose(nearestStops(on: savedRoute), for: savedRoute)
        takeBookmarkDepartures()
        await loadDepartures(at: chosenStops[savedRoute.id] ?? [], limit: 1, using: apiService)
    }

    private func loadDepartures(at stops: [SavedRouteStop], limit: Int, using apiService: RESTAPIService) async {
        let requests = stops.map(\.stop.id)
            .filter { !bookmarkedStopIDs.contains($0) && requestedStopIDs.insert($0).inserted }
            .map { BookmarkArrivalsRequest(stopID: $0) }
        guard !requests.isEmpty else { return }

        // No timetables: a rider on the move passes a new stop every minute, and
        // each would cost another request.
        let loader = BookmarkArrivalsLoader(savedArrivals: application.savedArrivals, savesTimetables: false)
        let results = BookmarkDataLoader.arrivals(atOnce: [], inTurn: requests, limit: limit, loader: loader, apiService: apiService)
        for await (stopID, result) in results {
            guard !Task.isCancelled else { return }
            record(result, at: stopID)
        }
    }

    private func record(_ result: Result<[ArrivalDeparture], any Error>, at stopID: StopID) {
        switch result {
        case .success(let departures):
            departuresByStop[stopID] = StopDepartures(departures: departures, loadedAt: now())
        case .failure(let error as APIError) where error.indicatesMissingStop:
            departuresByStop[stopID] = StopDepartures(loadedAt: now())
        case .failure(let saved as SavedArrivalsFallback):
            departuresByStop[stopID] = StopDepartures(departures: saved.arrivals, savedAt: saved.savedAt, loadedAt: now())
            lastRefreshFailed = true
        case .failure(let error):
            Logger.error("Couldn't load departures at stop \(stopID) for a saved route: \(error.localizedDescription)")
            recordFailure(at: stopID)
        }
    }

    private func recordFailure(at stopID: StopID) {
        lastRefreshFailed = true
        let last = departuresByStop[stopID] ?? StopDepartures()
        let departures = last.savedAt == nil && isRecent(last) ? last.departures : []
        departuresByStop[stopID] = StopDepartures(departures: departures, loadedAt: last.loadedAt, hasFailed: true)
    }

    private func isRecent(_ known: StopDepartures) -> Bool {
        now().timeIntervalSince(known.loadedAt) <= Self.maximumDeparturesAge
    }

    // MARK: - Bookmarked stops

    /// Copies what the list's bookmarks loaded for the stops they share with the
    /// routes. Call it when `bookmarkLoader` reports an update or a finished batch.
    func takeBookmarkDepartures() {
        for stopID in bookmarkedStopIDs.intersection(chosenStopIDs) {
            if bookmarkLoader.fetchFailed(forStopID: stopID) {
                recordFailure(at: stopID)
                continue
            }
            // The loader keeps a stop's departures however long the list is closed.
            let savedAt = bookmarkLoader.savedArrivalsDate(forStopID: stopID)
            guard let loadedAt = savedAt == nil ? bookmarkLoader.fetchDate(forStopID: stopID) : now() else { continue }
            let known = StopDepartures(departures: bookmarkLoader.departures(forStopID: stopID), savedAt: savedAt, loadedAt: loadedAt)
            if isRecent(known) { departuresByStop[stopID] = known }
        }
    }

    // MARK: - Choosing stops

    /// Stops are chosen when a refresh starts, so a moving rider's fixes don't
    /// each cost requests. This only starts one early for the first usable fix,
    /// or for one that replaces a fix older than `staleFixAge`.
    func locationChanged() {
        guard isRunning else { return }
        guard application.locationService.isLocationUseAuthorized else {
            guard origin != nil else { return }
            loadTask?.cancel()
            isLoading = false
            forgetEverything()
            return
        }
        guard !isLoading, let fix = usableFix else { return }
        if let origin, fix.timestamp.timeIntervalSince(origin.timestamp) <= Self.staleFixAge { return }
        beginPolling()
    }

    /// The rider's location, when it's good enough to pick a stop by. Reading it
    /// never asks for permission. The fix already in use stays good however old
    /// it gets: a rider who sits still may bring no newer one.
    private var usableFix: CLLocation? {
        let locationService = application.locationService
        guard locationService.isLocationUseAuthorized,
              let fix = locationService.currentLocation,
              (0...kCLLocationAccuracyHundredMeters).contains(fix.horizontalAccuracy),
              fix.timestamp == origin?.timestamp || now().timeIntervalSince(fix.timestamp) <= Self.maximumFixAge
        else { return nil }
        return fix
    }

    private func chooseStops() {
        if let fix = usableFix {
            origin = fix
        } else if let origin, !application.locationService.isLocationUseAuthorized || now().timeIntervalSince(origin.timestamp) > Self.maximumFixAge {
            self.origin = nil
        }

        let regionID = application.currentRegion?.regionIdentifier
        bookmarkedStopIDs = Set(application.userDataStore.bookmarks.filter { $0.regionIdentifier == regionID }.map(\.stopID))

        let ranked = nearestFirst(savedRoutes.routes)
        chosenStops = [:]
        unrankedRoutes = nil
        for route in ranked { choose(route.stops, for: route.savedRoute) }

        let chosenStopIDs = chosenStopIDs
        departuresByStop = departuresByStop
            .filter { chosenStopIDs.contains($0.key) && ($0.value.hasFailed || isRecent($0.value)) }
            .mapValues { isRecent($0) ? $0 : StopDepartures(loadedAt: $0.loadedAt, hasFailed: true) }
        takeBookmarkDepartures()
    }

    private var chosenStopIDs: Set<StopID> {
        Set(chosenStops.values.joined().map(\.stop.id))
    }

    private func nearestStops(on savedRoute: SavedRoute) -> [SavedRouteStop] {
        guard let origin, let route = savedRoutes.stopsForRoutes[savedRoute.id] else { return [] }
        return SavedRouteStop.nearest(on: route, to: origin, keeping: chosenStops[savedRoute.id] ?? [])
    }

    private static func distance(to stops: [SavedRouteStop]) -> CLLocationDistance {
        stops.map(\.distance).min() ?? .infinity
    }

    private func nearestFirst(_ routes: [SavedRoute]) -> [(savedRoute: SavedRoute, stops: [SavedRouteStop])] {
        routes
            .map { (savedRoute: $0, stops: nearestStops(on: $0)) }
            .sorted { Self.distance(to: $0.stops) < Self.distance(to: $1.stops) }
    }

    /// Gives the row `stops`, unless asking about them would go over `stopLimit`.
    private func choose(_ stops: [SavedRouteStop], for savedRoute: SavedRoute) {
        let asked = chosenStopIDs.union(stops.map(\.stop.id)).subtracting(bookmarkedStopIDs)
        guard !stops.isEmpty, asked.count <= Self.stopLimit else { return }
        chosenStops[savedRoute.id] = stops
    }

    private func forgetEverything() {
        origin = nil
        chosenStops = [:]
        departuresByStop = [:]
        failedRoutes = []
        unrankedRoutes = nil
    }

    // MARK: - RegionsServiceDelegate

    func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        loadTask?.cancel()
        forgetEverything()
        // The load is a task of its own, so it starts once every other delegate
        // has moved to the new region.
        if isRunning { beginPolling() }
    }
}

// MARK: - What a row shows

extension SavedRouteDepartures {

    /// Nil when there's nothing to add to the row: no usable location, or no
    /// stop near enough.
    ///
    /// Worked out each time the row is drawn. The minutes depend on the clock as
    /// well as on what was loaded, so a row that only redrew for new departures
    /// would stand still between refreshes.
    func content(for savedRoute: SavedRoute, at date: Date) -> SavedRouteContent? {
        guard origin != nil else { return nil }
        guard savedRoutes.stopsForRoutes[savedRoute.id] != nil, unrankedRoutes?.contains(savedRoute.id) != true else {
            let hasFailed = failedRoutes.contains(savedRoute.id)
            return SavedRouteContent(lines: [], statusText: hasFailed ? Self.failedText : Self.loadingText, savedText: nil)
        }
        guard let stops = chosenStops[savedRoute.id] else { return nil }

        let savedAt = stops.compactMap { departuresByStop[$0.stop.id]?.savedAt }.min()
        return SavedRouteContent(
            lines: stops.compactMap { line(for: $0, on: savedRoute, at: date) },
            statusText: nil,
            savedText: savedAt.map { application.formatters.savedArrivalsText(savedAt: $0, isShowingTimetable: false) }
        )
    }

    /// Nil offline once the saved departures have left: "No upcoming departures"
    /// would claim more than saved data can.
    private func line(for stop: SavedRouteStop, on savedRoute: SavedRoute, at date: Date) -> SavedRouteLine? {
        let known = departuresByStop[stop.stop.id]
        let (departures, hasUnmatched) = upcoming(known?.departures ?? [], for: stop, on: savedRoute, at: date)

        let userData = application.userDataStore
        let walk = WalkTimeInfo.compute(from: origin, to: stop.stop.location, speedMetersPerSecond: userData.effectiveTravelVelocityMetersPerSecond)
        func isMissed(_ departure: ArrivalDeparture) -> Bool {
            guard let walk else { return false }
            return WalkTimeInfo.isMissed(minutesAway: departure.arrivalDepartureMinutes(from: date), walkMinutes: walk.walkMinutes)
        }

        var shown = Array(departures.prefix(1))
        if shown.contains(where: isMissed), let reachable = departures.first(where: { !isMissed($0) }) {
            shown.append(reachable)
        }

        var statusText: String?
        switch known {
        case _ where !shown.isEmpty: break
        case nil: statusText = Self.loadingText
        case let known? where known.hasFailed: statusText = Self.failedText
        case let known? where known.savedAt != nil: return nil
        default: statusText = hasUnmatched ? nil : BookmarkCardView.noDeparturesMessage(hasLoadedArrivalData: true)
        }

        return SavedRouteLine(
            id: stop.id,
            // The departure's own headsign: a trip that turns back early runs the
            // same direction but doesn't go as far.
            headsign: String.nilifyBlankValue(shown.last?.tripHeadsign) ?? String.nilifyBlankValue(stop.directionName),
            stopName: stop.stop.name,
            walkText: walk.map { (userData.bikeModeEnabled ? StopDirectionsPill.bike : .walk).text(for: $0) },
            times: shown.map { SavedRouteLine.Time($0, isMissed: isMissed($0), at: date, formatters: application.formatters) },
            statusText: statusText
        )
    }

    /// The departures a rider going `stop`'s way on this route can board, soonest
    /// first, and whether any others can't be told which way they go.
    private func upcoming(
        _ departures: [ArrivalDeparture],
        for stop: SavedRouteStop,
        on savedRoute: SavedRoute,
        at date: Date
    ) -> (departures: [ArrivalDeparture], hasUnmatched: Bool) {
        let directions = savedRoutes.stopsForRoutes[savedRoute.id]?.directions ?? []
        let matches = departures
            .filter { $0.routeID == savedRoute.route.id && $0.temporalState(at: date) != .past }
            .map { (departure: $0, direction: RouteVehicle.directionMatch(tripDirection: $0.trip?.direction, nextStopID: $0.stopID, in: directions)) }
        // The rider saved this route, so hiding it at one stop doesn't count here.
        let boardable = NextDeparturesLoader.boardable(
            matches.filter { $0.direction == .resolved(stop.directionID) }.map(\.departure),
            filter: application.effectiveArrivalDepartureFilter,
            preferences: StopPreferences(),
            stopRouteIDs: []
        )
        return (boardable.sorted { ($0.arrivalDepartureDate, $0.tripID) < ($1.arrivalDepartureDate, $1.tripID) }, matches.contains { $0.direction == .unknown })
    }

    private static var loadingText: String { BookmarkCardView.noDeparturesMessage(hasLoadedArrivalData: false) }
    private static var failedText: String { ErrorReport.Subject.arrivalTimes.title }
}

private extension SavedRouteLine.Time {
    init(_ departure: ArrivalDeparture, isMissed: Bool, at date: Date, formatters: Formatters) {
        self.init(
            text: formatters.shortFormattedTime(until: departure, now: date),
            status: DepartureStatus(arrivalDeparture: departure),
            isMissed: isMissed,
            spokenText: [
                formatters.explanation(from: departure, now: date),
                formatters.deviationLabel(for: departure, now: date),
                isMissed ? Strings.likelyMissedOnFoot : nil
            ].compactMap { $0 }.joined(separator: ", ")
        )
    }
}

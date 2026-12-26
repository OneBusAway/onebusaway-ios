//
//  RouteDirectionModel.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Observation

/// Drives the watch's route screen: one route in one direction at its nearest
/// few stops, polled every 30 seconds while the scene is active.
///
/// Starts from the Nearby list's snapshot, so the screen has departures the
/// moment it is pushed; the first poll replaces them. While polling it also
/// asks for a new fix as often as the Nearby list does, so the walk times keep
/// up with a rider on the way to the stop.
@MainActor
@Observable
public final class RouteDirectionModel {
    public typealias RegionProvider = @MainActor () -> Region?
    public typealias LocationRequester = NearbyRoutesModel.LocationRequester
    public typealias PowerStateProvider = NearbyRoutesModel.PowerStateProvider
    public typealias DirectionsLoader = @MainActor ([Stop], CLLocation, RESTAPIService) async throws -> [NearbyRouteDirection]

    /// A departure at the nearest stop, as the screen lists it.
    public struct DepartureRow: Identifiable {
        public let departure: ArrivalDeparture
        /// Leaves before the rider could walk to the stop.
        public let isMissed: Bool

        public var id: String { departure.id }
    }

    /// The nearest stop plus up to two "Also nearby": one request each per poll.
    public static let stopLimit = 3

    /// Departures listed for the nearest stop; later ones are noise on a watch.
    public static let departureLimit = 3

    /// How old the fix may be for its walk times to be shown: a rider who has
    /// set off since is closer to the stop than it says. A new fix normally
    /// lands well before this. It runs out when none comes, and in Low Power
    /// Mode, where the Nearby list also waits three minutes to ask.
    static let maximumFixAge: TimeInterval = 120

    /// The route, headsign, and stop set being shown. Header content; stays
    /// fixed between polls so the headsign cannot flicker. A new fix changes
    /// only its stops' distances.
    public private(set) var direction: NearbyRouteDirection
    /// The same route heading the other way, if any nearby stop serves it.
    public private(set) var opposite: NearbyRouteDirection?
    /// Live departures. Empty when the last good poll found nothing for this
    /// direction in the next 60 minutes.
    ///
    /// Nearest stop first as the snapshot had them, and in that order from then
    /// on: a new fix must not move a row from under the rider's finger. Walking
    /// straight to the nearest stop never makes another one nearer, so the order
    /// goes out of date only for a rider who heads somewhere else.
    public private(set) var stops: [RouteDirectionStop]
    public private(set) var updatedAt: Date
    /// A later poll failed; `stops` and `updatedAt` are the last good ones.
    public private(set) var stale = false

    /// Where the rider was last known to be.
    private var origin: CLLocation

    @ObservationIgnored private let snapshotDate: Date
    @ObservationIgnored private let apiService: RESTAPIService?
    @ObservationIgnored private let currentRegion: RegionProvider
    @ObservationIgnored private let locationRequester: LocationRequester
    @ObservationIgnored private let directionsLoader: DirectionsLoader
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let cadencePolicy: NearbyPollingCadencePolicy
    @ObservationIgnored private let powerStateProvider: PowerStateProvider
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var fixTask: Task<Void, Never>?

    /// - Parameters:
    ///   - origin: The fix the Nearby list was built around; stop distances and
    ///     walk times are measured from it until a newer one lands.
    ///   - apiService: The service that list came from. The stops belong to its
    ///     region, so polling stops once `currentRegion` is another one.
    ///   - locationRequester: Asks for one fix. No continuous updates.
    ///   - cadencePolicy: The Nearby list's; says how old a fix may get before
    ///     `locationRequester` is asked for another.
    public init(
        origin: CLLocation,
        direction: NearbyRouteDirection,
        opposite: NearbyRouteDirection?,
        snapshotDate: Date,
        apiService: RESTAPIService?,
        currentRegion: @escaping RegionProvider,
        locationRequester: @escaping LocationRequester,
        directionsLoader: @escaping DirectionsLoader = { stops, origin, apiService in
            try await NearbyRoutesLoader().directions(at: stops, origin: origin, using: apiService)
        },
        interval: Duration = .seconds(30),
        cadencePolicy: NearbyPollingCadencePolicy = .standard,
        powerStateProvider: @escaping PowerStateProvider = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.origin = origin
        self.direction = direction
        self.opposite = opposite
        self.stops = Array(direction.stops.prefix(Self.stopLimit))
        self.updatedAt = snapshotDate
        self.snapshotDate = snapshotDate
        self.apiService = apiService
        self.currentRegion = currentRegion
        self.locationRequester = locationRequester
        self.directionsLoader = directionsLoader
        self.interval = interval
        self.cadencePolicy = cadencePolicy
        self.powerStateProvider = powerStateProvider
        self.clock = clock
    }

    private var isCurrentRegionDifferent: Bool {
        guard let currentRegion = currentRegion(), let apiService else { return false }
        if let serviceRegionID = apiService.regionIdentifier {
            return currentRegion.regionIdentifier != serviceRegionID
        }
        var currentComponents = URLComponents(url: currentRegion.OBABaseURL, resolvingAgainstBaseURL: false)
        currentComponents?.query = nil
        var serviceComponents = URLComponents(url: apiService.baseURL, resolvingAgainstBaseURL: false)
        serviceComponents?.query = nil
        return currentComponents?.url != serviceComponents?.url
    }

    public func startPolling() {
        guard pollTask == nil else { return }
        guard let apiService, !isCurrentRegionDifferent else {
            stale = true
            return
        }

        let polledStops = direction.stops.prefix(Self.stopLimit).map(\.stop)
        let key = direction.key
        pollTask = Task { [weak self, directionsLoader, interval, clock] in
            // Counted from the request, so one that fails isn't repeated any
            // sooner than the Nearby list would.
            var sinceFixRequest: Duration?
            while !Task.isCancelled {
                guard let self, !self.isCurrentRegionDifferent else {
                    self?.stale = true
                    return
                }
                if self.isFixDue(sinceRequest: sinceFixRequest) {
                    self.requestFix()
                    sinceFixRequest = .zero
                }

                let result: Result<[NearbyRouteDirection], Error>
                do {
                    result = .success(try await directionsLoader(polledStops, self.origin, apiService))
                } catch {
                    result = .failure(error)
                }
                guard !Task.isCancelled else { return }
                guard !self.isCurrentRegionDifferent else {
                    self.stale = true
                    return
                }
                self.apply(result, for: key)

                do {
                    try await clock.sleep(for: interval)
                } catch {
                    return
                }
                sinceFixRequest = sinceFixRequest.map { $0 + interval }
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        fixTask?.cancel()
        fixTask = nil
    }

    /// Shows the opposite direction in place, from the Nearby snapshot, and
    /// polls its stops instead.
    public func switchDirection() {
        guard let opposite else { return }
        stopPolling()
        self.opposite = direction
        direction = opposite
        stops = Array(opposite.stops.prefix(Self.stopLimit))
        updatedAt = snapshotDate
        stale = false
        startPolling()
    }

    private func apply(_ result: Result<[NearbyRouteDirection], Error>, for key: RouteDirectionKey) {
        // A poll that started before `switchDirection` is for the old key.
        guard key == direction.key else { return }
        switch result {
        case .success(let directions):
            let found = directions.first { $0.key == key }?.stops ?? []
            stops = direction.stops.compactMap { known in
                // Measured again, for a fix that landed while this was loading.
                found.first { $0.id == known.id }?.measured(from: origin)
            }
            updatedAt = Date()
            stale = false
        case .failure:
            stale = true
        }
    }

    // MARK: - Location

    private func isFixDue(sinceRequest: Duration?) -> Bool {
        let maximumAge = cadencePolicy.interval(isLowPower: powerStateProvider(), isOffline: false)
        guard fixTask == nil, .seconds(Date().timeIntervalSince(origin.timestamp)) > maximumAge else { return false }
        return sinceRequest.map { $0 >= maximumAge } ?? true
    }

    /// In a task of its own, so departures never wait for the fix or fail with
    /// it. A request that fails changes nothing: the walk times last until the
    /// old fix runs out.
    private func requestFix() {
        fixTask = Task { [weak self, locationRequester] in
            let fix = try? await locationRequester()
            // Cancelled by `stopPolling`, which `switchDirection` also calls.
            guard let self, !Task.isCancelled else { return }
            self.fixTask = nil
            if let fix { self.use(fix) }
        }
    }

    /// Measures everything on screen from `fix`, in one go. A coarse or cached
    /// one is ignored, whatever state the old one is in: its distances would be
    /// worse, and it could show no walk time either.
    private func use(_ fix: CLLocation) {
        guard !isCurrentRegionDifferent, isUsable(fix, at: Date()), fix.timestamp > origin.timestamp else { return }
        origin = fix
        direction = direction.measured(from: fix)
        opposite = opposite?.measured(from: fix)
        stops = stops.map { $0.measured(from: fix) }
    }

    /// As accurate as Nearby asks for, and recent enough to say how long the
    /// walk is. An approximate fix is off by kilometers.
    private func isUsable(_ fix: CLLocation, at now: Date) -> Bool {
        (0...kCLLocationAccuracyHundredMeters).contains(fix.horizontalAccuracy)
            && now.timeIntervalSince(fix.timestamp) <= Self.maximumFixAge
    }

    // MARK: - Walking to the stop

    /// The walk from the fix to `stop`, by the rule the phone's stop page uses.
    /// At the default walking speed: the phone's setting isn't synced here.
    ///
    /// `nil` at the stop itself, and when the fix is too old or too coarse to
    /// say. The screen then shows the distance alone and fades nothing.
    public func walk(to stop: Stop, at now: Date) -> WalkTimeInfo? {
        guard isUsable(origin, at: now) else { return nil }
        return WalkTimeInfo.compute(
            from: origin,
            to: stop.location,
            speedMetersPerSecond: WalkingSpeed.defaultMetersPerSecond
        )
    }

    /// Whether `departure` leaves before the rider could walk to `stop`.
    /// Never on a guess: `false` without a walk time.
    public func isMissed(_ departure: ArrivalDeparture, at stop: Stop, now: Date) -> Bool {
        guard let walk = walk(to: stop, at: now) else { return false }
        return WalkTimeInfo.isMissed(minutesAway: departure.arrivalDepartureMinutes(from: now), walkMinutes: walk.walkMinutes)
    }

    /// Stops with at least one departure still to come, in distance order.
    public func stopsWithUpcomingDepartures(at now: Date) -> [RouteDirectionStop] {
        stops.compactMap { entry in
            let upcoming = entry.departures.filter { $0.arrivalDepartureDate >= now }
            guard !upcoming.isEmpty else { return nil }
            return RouteDirectionStop(stop: entry.stop, distance: entry.distance, departures: upcoming)
        }
    }

    /// The nearest stop's next departures, at most `departureLimit`. When all of
    /// those leave too soon, the last one makes way for the first the rider can
    /// catch: on a frequent route a long walk would otherwise fill the screen
    /// with buses already lost.
    public func departureRows(at now: Date) -> [DepartureRow] {
        guard let nearest = stopsWithUpcomingDepartures(at: now).first else { return [] }
        let rows = nearest.departures.map {
            DepartureRow(departure: $0, isMissed: isMissed($0, at: nearest.stop, now: now))
        }
        let next = rows.prefix(Self.departureLimit)
        guard next.allSatisfy(\.isMissed), let catchable = rows.first(where: { !$0.isMissed }) else {
            return Array(next)
        }
        return next.dropLast() + [catchable]
    }

    /// When the walk changes the screen between polls: a departure slips out of
    /// reach, or the fix gets too old. A second past each boundary, the step
    /// `TripCountdownFormatStyle` takes, so a row fades as its countdown drops.
    /// Starts with the fix's own date, so a timeline always has a current entry.
    public var walkChangeDates: [Date] {
        let expiry = origin.timestamp.addingTimeInterval(Self.maximumFixAge)
        let missed = stops.flatMap { stop -> [Date] in
            guard let walk = walk(to: stop.stop, at: origin.timestamp) else { return [] }
            return stop.departures.map { $0.arrivalDepartureDate.addingTimeInterval(TimeInterval(-60 * walk.walkMinutes)) }
        }
        let changes = missed.filter { $0 < expiry } + [expiry]
        let departures = stops.flatMap { $0.departures.map(\.arrivalDepartureDate) }
        return Set([origin.timestamp] + (changes + departures).map { $0.addingTimeInterval(1) }).sorted()
    }
}

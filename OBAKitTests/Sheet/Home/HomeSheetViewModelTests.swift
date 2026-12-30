//
//  HomeSheetViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class HomeSheetViewModelTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    /// The sections of the rider's own content. Explore follows any of them
    /// wherever the region has a feature to offer, which the test region may.
    @MainActor
    private func contentSections(_ viewModel: HomeSheetViewModel) -> [HomeSheetSection] {
        viewModel.visibleSections.filter { $0 != .explore }
    }

    @MainActor
    private func makeViewModel(application: Application) -> HomeSheetViewModel {
        HomeSheetViewModel(
            application: application,
            stopsObserver: MapStopsObserver(application: application)
        )
    }

    /// With no data at all, every section is omitted — the view renders the
    /// all-empty state rather than three empty headers.
    @Test @MainActor
    func `Visible sections is empty when every section is empty`() {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let viewModel = makeViewModel(application: application)

        #expect(viewModel.visibleSections.isEmpty)
    }

    /// An empty earlier section does not promote a later one — order is fixed.
    @Test @MainActor
    func `Visible sections keeps a fixed order when an earlier section is empty`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let stops = try Fixtures.loadSomeStops()

        // Seed recents only — nearby stays empty (no map settle) and bookmarks
        // stay empty (none stored).
        let stop = try #require(stops.first)
        // Production stops receive regionIdentifier from RESTAPIResponse.loadReferences;
        // fixture stops bypass that path, so we assign it here to match production state.
        stop.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        let viewModel = makeViewModel(application: application)
        viewModel.activate()

        #expect(contentSections(viewModel) == [.recent])
    }

    /// Both populated sections appear, nearby-before-recent order intact.
    @Test @MainActor
    func `Visible sections lists nearby before recent`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let stops = try Fixtures.loadSomeStops()
        let stop = try #require(stops.first)
        // Production stops receive regionIdentifier from RESTAPIResponse.loadReferences;
        // fixture stops bypass that path, so we assign it here to match production state.
        stop.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        let observer = MapStopsObserver(application: application)
        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        await application.mapRegionManager.requestStops(in: region)
        observer.updateViewport(region)

        let viewModel = HomeSheetViewModel(application: application, stopsObserver: observer)
        viewModel.activate()

        #expect(contentSections(viewModel) == [.nearby, .recent])
    }

    /// Nearby and recent both cap at the shared limit when composed through the
    /// view model, each given more than `itemLimit` to work with.
    ///
    /// The bookmarks section's cap is covered by
    /// `HomeSectionModelTests.Bookmarks section selects by sort order up to the limit`,
    /// which also pins the sort the cap is applied after.
    @Test @MainActor
    func `Nearby and recent sections cap at the shared section limit`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let stops = try Fixtures.loadSomeStops()
        for stop in stops.prefix(HomeSheetSection.itemLimit + 3) {
            // Production stops receive regionIdentifier from RESTAPIResponse.loadReferences;
            // fixture stops bypass that path, so we assign it here to match production state.
            stop.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
            application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)
        }

        let observer = MapStopsObserver(application: application)
        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        await application.mapRegionManager.requestStops(in: region)
        observer.updateViewport(region)
        try #require(observer.stops.count > HomeSheetSection.itemLimit)

        let viewModel = HomeSheetViewModel(application: application, stopsObserver: observer)
        viewModel.activate()

        #expect(viewModel.recent.stops.count == HomeSheetSection.itemLimit)
        #expect(viewModel.nearby.stops.count == HomeSheetSection.itemLimit)
    }

    /// A section's own content change has to redraw that section, and nothing
    /// else on the sheet.
    ///
    /// The list reads `visibleSections`, which has to stay as it was: with the
    /// Recent section already on screen, viewing another stop changes only what
    /// the section shows. `HomeSheetViewTests` has the same on screen.
    @Test @MainActor
    func `A section content change reaches that section and not the list`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let stops = try Fixtures.loadSomeStops()

        // One recent stop, so the Recent section is already visible and the
        // second one can't flip `visibleSections`.
        let first = try #require(stops.first)
        first.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
        application.userDataStore.addRecentStop(first, region: Fixtures.pugetSoundRegion)

        let viewModel = makeViewModel(application: application)
        viewModel.activate()
        try #require(contentSections(viewModel) == [.recent])

        let section = ObservedChangeCounter { _ = viewModel.recent.stops }
        let list = ObservedChangeCounter { _ = (viewModel.visibleSections, viewModel.showsEmptyState) }

        // A second stop is viewed — exactly what happens when a stacked
        // `.stopDetails` sheet records a recent and is then dismissed.
        let second = try #require(stops.dropFirst().first)
        second.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
        application.userDataStore.addRecentStop(second, region: Fixtures.pugetSoundRegion)
        viewModel.activate()

        // The model saw it...
        #expect(viewModel.recent.stops.first?.id == second.id)
        #expect(contentSections(viewModel) == [.recent], "Precondition: visibility must not have changed")
        // ...so its section must have been given a reason to re-read it, alone.
        #expect(section.count == 1, "A section content change did not reach its section")
        #expect(list.count == 0, "A section content change reached the list")
    }

    /// The list hears of a section coming or going the moment its rows do, so
    /// it never shows a header with nothing under it.
    @Test @MainActor
    func `A section comes and goes with its rows`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let viewModel = makeViewModel(application: application)
        #expect(viewModel.visibleSections.isEmpty)
        let list = ObservedChangeCounter { _ = viewModel.visibleSections }

        _ = try seedAlarm(id: "1", application: application)
        viewModel.alarms.reload()
        #expect(contentSections(viewModel) == [.alarms])
        #expect(list.count == 1)

        viewModel.alarms.reload(now: Date(timeIntervalSinceNow: 3600))
        #expect(viewModel.visibleSections.isEmpty)
        #expect(list.count == 2)
    }

    /// A departure is on its bookmark's card or in Nearby, never both, from the
    /// moment it's bookmarked.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Bookmarking a departure takes it out of Nearby`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        dataLoader.mock(data: try StopArrivalsFixture.upcomingData()) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        let observer = MapStopsObserver(application: application)
        let viewModel = HomeSheetViewModel(application: application, stopsObserver: observer)
        viewModel.nearbyDepartures.isVisible = true
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: Array(try Fixtures.loadSomeStops().prefix(1)))
        func listed() -> [TripBookmarkKey] {
            viewModel.nearbyDepartures.rows.compactMap(\.departure).map { TripBookmarkKey(arrivalDeparture: $0.arrivalDeparture) }
        }
        await poll(until: { listed().count > 1 }, "Nearby never listed its departures")

        let departure = try #require(viewModel.nearbyDepartures.rows.first?.departure?.arrivalDeparture)
        let bookmark = try #require(Bookmark(
            name: "Bookmark",
            regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier,
            arrivalDeparture: departure,
            destinationStop: nil
        ))
        application.userDataStore.add(bookmark, to: nil)

        await poll(until: { viewModel.bookmarks.rows.map(\.id) == [bookmark.id] }, "The bookmark never got a card")
        let bookmarked = TripBookmarkKey(arrivalDeparture: departure)
        await poll(until: { !listed().contains(bookmarked) }, "Nearby still lists the bookmarked departure")
        #expect(!listed().isEmpty)
    }

    /// The model's observation holds the section models, and must end with it.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `The home sheet's model and its sections are freed together`() async {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let observer = MapStopsObserver(application: application)
        weak var weakModel: HomeSheetViewModel?
        weak var weakNearby: HomeNearbyStopsSectionModel?
        weak var weakBookmarks: HomeBookmarksSectionModel?

        do {
            let viewModel = HomeSheetViewModel(application: application, stopsObserver: observer)
            weakModel = viewModel
            weakNearby = viewModel.nearby
            weakBookmarks = viewModel.bookmarks
            // Once more round the observation, past the values it starts with.
            observer.reset()
            await poll(until: { viewModel.hasLoadedInitialContent }, "the settle never reached the model")
        }

        await poll(until: { weakModel == nil }, "the observation kept the model alive")
        await poll(until: { weakNearby == nil && weakBookmarks == nil }, "the observation kept the sections alive")
    }

    /// The all-empty state is held back until the map has settled once.
    ///
    /// Recents and bookmarks are read from the store in the section models'
    /// initializers, so they're accurate at first body evaluation; nearby isn't,
    /// because it has nothing until the map settles. Without this gate a cold
    /// open with nothing saved paints "Nothing Here Yet" for a frame or two and
    /// then replaces it with the nearby stops.
    @Test @MainActor
    func `Initial content is withheld until the map settles`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let observer = MapStopsObserver(application: application)
        let viewModel = HomeSheetViewModel(application: application, stopsObserver: observer)

        #expect(viewModel.visibleSections.isEmpty)
        #expect(viewModel.hasLoadedInitialContent == false, "Nearby has not had its chance yet")

        observer.updateViewport(MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        ))

        await poll(until: { viewModel.hasLoadedInitialContent }, "the settle never released the empty state")
    }

    /// "Nothing Here Yet" must not flash before the stops a first settle brings:
    /// the flag that allows it follows them, whichever the map reports first.
    @Test(arguments: [true, false]) @MainActor
    func `A first settle that brings stops never shows the empty state`(stopsArriveFirst: Bool) async throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let observer = MapStopsObserver(application: application)
        let viewModel = HomeSheetViewModel(application: application, stopsObserver: observer)
        // Read again just before each change, so this sees every state the sheet
        // could draw between two of them.
        var seen: [(hasLoaded: Bool, sections: [HomeSheetSection])] = []
        let changes = ObservedChangeCounter {
            seen.append((hasLoaded: viewModel.hasLoadedInitialContent, sections: viewModel.visibleSections))
        }

        let stops = try Fixtures.loadSomeStops()
        let center = try #require(stops.first?.coordinate)
        let region = MKCoordinateRegion(center: center, latitudinalMeters: 5000, longitudinalMeters: 5000)
        if stopsArriveFirst {
            observer.mapRegionManager(application.mapRegionManager, stopsUpdated: stops)
            observer.updateViewport(region)
        } else {
            observer.updateViewport(region)
            observer.mapRegionManager(application.mapRegionManager, stopsUpdated: stops)
        }

        await poll(
            until: { viewModel.hasLoadedInitialContent && viewModel.visibleSections.contains(.nearby) },
            "the settle and its stops never reached the home sheet"
        )
        try #require(changes.count >= 2, "Precondition: the stops and the settle are separate changes")
        let emptyStates = seen.filter { $0.hasLoaded && $0.sections.isEmpty }.count
        #expect(emptyStates == 0)
    }

    /// A map parked at region-level zoom settles through `reset()`, never
    /// `updateViewport(_:)` — and that is exactly a case where the empty state is
    /// the right answer, so it has to open the gate too.
    @Test @MainActor
    func `A zoomed out settle also releases the empty state`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let observer = MapStopsObserver(application: application)
        let viewModel = HomeSheetViewModel(application: application, stopsObserver: observer)
        #expect(viewModel.hasLoadedInitialContent == false)

        observer.reset()

        await poll(until: { viewModel.hasLoadedInitialContent }, "the settle never released the empty state")
        #expect(viewModel.visibleSections.isEmpty, "Precondition: this is the all-empty case")
    }

    /// Two activations in quick succession issue one bookmark fetch.
    @Test @MainActor
    func `Activate twice in quick succession fetches bookmarks once`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        // A saved stop fetches its departures too.
        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        let stops = try Fixtures.loadSomeStops()

        let bookmark = Bookmark(
            name: "Bookmark",
            regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier,
            stop: try #require(stops.first)
        )
        application.userDataStore.add(bookmark, to: nil)

        let viewModel = makeViewModel(application: application)
        let start = Date()

        #expect(viewModel.bookmarks.loadIfNeeded(now: start))
        #expect(viewModel.bookmarks.loadIfNeeded(now: start.addingTimeInterval(2)) == false)
    }

    /// Alarms are on Home, first: each counts down to a bus the rider means to
    /// catch. They show without anything else on the sheet.
    @Test @MainActor
    func `An alarm puts an Alarms section first on home, without recent stops`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let alarm = try seedAlarm(id: "1", application: application)

        let viewModel = makeViewModel(application: application)

        #expect(viewModel.alarms.alarms.map(\.id) == [alarm.url])
        #expect(viewModel.visibleSections.first == .alarms)
    }

    /// Without a deep link there is no trip to open, and once its trip has
    /// passed an alarm has nothing left to do.
    @Test @MainActor
    func `Home lists only the alarms still due that open a trip`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let alarm = try seedAlarm(id: "1", application: application)
        application.userDataStore.add(alarm: try Fixtures.loadAlarm(id: "2"))

        let model = HomeAlarmsSectionModel(application: application)
        #expect(model.alarms.map(\.id) == [alarm.url])

        model.reload(now: Date(timeIntervalSinceNow: 3600))
        #expect(model.alarms.isEmpty)
    }

    /// Home re-reads the store every 30 seconds and each time it comes back.
    @Test @MainActor
    func `Reading the same alarms again changes nothing`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        _ = try seedAlarm(id: "1", application: application)
        let model = HomeAlarmsSectionModel(application: application)
        let changes = ObservedChangeCounter { _ = model.alarms }

        model.reload()
        #expect(changes.count == 0)

        _ = try seedAlarm(id: "2", application: application)
        model.reload()
        #expect(changes.count == 1)
    }

    /// The UIKit map lists recent high-severity agency alerts above nearby
    /// stops. The panel showed none anywhere.
    @Test @MainActor
    func `A recent high-severity alert puts an alerts section under alarms on home`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let agency = try #require(agencies.first)
        var period = TransitRealtime_TimeRange()
        period.start = UInt64(Date().timeIntervalSince1970)
        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = agency.agencyID
        var transitAlert = TransitRealtime_Alert()
        transitAlert.severityLevel = .warning
        transitAlert.informedEntity = [entitySelector]
        transitAlert.activePeriod = [period]
        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = "test-recent-high-severity"
        feedEntity.alert = transitAlert
        application.alertsStore.insertAlerts([try AgencyAlert(feedEntity: feedEntity, agency: agency)])
        _ = try seedAlarm(id: "1", application: application)

        let viewModel = makeViewModel(application: application)

        #expect(viewModel.alerts.alerts.map(\.id) == ["test-recent-high-severity"])
        #expect(viewModel.visibleSections.prefix(2) == [.alarms, .alerts])
    }

    /// Bookmarks lead the stops: they are the one section the rider chose, and
    /// the only one that answers "when is my bus" without a tap. Only alarms,
    /// counting down, come before them.
    @Test @MainActor
    func `Alarms lead, bookmarks come before recent stops, and Explore last`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        // A saved stop fetches its departures too.
        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        let stop = try #require(try Fixtures.loadSomeStops().first)
        stop.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)
        application.userDataStore.add(
            Bookmark(name: "Home stop", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop),
            to: nil
        )
        _ = try seedAlarm(id: "1", application: application)

        let viewModel = makeViewModel(application: application)
        viewModel.activate()

        #expect(viewModel.visibleSections == [.alarms, .bookmarks, .recent, .explore])
    }

    /// Shortcuts to features aren't content: alone, they'd keep a first launch
    /// from ever saying "Nothing Here Yet".
    @Test @MainActor
    func `Explore does not show on its own`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))

        let viewModel = makeViewModel(application: application)
        viewModel.activate()

        #expect(!viewModel.visibleSections.contains(.explore))
    }

    // MARK: - Alarms

    /// An alarm the rider set, as the stop page stores one: due in ten minutes,
    /// with the deep link that reopens its trip.
    @MainActor
    private func seedAlarm(id: String, application: Application) throws -> Alarm {
        let alarm = try Fixtures.loadAlarm(id: id)
        alarm.set(tripDate: Date(timeIntervalSinceNow: 600), alarmOffset: 5)
        alarm.deepLink = ArrivalDepartureDeepLink(
            title: "Route 10 to Downtown",
            regionID: Fixtures.pugetSoundRegion.regionIdentifier,
            stopID: "1_75403",
            tripID: "trip_\(id)",
            serviceDate: Date(),
            stopSequence: 7,
            vehicleID: nil
        )
        application.userDataStore.add(alarm: alarm)
        return alarm
    }
}

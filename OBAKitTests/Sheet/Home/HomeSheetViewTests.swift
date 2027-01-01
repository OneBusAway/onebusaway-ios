//
//  HomeSheetViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// The home sheet on screen: how often it builds its model, and what a change to
/// one of its sections redraws.
@Suite(.serialized)
@MainActor
final class HomeSheetViewTests: OBATestCase {

    private var queue: OperationQueue!
    private var savedMeasurement: HomeCollapsedDetent.Measurements!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        // The hosted sheet writes its header's height here, for the whole process.
        savedMeasurement = HomeCollapsedDetent.measured.withLock { $0 }
    }

    isolated deinit {
        queue.cancelAllOperations()
        HomeCollapsedDetent.measured.withLock { [savedMeasurement] in $0 = savedMeasurement! }
    }

    /// Building the model reads the store and adds it to the app's services, and
    /// SwiftUI makes the view again whenever the panel around it redraws.
    @Test(.timeLimit(.minutes(1)))
    func `The home sheet builds its model once, however often the view is made`() async throws {
        let home = HostedHome(application: makeApplication(), scene: try testWindowScene())
        defer { home.close() }
        await poll(until: { home.rows.last == HomeSettingsItem.items(offersMore: true).count }, "The home sheet never drew")
        #expect(home.log.built.count == 1)

        for _ in 0..<3 {
            home.makeViewAgain()
        }

        #expect(home.log.built.count == 1)
    }

    /// The home sheet redrew whole for a change to any of its sections. Nearby
    /// stands in for the others here: it's the one section that reads the rider's
    /// location, once for each departure it draws, so a redraw shows in the reads.
    @Test(.timeLimit(.minutes(1)))
    func `A change in one section leaves the others undrawn`() async throws {
        let location = CountingLocationService(
            userDefaults: userDefaults,
            locationManager: MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        )
        let application = makeApplication(locationService: location)
        let stops = try Fixtures.loadSomeStops()
        try seedAlarm(id: "1", application: application)
        application.alertsStore.insertAlerts([try alert(id: "1")])
        application.userDataStore.add(Bookmark(name: "Home", regionIdentifier: pugetSoundRegionIdentifier, stop: stops[0]), to: nil)
        addRecentStop(stops[0], application: application)

        let home = HostedHome(application: application, scene: try testWindowScene())
        defer { home.close() }
        home.settleMap(at: stops[0], stops: stops)
        await poll(until: { home.model?.bookmarks.rows.first?.hasLoadedArrivalData == true }, "The bookmark never loaded")
        await poll(until: { home.model?.nearbyDepartures.rows.contains { $0.departure != nil } == true }, "Nearby never listed a departure")
        let model = try #require(home.model)
        // Each stop's departures arrive on their own, and redraw Nearby when they do.
        await model.nearbyDepartures.loadTask?.value
        try #require(model.visibleSections.prefix(5) == [.alarms, .alerts, .bookmarks, .nearby, .recent])
        await poll(until: { home.rows.prefix(5) == [1, 1, 1, model.nearbyDepartures.rows.count, 1] }, "The home sheet never drew its sections")
        await settle(home, location)
        let drawn = location.reads
        try #require(drawn > 0, "Precondition: Nearby reads the location as it draws")

        try seedAlarm(id: "2", application: application)
        model.alarms.reload()
        await poll(until: { home.rows.first == 2 }, "The new alarm was never drawn")
        await settle(home, location)
        #expect(location.reads == drawn, "An alarm redrew Nearby")

        application.alertsStore.insertAlerts([try alert(id: "2")])
        model.alerts.reload()
        await poll(until: { home.rows.dropFirst().first == 2 }, "The new alert was never drawn")
        await settle(home, location)
        #expect(location.reads == drawn, "An alert redrew Nearby")

        addRecentStop(stops[1], application: application)
        model.recent.reload()
        await poll(until: { home.rows.dropFirst(4).first == 2 }, "The new recent stop was never drawn")
        await settle(home, location)
        #expect(location.reads == drawn, "A recent stop redrew Nearby")

        model.bookmarks.togglePin(try #require(model.bookmarks.rows.first?.bookmark))
        await poll(until: { model.bookmarks.rows.first?.isPinned == true }, "The bookmark was never pinned")
        await settle(home, location)
        #expect(location.reads == drawn, "A bookmark redrew Nearby")

        // Nearby's own change does redraw it.
        model.nearbyDepartures.rebuildRows(now: Date(timeIntervalSinceNow: 60))
        await poll(until: { home.layout(); return location.reads > drawn }, "Nearby never redrew for its own rows")
    }

    // MARK: - Helpers

    /// Waits until the sheet has stopped redrawing Nearby.
    private func settle(_ home: HostedHome, _ location: CountingLocationService) async {
        var reads = -1
        var unchanged = 0
        await poll(until: {
            home.layout()
            unchanged = location.reads == reads ? unchanged + 1 : 0
            reads = location.reads
            return unchanged == 10
        }, "The home sheet never stopped redrawing")
    }

    private func makeApplication(locationService: LocationService? = nil) -> Application {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        if let arrivals = try? StopArrivalsFixture.upcomingData() {
            dataLoader.mock(data: arrivals) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        }
        // The rest of what an app on screen loads, which this suite has no use for.
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }
        return Application(config: makeAppConfig(
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService ?? LocationService(
                userDefaults: userDefaults,
                locationManager: MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
            ),
            bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"),
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name,
            retryPolicy: .disabled
        ))
    }

    private func addRecentStop(_ stop: Stop, application: Application) {
        stop.regionIdentifier = pugetSoundRegionIdentifier
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)
    }

    private func seedAlarm(id: String, application: Application) throws {
        let alarm = try Fixtures.loadAlarm(id: id)
        alarm.set(tripDate: Date(timeIntervalSinceNow: 600), alarmOffset: 5)
        alarm.deepLink = ArrivalDepartureDeepLink(
            title: "Route 10 to Downtown",
            regionID: pugetSoundRegionIdentifier,
            stopID: "1_75403",
            tripID: "trip_\(id)",
            serviceDate: Date(),
            stopSequence: 7,
            vehicleID: nil
        )
        application.userDataStore.add(alarm: alarm)
    }

    /// A recent high-severity alert for a whole agency, which Home lists.
    private func alert(id: String) throws -> AgencyAlert {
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
        feedEntity.id = id
        feedEntity.alert = transitAlert
        return try AgencyAlert(feedEntity: feedEntity, agency: agency)
    }
}

/// Counts the reads of the rider's location.
private final class CountingLocationService: LocationService {
    private(set) var reads = 0

    override var currentLocation: CLLocation? {
        reads += 1
        return super.currentLocation
    }
}

/// The home sheet in a window of its own, as the map panel makes it.
@MainActor
private final class HostedHome {
    /// The models the view has built. Apart from this class, which the view would
    /// otherwise keep alive.
    final class BuildLog {
        var built: [HomeSheetViewModel] = []
    }

    let log = BuildLog()
    var model: HomeSheetViewModel? { log.built.last }

    private let application: Application
    private let observer: MapStopsObserver
    /// Kept here because the environment holds it weakly.
    private let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
    private let host: UIHostingController<AnyView>
    private let window: UIWindow

    init(application: Application, scene: UIWindowScene) {
        self.application = application
        observer = MapStopsObserver(application: application)
        host = UIHostingController(rootView: AnyView(EmptyView()))
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = host
        window.isHidden = false
        makeViewAgain()
    }

    /// Hides the window, which also ends the view's poll.
    func close() {
        host.rootView = AnyView(EmptyView())
        layout()
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Makes the view anew in the same place, as the panel does each time it redraws.
    func makeViewAgain() {
        func buildModel(_ log: BuildLog, _ application: Application, _ observer: MapStopsObserver) -> HomeSheetViewModel {
            let model = HomeSheetViewModel(application: application, stopsObserver: observer)
            log.built.append(model)
            return model
        }
        let (log, application, observer) = (log, application, observer)
        host.rootView = AnyView(
            HomeSheetView(application: application, viewModel: buildModel(log, application, observer))
                .environmentObject(coordinator.environmentReference)
        )
        layout()
    }

    func settleMap(at stop: Stop, stops: [Stop]) {
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: stops)
        observer.updateViewport(MKCoordinateRegion(center: stop.coordinate, latitudinalMeters: 50_000, longitudinalMeters: 50_000))
    }

    /// Runs the views' pending updates, which a scene in the background may put off.
    func layout() {
        host.view.setNeedsLayout()
        window.layoutIfNeeded()
    }

    /// The rows in each section of Home's list.
    var rows: [Int] {
        layout()
        func descendants(of view: UIView) -> [UIView] {
            view.subviews + view.subviews.flatMap(descendants(of:))
        }
        guard let list = descendants(of: host.view).lazy.compactMap({ $0 as? UICollectionView }).first else { return [] }
        list.layoutIfNeeded()
        return (0..<list.numberOfSections).map { list.numberOfItems(inSection: $0) }
    }
}

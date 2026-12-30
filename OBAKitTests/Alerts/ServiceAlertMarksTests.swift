//
//  ServiceAlertMarksTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// The alert marks on saved stops, trip bookmarks and the route page, fed by
/// the agency alerts the store fetches: which rows they mark, what VoiceOver
/// hears, how the card makes room, and that a mark goes once its alert does.
@MainActor
@Suite(.serialized)
final class ServiceAlertMarksTests: OBATestCase {

    private let arrivalsFile = "arrivals-and-departures-for-stop-1_10914.json"
    // Stop 1_10914 and two of its routes, as the feed names them.
    private let stopID = "10914"
    private let route49 = "100447"
    private let route43 = "100223"

    private let queue = OperationQueue()
    private var window: UIWindow?
    private var formatters: Formatters!

    override init() async throws {
        try await super.init()
        formatters = Formatters(locale: Locale(identifier: "en_US"), calendar: Calendar(identifier: .gregorian), themeColors: ThemeColors.shared)
    }

    isolated deinit {
        queue.cancelAllOperations()
        window?.rootViewController = nil
        window?.isHidden = true
    }

    // MARK: - Helpers

    /// Everything the app asks the mock server for in these tests: stop
    /// 1_10914's arrivals (with none to come when `departures` is false),
    /// route 44's schedule and vehicles, and `alerts` as Metro's feed.
    private func stub(_ dataLoader: MockDataLoader, alerts: [TransitRealtime_FeedEntity], departures: Bool = true) throws {
        try AgencyAlertFeed.stub(dataLoader, alerts)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        dataLoader.mock(data: try arrivalsBody(departures: departures)) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop/") ?? false }
        dataLoader.mock(data: Fixtures.loadData(file: "schedule-for-route_1_100223.json")) { $0.url?.path.contains("/schedule-for-route/") ?? false }
        Fixtures.stubTripsForRoute(dataLoader: dataLoader)
        // An alert's page looks up the routes the alert names but doesn't describe.
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_agency_40.json")) { $0.url?.path.contains("/api/where/routes-for-agency/") ?? false }
    }

    private func arrivalsBody(departures: Bool) throws -> Data {
        let data = Fixtures.loadData(file: arrivalsFile)
        guard !departures else { return data }
        var root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var payload = try #require(root["data"] as? [String: Any])
        var entry = try #require(payload["entry"] as? [String: Any])
        entry["arrivalsAndDepartures"] = []
        payload["entry"] = entry
        root["data"] = payload
        return try JSONSerialization.data(withJSONObject: root)
    }

    private func makeApplication(_ dataLoader: MockDataLoader, alerts: [TransitRealtime_FeedEntity], departures: Bool = true) throws -> Application {
        try stub(dataLoader, alerts: alerts, departures: departures)
        return buildApplication(queue: queue, dataLoader: dataLoader)
    }

    /// Fetches the alerts the mock server has now, as the app does when it
    /// comes to the foreground, and waits until the store holds `ids`.
    private func fetchAlerts(_ application: Application, expecting ids: Set<String>) async {
        application.alertsStore.checkForUpdates()
        await poll(until: { Set(application.alertsStore.agencyAlerts.map(\.id)) == ids }, "The store never held \(ids)")
    }

    /// Serves `alerts` from now on, and fetches them.
    private func replaceAlerts(_ dataLoader: MockDataLoader, _ application: Application, with alerts: [TransitRealtime_FeedEntity], departures: Bool = true) async throws {
        var stubError: Error?
        dataLoader.replaceMappedResponses { staging in
            do { try self.stub(staging, alerts: alerts, departures: departures) } catch { stubError = error }
        }
        if let stubError { throw stubError }
        await fetchAlerts(application, expecting: Set(alerts.map(\.id)))
    }

    private func fixtureStop() throws -> Stop {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: arrivalsFile)
        return try #require(arrivals.arrivalsAndDepartures.first?.stop)
    }

    /// A route 49 trip bookmark at stop 1_10914.
    private func tripBookmark() throws -> Bookmark {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: arrivalsFile)
        let arrivalDeparture = try #require(arrivals.arrivalsAndDepartures.first)
        return try #require(Bookmark(name: "Route 49", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture))
    }

    private func savedStop() throws -> Bookmark {
        Bookmark(name: "Campus Pkwy", regionIdentifier: pugetSoundRegionIdentifier, stop: try fixtureStop())
    }

    private func rows(_ list: BookmarksViewModel) -> [BookmarkRowViewModel] {
        list.sections.flatMap(\.rows)
    }

    /// Each row's kind and alert IDs, as "trip:closed,detour".
    private func marks(_ rows: [BookmarkRowViewModel]) -> Set<String> {
        Set(rows.map { row -> String in
            let kind = row.isTripBookmark ? "trip" : "stop"
            let ids: [String] = row.serviceAlerts.map(\.id)
            return kind + ":" + ids.joined(separator: ",")
        })
    }

    // MARK: - Bookmark rows and cards

    @Test(.timeLimit(.minutes(1)))
    func `A trip bookmark's row and card are marked by its route at its stop, and not by another route there`() async throws {
        let alerts = [
            AgencyAlertFeed.entity("detour", title: "Route 49 detour", [.route(route49, at: stopID)]),
            AgencyAlertFeed.entity("other", title: "Route 43 detour", [.route(route43, at: stopID)])
        ]
        let dataLoader = MockDataLoader(testName: name)
        let application = try makeApplication(dataLoader, alerts: alerts)
        await fetchAlerts(application, expecting: ["detour", "other"])
        application.userDataStore.add(try tripBookmark(), to: nil)

        let list = BookmarksViewModel(application: application)
        await list.refreshAndWait()
        let home = HomeBookmarksSectionModel(application: application, limit: 4)

        #expect(rows(list).map { $0.serviceAlerts.map(\.id) } == [["detour"]])
        #expect(home.rows.map { $0.serviceAlerts.map(\.id) } == [["detour"]])
        #expect(rows(list).first?.serviceAlertsTitle == "Route 49 detour")
    }

    /// The stop page can't show an alert the server attaches only to
    /// departures when there are none, as at night, so the mark opens the
    /// alert from the store itself.
    @Test(.timeLimit(.minutes(1)))
    func `A saved stop with no departures is marked by its relocated stop, and opening the mark shows that alert`() async throws {
        let title = "Stop #10914 relocated"
        let dataLoader = MockDataLoader(testName: name)
        let application = try makeApplication(dataLoader, alerts: [AgencyAlertFeed.entity("relocated", title: title, [.stop(stopID)])], departures: false)
        await fetchAlerts(application, expecting: ["relocated"])
        application.userDataStore.add(try savedStop(), to: nil)

        let list = BookmarksViewModel(application: application)
        await list.refreshAndWait()
        let row = try #require(rows(list).first)
        #expect(row.hasLoadedArrivalData && row.upcomingArrivalDepartures.isEmpty)
        #expect(row.serviceAlertsTitle == title)

        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let handler = BookmarksSheetView.makeNavigationHandler(
            application: application,
            viewModel: list,
            actions: BookmarkActions(application: application),
            coordinator: coordinator,
            feedback: DataLoadFeedbackGenerator(application: application),
            onEdit: { _ in },
            onTrackFailure: {}
        )
        handler.showAlert(try #require(row.serviceAlerts.first))

        #expect(coordinator.stackedRoutes.last == .transitAlert(alertID: "relocated"))
        let page = try #require(makeFactory(application: application, coordinator: coordinator).transitAlertPage(alertID: "relocated"))
        #expect(page.modelForTesting.content.title == title)
    }

    @Test(.timeLimit(.minutes(1)))
    func `A saved stop's row leaves out the alerts of a route the rider hid there`() async throws {
        let alerts = [
            AgencyAlertFeed.entity("route49", title: "Route 49 detour", [.route(route49)]),
            AgencyAlertFeed.entity("route43", title: "Route 43 detour", [.route(route43, at: stopID)])
        ]
        let dataLoader = MockDataLoader(testName: name)
        let application = try makeApplication(dataLoader, alerts: alerts)
        await fetchAlerts(application, expecting: ["route49", "route43"])
        let stop = try fixtureStop()
        let region = try #require(application.currentRegion)
        application.stopPreferencesDataStore.set(stopPreferences: StopPreferences(sortType: .time, hiddenRoutes: ["1_\(route43)"]), stop: stop, region: region)
        application.userDataStore.add(try savedStop(), to: nil)

        let list = BookmarksViewModel(application: application)
        await list.refreshAndWait()

        #expect(rows(list).map { $0.serviceAlerts.map(\.id) } == [["route49"]])
    }

    /// Each row looks its alerts up again when the store's change, without
    /// waiting for its departures to.
    @Test(.timeLimit(.minutes(1)))
    func `An alert gone at the next fetch leaves the Bookmarks rows and the home cards`() async throws {
        let detour = AgencyAlertFeed.entity("detour", title: "Route 49 detour", [.route(route49)])
        let closed = AgencyAlertFeed.entity("closed", title: "Stop closed", [.stop(stopID)])
        let dataLoader = MockDataLoader(testName: name)
        let application = try makeApplication(dataLoader, alerts: [detour, closed])
        await fetchAlerts(application, expecting: ["detour", "closed"])
        application.userDataStore.add(try tripBookmark(), to: nil)
        application.userDataStore.add(try savedStop(), to: nil)

        let list = BookmarksViewModel(application: application)
        await list.refreshAndWait()
        let home = HomeBookmarksSectionModel(application: application, limit: 4)
        #expect(marks(rows(list)) == ["trip:closed,detour", "stop:closed,detour"])
        #expect(marks(home.rows) == ["trip:closed,detour", "stop:closed,detour"])

        try await replaceAlerts(dataLoader, application, with: [closed])

        await poll(until: { self.marks(self.rows(list)) == ["trip:closed", "stop:closed"] }, "The Bookmarks rows kept the ended alert")
        await poll(until: { self.marks(home.rows) == ["trip:closed", "stop:closed"] }, "The home cards kept the ended alert")
    }

    /// An agency can change an alert's words and keep its ID, and the store
    /// makes a new alert of it at each fetch: rows show, and open, the new one.
    @Test(.timeLimit(.minutes(1)))
    func `An alert rewritten under the same ID shows its new title in the Bookmarks rows and the home cards`() async throws {
        let before = "Route 49 detour on 15th Ave"
        let after = "Route 49 detour on Roosevelt Way"
        let dataLoader = MockDataLoader(testName: name)
        let application = try makeApplication(dataLoader, alerts: [AgencyAlertFeed.entity("detour", title: before, [.route(route49)])])
        await fetchAlerts(application, expecting: ["detour"])
        application.userDataStore.add(try tripBookmark(), to: nil)
        application.userDataStore.add(try savedStop(), to: nil)

        let list = BookmarksViewModel(application: application)
        await list.refreshAndWait()
        let home = HomeBookmarksSectionModel(application: application, limit: 4)
        #expect(titles(rows(list)) == [before])
        #expect(titles(home.rows) == [before])

        try await replaceAlerts(dataLoader, application, with: [AgencyAlertFeed.entity("detour", title: after, [.route(route49)])])
        await poll(until: { application.alertsStore.agencyAlerts.first?.displayTitle == after }, "The store kept the old text")

        await poll(until: { self.titles(self.rows(list)) == [after] }, "The Bookmarks rows kept the old text")
        await poll(until: { self.titles(home.rows) == [after] }, "The home cards kept the old text")
        let opened = try #require(rows(list).first?.serviceAlerts.first)
        #expect(opened === application.alertsStore.agencyAlerts.first)
    }

    /// Every row's alert titles, joined, once each.
    private func titles(_ rows: [BookmarkRowViewModel]) -> Set<String> {
        Set(rows.map { row -> String in
            let titles: [String] = row.serviceAlerts.map(\.displayTitle)
            return titles.joined(separator: ",")
        })
    }

    // MARK: - VoiceOver

    @Test func `VoiceOver hears a row's alerts once, after its departures: how many, and the first one's title`() throws {
        let alerts = try AgencyAlertFeed.alerts([
            AgencyAlertFeed.entity("closed", title: "Stop closed", [.stop(stopID)]),
            AgencyAlertFeed.entity("detour", title: "Route 49 detour", [.route(route49)])
        ])
        let bookmark = try tripBookmark()
        let base = "Route 49, departs in 5 min."

        let plain = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [], highlightedTripIDs: [])
        let one = plain.replacingServiceAlerts(Array(alerts.prefix(1)))
        let two = plain.replacingServiceAlerts(alerts)

        #expect(plain.accessibilityValue(base: base) == base)
        #expect(one.accessibilityValue(base: base) == "Route 49, departs in 5 min. Service Alert, Stop closed.")
        let spoken = two.accessibilityValue(base: "Route 49, departs in 5 min")
        #expect(spoken == "Route 49, departs in 5 min. 2 service alerts, Stop closed.")
        #expect(spoken.components(separatedBy: "2 service alerts").count == 2)
        #expect(one.accessibilityValue(base: nil) == "Service Alert, Stop closed.")
        // A title that ends a sentence itself gets no second full stop.
        let ended = try AgencyAlertFeed.alerts([AgencyAlertFeed.entity("ended", title: "Stop closed due to construction.", [.stop(stopID)])])
        #expect(plain.replacingServiceAlerts(ended).accessibilityValue(base: base) == "Route 49, departs in 5 min. Service Alert, Stop closed due to construction.")
        // The line under the departures says what the value's alert part does.
        #expect(two.serviceAlertsTitle == "2 service alerts")
    }

    // MARK: - Card layout

    private func cardHeight(_ row: BookmarkRowViewModel, typeSize: DynamicTypeSize, direction: LayoutDirection = .leftToRight) -> CGFloat {
        let view = HomeBookmarkCards(rows: [row], onSelect: { _ in }, onTogglePin: { _ in })
            .fixedSize(horizontal: false, vertical: true)
            .defaultAppStorage(userDefaults)
            .environment(\.obaFormatters, formatters)
            .environment(\.dynamicTypeSize, typeSize)
            .environment(\.layoutDirection, direction)
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 900)
        host.view.layoutIfNeeded()
        return host.sizeThatFits(in: CGSize(width: 390, height: 900)).height
    }

    /// The mark sits in the badge's row, so the departures keep their place.
    @Test func `A card's mark makes it no taller, at the default and the largest text size, and right to left`() throws {
        let alerts = try AgencyAlertFeed.alerts([AgencyAlertFeed.entity("closed", title: "Stop closed", [.stop(stopID)])])
        let bookmarks = try [tripBookmark(), savedStop()]
        for bookmark in bookmarks {
            let plain = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [], highlightedTripIDs: [], hasLoadedArrivalData: true)
            let marked = plain.replacingServiceAlerts(alerts)
            for typeSize in [DynamicTypeSize.large, .accessibility5] {
                for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                    #expect(cardHeight(marked, typeSize: typeSize, direction: direction) == cardHeight(plain, typeSize: typeSize, direction: direction))
                }
            }
        }
    }

    /// The badge is 32 points scaled with body text: about 26 at the smallest
    /// text size and 100 at the largest. The target is centred on its row where it can be, and
    /// moved up, never down, so it ends above the name and inside the card's
    /// 12-point padding.
    @Test func `A card's mark has a 44-point target that never reaches the name`() {
        let spacing: CGFloat = 8
        for rowHeight in stride(from: CGFloat(26), through: 100, by: 1) {
            let lift = BookmarkAlertMark.targetLift(rowHeight: rowHeight, spacingBelow: spacing)
            let top = rowHeight / 2 - GlassCircleMetrics.minimumTouchTarget / 2 - lift
            let bottom = top + GlassCircleMetrics.minimumTouchTarget
            #expect(lift >= 0)
            #expect(bottom <= rowHeight + spacing, "rowHeight \(rowHeight)")
            #expect(top >= -12, "rowHeight \(rowHeight)")
        }
        #expect(BookmarkAlertMark.targetLift(rowHeight: 32, spacingBelow: spacing) == 0)
    }

    /// The home sheet shows every card in one List row, and a List gives a
    /// `.contextMenu` anywhere in a row to the whole row: a long press on any
    /// card showed the first card's alerts, and Pin pinned the first card.
    /// SwiftUI fills in a menu's items only as it opens, so this checks where
    /// the menus are, and the simulator what they hold.
    @Test func `Each home card has a menu of its own, the row they share has none, and a card's mark takes its own touches`() throws {
        let alerts = try AgencyAlertFeed.alerts([
            AgencyAlertFeed.entity("first", title: "First card's alert", [.stop(stopID)]),
            AgencyAlertFeed.entity("second", title: "Second card's alert", [.route(route49)])
        ])
        let third = Bookmark(name: "Third card", regionIdentifier: pugetSoundRegionIdentifier, stop: try fixtureStop())
        let rows = [
            BookmarkRowViewModel(bookmark: try savedStop(), arrivalDepartures: [], highlightedTripIDs: [], hasLoadedArrivalData: true)
                .replacingServiceAlerts([alerts[0]]),
            BookmarkRowViewModel(bookmark: try tripBookmark(), arrivalDepartures: [], highlightedTripIDs: [], hasLoadedArrivalData: true)
                .replacingServiceAlerts([alerts[1]]),
            BookmarkRowViewModel(bookmark: third, arrivalDepartures: [], highlightedTripIDs: [], hasLoadedArrivalData: true)
        ]
        var opened: [String] = []
        let list = List {
            Section {
                HomeBookmarkCards(rows: rows, onSelect: { opened.append($0.name) }, onTogglePin: { _ in })
                    .listRowInsets(EdgeInsets())
            }
        }
        .defaultAppStorage(userDefaults)
        .environment(\.obaFormatters, formatters)
        let controller = UIHostingController(rootView: list)
        host(controller)
        let views = descendants(of: controller.view)

        // Each card is a button with a menu, and a tap on it opens its own bookmark.
        let cards = views.compactMap { $0 as? UIButton }
            .filter { $0.menu != nil }
            .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        #expect(cards.count == rows.count, "\(views.filter { !$0.interactions.isEmpty || $0 is UIControl }.map { type(of: $0) })")
        for card in cards {
            card.sendActions(for: .primaryActionTriggered)
        }
        #expect(opened == rows.map(\.name), "events: \(cards.map(\.allControlEvents.rawValue))")

        // The row the cards share offers no menu of its own, wherever the press.
        let collectionView = try #require(views.compactMap { $0 as? UICollectionView }.first)
        let item = IndexPath(item: 0, section: 0)
        let cell = try #require(collectionView.cellForItem(at: item))
        for x in stride(from: cell.frame.minX + 20, to: cell.frame.maxX, by: 60) {
            let point = CGPoint(x: x, y: cell.frame.midY)
            let rowMenu = collectionView.delegate?.collectionView?(collectionView, contextMenuConfigurationForItemsAt: [item], point: point)
            #expect((rowMenu ?? nil) == nil, "at \(point)")
        }

        // A touch on a mark, in the first two cards' top trailing corners,
        // reaches the mark, not the card, whose label takes every touch.
        let window = try #require(controller.view.window)
        for card in cards.prefix(2) {
            let frame = card.convert(card.bounds, to: nil)
            let mark = CGPoint(x: frame.maxX - HomeBookmarkCard.padding - 8, y: frame.minY + HomeBookmarkCard.padding + 16)
            let hit = try #require(window.hitTest(mark, with: nil))
            #expect(!hit.isDescendant(of: card), "\(type(of: hit)) at \(mark)")
        }
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    // MARK: - Route page

    private func listRows(in controller: UIViewController) -> [Int] {
        guard let collectionView = controller.view.nearestDescendantScrollView() as? UICollectionView else { return [] }
        collectionView.layoutIfNeeded()
        return (0..<collectionView.numberOfSections).map { collectionView.numberOfItems(inSection: $0) }
    }

    private func host(_ controller: UIViewController) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        controller.view.layoutIfNeeded()
    }

    /// Route 44's fixture has two directions of 32 stops: the picker, the
    /// alerts, Schedule, then the stops.
    @Test(.timeLimit(.minutes(1)))
    func `The route page lists the route's alerts above Schedule, and drops one once it has gone`() async throws {
        let whole = AgencyAlertFeed.entity("whole", title: "Route 44 snow routing", [.route("44")])
        let atStop = AgencyAlertFeed.entity("at-stop", title: "Stop #10914 closed", [.route("44", at: stopID)])
        let other = AgencyAlertFeed.entity("other", title: "Route 43 detour", [.route(route43)])
        let dataLoader = MockDataLoader(testName: name)
        let application = try makeApplication(dataLoader, alerts: [whole, atStop, other])
        await fetchAlerts(application, expecting: ["whole", "at-stop", "other"])

        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        let controller = RouteStopsViewController(application: application, stopsForRoute: stopsForRoute, delegate: nil)
        host(controller)
        await poll(until: { self.listRows(in: controller) == [1, 2, 1, 32] }, "The list never showed the route's two alerts")

        try await replaceAlerts(dataLoader, application, with: [atStop, other])
        await poll(until: { self.listRows(in: controller) == [1, 1, 1, 32] }, "The list kept the alert that had gone")

        try await replaceAlerts(dataLoader, application, with: [other])
        await poll(until: { self.listRows(in: controller) == [1, 1, 32] }, "The alerts section stayed with no alerts")
    }

    @Test(.timeLimit(.minutes(1)))
    func `An alert on the classic route page opens its page`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = try makeApplication(dataLoader, alerts: [AgencyAlertFeed.entity("whole", title: "Route 44 snow routing", [.route("44")])])
        await fetchAlerts(application, expecting: ["whole"])
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        let controller = RouteStopsViewController(application: application, stopsForRoute: stopsForRoute, delegate: nil)
        host(controller)

        let alert = try #require(application.alertsStore.alertIndex.alerts(forRoute: "1_44").first)
        controller.hostingController.rootView.onSelectAlert(alert)

        await poll(until: { controller.presentedViewController != nil }, "The alert presented nothing")
        let page = try #require(controller.presentedViewController as? UIHostingController<TransitAlertDetailView>)
        #expect(page.rootView.modelForTesting.content.title == "Route 44 snow routing")
    }

    // MARK: - Sheet factory

    private func makeFactory(application: Application, coordinator: SheetCoordinator<AppSheetRoute>) -> AppSheetViewFactory {
        AppSheetViewFactory(
            application: application,
            mapViewModel: MapViewModel(application: application),
            layersModel: MapPanelLayersModel(application: application),
            onPresentTrip: { _ in },
            onPresentVehicleTrip: { _ in },
            presentingController: { nil },
            coordinator: coordinator,
            searchDisplayModel: MapSearchDisplayModel(),
            stopsObserver: MapStopsObserver(application: application),
            tripPlannerMapDisplayModel: TripPlannerMapDisplayModel(),
            tripFocusMapDisplayModel: TripFocusMapDisplayModel(userLocation: { nil }),
            stopFocusMapDisplayModel: StopFocusMapDisplayModel(shapeCache: ShapeCache { _ in "" }, formatters: application.formatters),
            onDemandProbeController: OnDemandProbeController.make(application: application),
            tripSuggestions: TripSuggestionController(locationService: application.locationService, userDefaults: application.userDefaults, dataSource: { nil })
        )
    }
}

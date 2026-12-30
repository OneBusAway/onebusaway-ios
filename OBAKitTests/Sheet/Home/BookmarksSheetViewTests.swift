//
//  BookmarksSheetViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class BookmarksSheetViewTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private static let seedEpoch = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor
    private func seedBookmark(application: Application) throws -> Bookmark {
        let stops = try Fixtures.loadSomeStops()
        let stop = try #require(stops.first)
        let bookmark = Bookmark(
            name: "Bookmark",
            regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier,
            stop: stop,
            dateCreated: Self.seedEpoch
        )
        application.userDataStore.add(bookmark, to: nil)
        return bookmark
    }

    /// Builds the handler the sheet installs, with inert presentation callbacks.
    @MainActor
    private func makeHandler(
        application: Application,
        coordinator: SheetCoordinator<AppSheetRoute>
    ) -> BookmarksNavigationHandler {
        BookmarksSheetView.makeNavigationHandler(
            application: application,
            viewModel: BookmarksViewModel(application: application),
            actions: BookmarkActions(application: application),
            coordinator: coordinator,
            feedback: DataLoadFeedbackGenerator(application: application),
            onEdit: { _ in },
            onTrackFailure: { }
        )
    }

    /// A tapped bookmark stacks the stop details sheet on the coordinator —
    /// not a `viewRouter` push, which would open a UIKit stop page inside the
    /// sheet and diverge from every other row tap in the sheet system.
    @Test @MainActor func `Selecting a bookmark pushes stop details`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let bookmark = try seedBookmark(application: application)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)

        makeHandler(application: application, coordinator: coordinator)
            .selectBookmark(bookmark)

        #expect(coordinator.stackedRoutes == [.stopDetails(stopID: bookmark.stopID)])
    }

    @Test
    func `Selecting a trip bookmark donates its next departures after navigation`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures-for-stop-1_10914.json")
        let arrival = try #require(arrivals.arrivalsAndDepartures.first)
        let bookmark = try #require(Bookmark(name: "Library", regionIdentifier: 1, arrivalDeparture: arrival))
        application.userDataStore.add(bookmark, to: nil)
        let donor = FakeIntentDonor()
        application.intentDonor = donor
        application.bookmarkIntentDonations = BookmarkIntentDonations(
            store: application.userDataStore, userDefaults: application.userDefaults,
            regionID: { 1 }, donor: { donor }
        )
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)

        makeHandler(application: application, coordinator: coordinator).selectBookmark(bookmark)

        #expect(coordinator.stackedRoutes == [.stopDetails(stopID: bookmark.stopID)])
        #expect(donor.nextDepartures.count == 1)
        #expect(donor.nextDepartures.first?.id == bookmark.id)
    }

    @Test @MainActor func `Selecting a home bookmark card donates its next departures`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures-for-stop-1_10914.json")
        let arrival = try #require(arrivals.arrivalsAndDepartures.first)
        let bookmark = try #require(Bookmark(name: "Library", regionIdentifier: 1, arrivalDeparture: arrival))
        application.userDataStore.add(bookmark, to: nil)
        let donor = FakeIntentDonor()
        application.intentDonor = donor
        application.bookmarkIntentDonations = BookmarkIntentDonations(
            store: application.userDataStore,
            userDefaults: application.userDefaults,
            regionID: { Fixtures.pugetSoundRegion.regionIdentifier },
            donor: { donor }
        )
        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: arrivals.arrivalsAndDepartures,
            highlightedTripIDs: []
        )
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)

        HomeSheetView.makeBookmarkSelectionHandler(application: application, coordinator: coordinator)(row)

        #expect(coordinator.stackedRoutes == [.stopDetails(stopID: bookmark.stopID)])
        #expect(donor.nextDepartures.map(\.id) == [bookmark.id])
    }

    /// Pinning from the sheet writes through to the store, which is what the
    /// home sheet's bookmarks preview reads.
    @Test @MainActor func `Toggling a pin writes through to the store`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let bookmark = try seedBookmark(application: application)
        try #require(!bookmark.isPinned)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)

        let handler = makeHandler(application: application, coordinator: coordinator)
        handler.togglePin(bookmark)

        let stored = try #require(application.userDataStore.bookmarks.first { $0.id == bookmark.id })
        #expect(stored.isPinned)

        handler.togglePin(stored)
        let unpinned = try #require(application.userDataStore.bookmarks.first { $0.id == bookmark.id })
        #expect(!unpinned.isPinned)
    }

    @Test @MainActor func `Toggling a pin updates the sheet view model sections`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let bookmark = try seedBookmark(application: application)
        let viewModel = BookmarksViewModel(application: application)
        viewModel.rebuildSections()
        try #require(viewModel.sections.first?.rows.first?.isPinned == false)

        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let handler = BookmarksSheetView.makeNavigationHandler(
            application: application,
            viewModel: viewModel,
            actions: BookmarkActions(application: application),
            coordinator: coordinator,
            feedback: DataLoadFeedbackGenerator(application: application),
            onEdit: { _ in },
            onTrackFailure: {}
        )

        handler.togglePin(bookmark)
        #expect(viewModel.sections.first?.rows.first?.isPinned == true)

        let updatedBookmark = try #require(viewModel.sections.first?.rows.first?.bookmark)
        handler.togglePin(updatedBookmark)
        #expect(viewModel.sections.first?.rows.first?.isPinned == false)
    }

    /// Deleting removes the bookmark from the store.
    @Test @MainActor func `Deleting a bookmark removes it from the store`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let bookmark = try seedBookmark(application: application)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)

        makeHandler(application: application, coordinator: coordinator)
            .deleteBookmark(bookmark)

        #expect(!application.userDataStore.bookmarks.contains { $0.id == bookmark.id })
    }

    /// Editing routes to the presentation callback the sheet supplies rather
    /// than presenting anything itself.
    @Test @MainActor func `Editing a bookmark calls the presentation callback`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let bookmark = try seedBookmark(application: application)
        var edited: Bookmark?

        let handler = BookmarksSheetView.makeNavigationHandler(
            application: application,
            viewModel: BookmarksViewModel(application: application),
            actions: BookmarkActions(application: application),
            coordinator: SheetCoordinator<AppSheetRoute>(root: .home),
            feedback: DataLoadFeedbackGenerator(application: application),
            onEdit: { edited = $0 },
            onTrackFailure: { }
        )
        handler.editBookmark(bookmark)

        #expect(edited?.id == bookmark.id)
    }

    /// Tracking a bookmark with no loaded arrivals can't start an activity, so
    /// the failure callback fires and the sheet can raise its alert.
    @Test @MainActor func `Track failure calls the failure callback`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let bookmark = try seedBookmark(application: application)
        var failed = false

        let handler = BookmarksSheetView.makeNavigationHandler(
            application: application,
            viewModel: BookmarksViewModel(application: application),
            actions: BookmarkActions(application: application),
            coordinator: SheetCoordinator<AppSheetRoute>(root: .home),
            feedback: DataLoadFeedbackGenerator(application: application),
            onEdit: { _ in },
            onTrackFailure: { failed = true }
        )
        handler.trackBookmark(bookmark)

        #expect(failed)
    }

    // MARK: - Manage Bookmarks and Groups

    /// Reordering bookmarks and editing groups uses the native SwiftUI
    /// `ManageBookmarksSheetModel` with synchronized Groups/Bookmarks tabs.
    @Test @MainActor func `ManageBookmarksSheetModel switches tabs, commits edits, and closes`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let bookmark = try seedBookmark(application: application)
        var changes = 0
        var closes = 0
        let model = ManageBookmarksSheetModel(
            application: application,
            onChange: { changes += 1 },
            onClose: { closes += 1 }
        )

        #expect(model.selectedTab == .bookmarks)

        // Blank bookmark name is restored when switching away to Groups.
        if case .bookmark(let editable)? = model.bookmarksViewModel.rows.first(where: {
            if case .bookmark(let b) = $0 { return b.id == bookmark.id }
            return false
        }) {
            editable.name = "   "
        }
        model.switchTab(to: .groups)
        #expect(model.selectedTab == .groups)
        let restored = try #require(application.userDataStore.findBookmark(id: bookmark.id))
        #expect(!restored.name.trimmingCharacters(in: .whitespaces).isEmpty)

        // Adding a group draft and switching back to Bookmarks commits the group.
        model.groupsViewModel.drafts = [ManageGroupsViewModel.GroupDraft(id: UUID(), name: "Commute")]
        model.switchTab(to: .bookmarks)
        #expect(model.selectedTab == .bookmarks)
        #expect(application.userDataStore.bookmarkGroups.map(\.name) == ["Commute"])

        model.close()
        #expect(changes == 1)
        #expect(closes == 1)
    }

    @Test @MainActor func `BookmarkEditorSheetView saves changes and renders across AX1 to AX3`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let bookmark = try seedBookmark(application: application)
        var finished = 0

        let editor = BookmarkEditorSheetView(application: application, bookmark: bookmark) {
            finished += 1
        }

        for size: DynamicTypeSize in [.accessibility1, .accessibility2, .accessibility3] {
            let render = try HostedRender(editor.environment(\.dynamicTypeSize, size), size: CGSize(width: 402, height: 874))
            #expect(render.width > 0 && render.height > 0)
        }

        editor.save()
        #expect(finished == 1)
    }

    @Test @MainActor func `ManageBookmarksSheetView renders across AX1 to AX3`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        _ = try seedBookmark(application: application)

        let manager = ManageBookmarksSheetView(application: application, onChange: {}, onClose: {})

        for size: DynamicTypeSize in [.accessibility1, .accessibility2, .accessibility3] {
            let render = try HostedRender(manager.environment(\.dynamicTypeSize, size), size: CGSize(width: 402, height: 874))
            #expect(render.width > 0 && render.height > 0)
        }
    }

    /// Toggling a bookmark pin from the sheet writes to the store, which triggers
    /// a widget refresh that must reload widget timelines.
    @Test @MainActor func `Toggling pin from sheet reloads widget`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let bookmark = try seedBookmark(application: application)
        var reloadedKinds: [String] = []
        let refresher = BookmarkWidgetRefresher(reloadKind: { reloadedKinds.append($0) })

        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let handler = makeHandler(application: application, coordinator: coordinator)
        handler.togglePin(bookmark)

        await drainMainActor()

        #expect(reloadedKinds == WidgetKinds.timelineKinds)
        withExtendedLifetime(refresher) {}
    }

    @Test @MainActor func `Refresh prepares feedback before awaiting completion`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        // A trip bookmark makes the refresh fetch arrivals, so the timeline
        // shows where the refresh's own work falls among the feedback calls.
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDeparture = try #require(stopArrivals.arrivalsAndDepartures.first)
        application.userDataStore.add(
            try #require(Bookmark(name: "Route 49", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, arrivalDeparture: arrivalDeparture)),
            to: nil
        )
        let timeline = RefreshTimeline()
        dataLoader.mock(
            data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        ) { request in
            guard request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false else { return false }
            timeline.record("arrivals request")
            return true
        }

        let viewModel = BookmarksViewModel(application: application)
        let selectionSpy = RefreshSelectionFeedbackSpy(timeline: timeline)
        let notificationSpy = RefreshNotificationFeedbackSpy(timeline: timeline)
        let feedback = DataLoadFeedbackGenerator(
            userDefaults: userDefaults,
            makeSelectionFeedback: { selectionSpy },
            makeNotificationFeedback: { notificationSpy }
        )

        let handler = BookmarksSheetView.makeNavigationHandler(
            application: application,
            viewModel: viewModel,
            actions: BookmarkActions(application: application),
            coordinator: SheetCoordinator<AppSheetRoute>(root: .home),
            feedback: feedback,
            onEdit: { _ in },
            onTrackFailure: {}
        )

        await handler.refresh()

        #expect(timeline.entries == ["selection prepare", "notification prepare", "arrivals request", "selection changed"])
        #expect(selectionSpy.events == [.prepare, .selectionChanged])
        #expect(notificationSpy.events == [.prepare])
    }
}

/// Feedback calls and loader requests in the order they happened. The loader
/// matches requests off the main actor, hence the lock.
private nonisolated final class RefreshTimeline: Sendable {
    private let recorded = Mutex<[String]>([])

    var entries: [String] { recorded.withLock { $0 } }

    func record(_ entry: String) {
        recorded.withLock { $0.append(entry) }
    }
}

private final class RefreshSelectionFeedbackSpy: SelectionFeedbackGenerating {
    enum Event: Equatable {
        case prepare
        case selectionChanged
    }

    private let timeline: RefreshTimeline
    private(set) var events: [Event] = []

    init(timeline: RefreshTimeline) {
        self.timeline = timeline
    }

    func prepare() {
        events.append(.prepare)
        timeline.record("selection prepare")
    }

    func selectionChanged() {
        events.append(.selectionChanged)
        timeline.record("selection changed")
    }
}

private final class RefreshNotificationFeedbackSpy: NotificationFeedbackGenerating {
    enum Event: Equatable {
        case prepare
        case notificationOccurred(UINotificationFeedbackGenerator.FeedbackType)
    }

    private let timeline: RefreshTimeline
    private(set) var events: [Event] = []

    init(timeline: RefreshTimeline) {
        self.timeline = timeline
    }

    func prepare() {
        events.append(.prepare)
        timeline.record("notification prepare")
    }

    func notificationOccurred(_ notificationType: UINotificationFeedbackGenerator.FeedbackType) {
        events.append(.notificationOccurred(notificationType))
        timeline.record("notification \(notificationType.rawValue)")
    }
}

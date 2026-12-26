//
//  EditBookmarkViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Tests for `EditBookmarkViewModel`. Covers initial state derivation, save outcome
/// routing (add vs edit, duplicate detection), persistence, and analytics emission.
@Suite(.serialized)
final class EditBookmarkViewModelTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test @MainActor
    func `A boarding note survives saving and reopening and can be cleared`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let note = "Use the north entrance.\nBoard at Bay 2."
        let add = EditBookmarkViewModel(application: application, source: .stop(stop), bookmark: nil)
        add.note = "  \(note)\n"
        guard case .readyToSaveNew(let draft) = add.prepareToSave() else {
            Issue.record("Expected a new bookmark")
            return
        }
        add.persistNew(draft)

        let saved = try #require(application.userDataStore.findBookmark(id: draft.id))
        #expect(saved.note == note)
        let row = BookmarkRowViewModel(bookmark: saved, arrivalDepartures: [], highlightedTripIDs: [])
        #expect(row.note == note)
        #expect(row.accessibilityLabel(base: saved.name).contains(note))

        let edit = EditBookmarkViewModel(application: application, source: .stop(stop), bookmark: saved)
        #expect(edit.note == note)
        edit.note = " \n "
        guard case .readyToSaveExisting(let existing) = edit.prepareToSave() else {
            Issue.record("Expected the existing bookmark")
            return
        }
        edit.persistExisting(existing)
        #expect(application.userDataStore.findBookmark(id: saved.id)?.note == nil)
    }

    // MARK: - Helpers

    private func createApplicationWithoutRegion(dataLoader: MockDataLoader) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        // No startUpdates() and no fixedRegionName: currentLocation stays nil at RegionsService
        // init time, so currentRegion is never auto-selected and remains nil.
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader
        )
        return Application(config: config)
    }

    private func createApplication(dataLoader: MockDataLoader, analytics: AnalyticsMock = AnalyticsMock()) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        locationService.startUpdates()

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: analytics,
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )

        return Application(config: config)
    }

    private func makeStop() throws -> Stop {
        try Fixtures.loadSomeStops().first!
    }

    private func makeArrivalDeparture() throws -> ArrivalDeparture {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        return try #require(stopArrivals.arrivalsAndDepartures.first)
    }

    // MARK: - Form State

    @Test @MainActor
    func `Form state starts from the initial values`() throws {
        let stop = try makeStop()
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let group = BookmarkGroup(name: "Work", sortOrder: 0)
        app.userDataStore.upsert(bookmarkGroup: group)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)

        #expect(vm.name == Formatters.formattedTitle(stop: stop))
        #expect(vm.isFavorite)
        #expect(vm.selectedGroupID == nil)
        #expect(vm.groups.map(\.id) == [group.id])
    }

    @Test @MainActor
    func `Edit mode selects the bookmark's current group, not the stale one`() throws {
        let stop = try makeStop()
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let groupA = BookmarkGroup(name: "A", sortOrder: 0)
        let groupB = BookmarkGroup(name: "B", sortOrder: 1)
        let bookmark = Bookmark(name: "Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        app.userDataStore.add(bookmark, to: groupA)
        // Moved on another screen; the instance we hold still says A.
        app.userDataStore.add(try #require(app.userDataStore.findBookmark(id: bookmark.id)), to: groupB)
        bookmark.groupID = groupA.id

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: bookmark)

        #expect(vm.selectedGroupID == groupB.id)
    }

    @Test @MainActor
    func `Add group creates it after the existing groups and offers it`() throws {
        let stop = try makeStop()
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        app.userDataStore.upsert(bookmarkGroup: BookmarkGroup(name: "Work", sortOrder: 0))
        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)

        vm.addGroup(named: "Home")
        vm.addGroup(named: "   ")

        #expect(vm.groups.map(\.name) == ["Work", "Home"])
        #expect(app.userDataStore.bookmarkGroups.count == 2)
    }

    @Test @MainActor
    func `Add group checks the new group`() throws {
        let stop = try makeStop()
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)

        vm.addGroup(named: "Home")
        let home = try #require(vm.groups.first { $0.name == "Home" })
        #expect(vm.selectedGroupID == home.id)

        // A blank name adds nothing, so the selection stays put.
        vm.addGroup(named: "   ")
        #expect(vm.selectedGroupID == home.id)
    }

    @Test @MainActor
    func `Persist existing in the same group keeps the bookmark's position`() throws {
        let stop = try makeStop()
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let group = BookmarkGroup(name: "Work", sortOrder: 0)
        let first = Bookmark(name: "First", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        let second = Bookmark(name: "Second", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        app.userDataStore.add(first, to: group)
        app.userDataStore.add(second, to: group)
        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: first)

        vm.name = "Renamed"
        vm.isFavorite = false
        vm.selectedGroupID = group.id
        vm.persistExisting(first)

        let stored = app.userDataStore.bookmarksInGroup(group)
        #expect(stored.map(\.name) == ["Renamed", "Second"])
        #expect(stored.first?.isFavorite == false)
    }

    // MARK: - Destination (#1080)

    @Test @MainActor
    func `Only a new trip bookmark can choose a destination`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let arrDep = try makeArrivalDeparture()

        let newTrip = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrDep), bookmark: nil)
        let newStop = EditBookmarkViewModel(application: app, source: .stop(try makeStop()), bookmark: nil)
        let existing = Bookmark(name: "Trip", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrDep)
        let editTrip = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrDep), bookmark: existing)

        #expect(newTrip.canChooseDestination)
        #expect(newTrip.showsDestinationSection)
        #expect(newStop.canChooseDestination == false)
        #expect(newStop.showsDestinationSection == false)
        #expect(editTrip.canChooseDestination == false)
        #expect(editTrip.showsDestinationSection == false, "No destination saved, so nothing to show")
    }

    @Test @MainActor
    func `Edit mode shows a saved destination read-only`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let arrDep = try makeArrivalDeparture()
        let destination = try makeStop()
        let existing = Bookmark(name: "Commute", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrDep, destinationStop: destination)

        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrDep), bookmark: existing)

        #expect(vm.showsDestinationSection)
        #expect(vm.canChooseDestination == false)
        #expect(vm.destinationName == destination.name)
    }

    @Test @MainActor
    func `Choosing a destination renames an untouched default name`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let arrDep = try makeArrivalDeparture()
        let destination = try makeStop()
        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrDep), bookmark: nil)
        #expect(vm.name == arrDep.routeAndHeadsign)

        vm.setDestination(destination)

        let boardingStop = try #require(arrDep.stop)
        #expect(vm.name == "\(boardingStop.name) → \(destination.name) (\(arrDep.routeShortName))")
        #expect(vm.destinationName == destination.name)

        vm.setDestination(nil)

        #expect(vm.name == arrDep.routeAndHeadsign, "Clearing the destination restores the plain default")
        #expect(vm.destinationName == nil)
    }

    @Test @MainActor
    func `Choosing a destination keeps a name the rider typed`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(try makeArrivalDeparture()), bookmark: nil)
        vm.name = "My commute"

        vm.setDestination(try makeStop())

        #expect(vm.name == "My commute")
    }

    /// Choosing a destination with an unresolved boarding stop falls back to
    /// the plain route-and-headsign name instead of trapping on the stop.
    @Test @MainActor
    func `Choosing a destination with an unresolved boarding stop keeps the plain default name`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let arrival = try Fixtures.arrivalDeparture()
        let emptyReferences = try Fixtures.dictionaryToModel(type: References.self, dictionary: [:])
        arrival.loadReferences(emptyReferences, regionIdentifier: nil)
        #expect(arrival.stop == nil)

        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrival), bookmark: nil)

        vm.setDestination(try makeStop())

        #expect(vm.name == arrival.routeAndHeadsign)
    }

    @Test @MainActor
    func `Saving a new trip bookmark includes the chosen destination`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let destination = try makeStop()
        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(try makeArrivalDeparture()), bookmark: nil)
        vm.setDestination(destination)

        guard case .readyToSaveNew(let bookmark) = vm.prepareToSave() else {
            Issue.record("Expected a new bookmark ready to save")
            return
        }

        #expect(bookmark.hasDestination)
        #expect(bookmark.destinationStopID == destination.id)
        #expect(bookmark.name == vm.name)
    }

    /// The same route to a different destination is a different commute, not a duplicate.
    @Test @MainActor
    func `A trip bookmark to a new destination is not a duplicate`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let arrDep = try makeArrivalDeparture()
        app.userDataStore.add(try #require(Bookmark(name: arrDep.routeAndHeadsign, regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrDep)), to: nil)

        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrDep), bookmark: nil)
        vm.setDestination(try makeStop())
        vm.name = arrDep.routeAndHeadsign
        let renamed = vm.prepareToSave()

        guard case .readyToSaveNew = renamed else {
            Issue.record("Expected no duplicate prompt for a different destination")
            return
        }
    }

    // MARK: - Initial State (Add Mode)

    @Test @MainActor
    func `Add mode initial name uses stop formatted title`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)

        #expect(vm.isAddMode)
        #expect(vm.name == Formatters.formattedTitle(stop: stop))
        #expect(vm.selectedGroupID == nil)
        #expect(vm.isFavorite)
        #expect(vm.stopID == stop.id)
    }

    /// #1421: Edit UI must surface the stop ID so a dead bookmark (e.g. `1_375`)
    /// is identifiable without deleting bookmarks at random.
    @Test @MainActor
    func `Edit mode exposes the bookmark stop ID`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let bookmark = Bookmark(name: "Dead Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: bookmark)

        #expect(vm.stopID == bookmark.stopID)
        #expect(vm.stopID == stop.id)
    }

    @Test @MainActor
    func `Add mode trip bookmark exposes arrival departure stop ID`() throws {
        let arrivalDep = try makeArrivalDeparture()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrivalDep), bookmark: nil)

        #expect(vm.stopID == arrivalDep.stopID)
    }

    @Test @MainActor
    func `Add mode initial name uses route and headsign for trip bookmark`() throws {
        let arrivalDep = try makeArrivalDeparture()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrivalDep), bookmark: nil)

        #expect(vm.isAddMode)
        #expect(vm.name == arrivalDep.routeAndHeadsign)
    }

    // MARK: - Initial State (Edit Mode)

    @Test @MainActor
    func `Edit mode initial name uses bookmark name`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let bookmark = Bookmark(name: "My Custom Name", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: bookmark)

        #expect(!vm.isAddMode)
        #expect(vm.name == "My Custom Name")
    }

    @Test @MainActor
    func `Edit mode selects the bookmark group`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        app.userDataStore.upsert(bookmarkGroup: group)

        let bookmark = Bookmark(name: "Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        app.userDataStore.add(bookmark, to: group)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: bookmark)
        #expect(vm.selectedGroupID == group.id)
    }

    // MARK: - prepareToSave (add mode)

    @Test @MainActor
    func `Prepare to save returns region unavailable when current region is unavailable`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplicationWithoutRegion(dataLoader: dataLoader)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)
        vm.name = "My Stop"
        let outcome = vm.prepareToSave()

        guard case .regionUnavailable = outcome else {
            Issue.record("Expected .regionUnavailable, got \(outcome)")
            return
        }
    }

    @Test @MainActor
    func `Prepare to save returns ready for new stop bookmark`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)
        vm.name = "My Stop"
        let outcome = vm.prepareToSave()

        guard case .readyToSaveNew(let bookmark) = outcome else {
            Issue.record("Expected .readyToSaveNew, got \(outcome)")
            return
        }
        #expect(bookmark.name == "My Stop")
    }

    @Test @MainActor
    func `Prepare to save restores data object name when name is empty`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)
        vm.name = "   "
        let outcome = vm.prepareToSave()

        guard case .readyToSaveNew(let bookmark) = outcome else {
            Issue.record("Expected .readyToSaveNew"); return
        }
        #expect(bookmark.name == Formatters.formattedTitle(stop: stop))
    }

    @Test @MainActor
    func `Prepare to save returns duplicate when bookmark already exists`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let existing = Bookmark(name: "Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        app.userDataStore.add(existing, to: nil)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)
        vm.name = "Stop"
        let outcome = vm.prepareToSave()

        guard case .duplicateRequiresConfirmation(let dup) = outcome else {
            Issue.record("Expected .duplicateRequiresConfirmation, got \(outcome)")
            return
        }
        #expect(dup.name == "Stop")
    }

    // MARK: - prepareToSave (edit mode)

    @Test @MainActor
    func `Prepare to save edit mode does not mutate bookmark until persist`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let bookmark = Bookmark(name: "Original", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        bookmark.isFavorite = true
        app.userDataStore.add(bookmark, to: nil)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: bookmark)
        vm.name = "Updated Name"
        let outcome = vm.prepareToSave()

        guard case .readyToSaveExisting(let saved) = outcome else {
            Issue.record("Expected .readyToSaveExisting, got \(outcome)")
            return
        }
        #expect(saved.name == "Original")
        #expect(saved.isFavorite)

        vm.isFavorite = false
        vm.persistExisting(saved)
        #expect(saved.name == "Updated Name")
        #expect(!saved.isFavorite)
    }

    @Test @MainActor
    func `Persist edit mode restores data object name when name is empty`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let bookmark = Bookmark(name: "Original", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        app.userDataStore.add(bookmark, to: nil)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: bookmark)
        vm.name = "   "
        let outcome = vm.prepareToSave()

        guard case .readyToSaveExisting(let saved) = outcome else {
            Issue.record("Expected .readyToSaveExisting"); return
        }
        vm.isFavorite = true
        vm.persistExisting(saved)
        #expect(saved.name == Formatters.formattedTitle(stop: stop))
    }

    @Test @MainActor
    func `Prepare to save edit mode does not check for duplicates`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let bookmark = Bookmark(name: "Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        app.userDataStore.add(bookmark, to: nil)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: bookmark)
        vm.name = "Stop"
        let outcome = vm.prepareToSave()

        guard case .readyToSaveExisting = outcome else {
            Issue.record("Expected .readyToSaveExisting, got \(outcome)")
            return
        }
    }

    // MARK: - persist

    @Test @MainActor
    func `Persist saves bookmark to data store`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)
        vm.name = "Home"
        let outcome = vm.prepareToSave()

        guard case .readyToSaveNew(let bookmark) = outcome else {
            Issue.record("Expected .readyToSaveNew"); return
        }

        vm.isFavorite = false
        vm.persistNew(bookmark)

        let stored = try #require(app.userDataStore.findBookmark(id: bookmark.id))
        #expect(stored.name == "Home")
        #expect(!stored.isFavorite)
    }

    @Test @MainActor
    func `Persist saves to the selected group`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        app.userDataStore.upsert(bookmarkGroup: group)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)
        vm.name = "Stop"
        let outcome = vm.prepareToSave()

        guard case .readyToSaveNew(let bookmark) = outcome else {
            Issue.record("Expected .readyToSaveNew"); return
        }

        vm.selectedGroupID = group.id
        vm.persistNew(bookmark)

        let inGroup = app.userDataStore.bookmarksInGroup(group)
        #expect(inGroup.contains { $0.id == bookmark.id })
    }

    @Test @MainActor
    func `Persist edit mode moves to new group`() throws {
        let stop = try makeStop()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let groupA = BookmarkGroup(name: "Group A", sortOrder: 0)
        let groupB = BookmarkGroup(name: "Group B", sortOrder: 1)
        app.userDataStore.upsert(bookmarkGroup: groupA)
        app.userDataStore.upsert(bookmarkGroup: groupB)

        let bookmark = Bookmark(name: "Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        app.userDataStore.add(bookmark, to: groupA)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: bookmark)
        vm.name = "Stop"
        let outcome = vm.prepareToSave()

        guard case .readyToSaveExisting(let saved) = outcome else {
            Issue.record("Expected .readyToSaveExisting"); return
        }

        vm.isFavorite = true
        vm.selectedGroupID = groupB.id
        vm.persistExisting(saved)

        #expect(app.userDataStore.bookmarksInGroup(groupB).contains { $0.id == bookmark.id })
    }

    @Test @MainActor
    func `Persist reports analytics for new trip bookmark`() throws {
        let arrivalDep = try makeArrivalDeparture()
        let analyticsMock = AnalyticsMock()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: analyticsMock)

        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrivalDep), bookmark: nil)
        vm.name = "Route"
        let outcome = vm.prepareToSave()

        guard case .readyToSaveNew(let bookmark) = outcome else {
            Issue.record("Expected .readyToSaveNew"); return
        }

        vm.persistNew(bookmark)

        let addBookmarkEvents = analyticsMock.reportedEvents.filter { $0.label == AnalyticsLabels.addBookmark }
        #expect(addBookmarkEvents.count == 1)
        let expectedValue = AnalyticsLabels.addRemoveBookmarkValue(
            routeID: arrivalDep.routeID,
            headsign: arrivalDep.tripHeadsign,
            stopID: arrivalDep.stopID
        )
        #expect((addBookmarkEvents.first?.value as? String) == expectedValue)
    }

    @Test @MainActor
    func `Persist does not report analytics when editing existing trip bookmark`() throws {
        let arrivalDep = try makeArrivalDeparture()
        let analyticsMock = AnalyticsMock()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: analyticsMock)

        let existing = try #require(Bookmark(name: "Route", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDep))
        app.userDataStore.add(existing, to: nil)

        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrivalDep), bookmark: existing)
        vm.name = "Updated Route"
        let outcome = vm.prepareToSave()

        guard case .readyToSaveExisting(let bookmark) = outcome else {
            Issue.record("Expected .readyToSaveExisting"); return
        }

        vm.isFavorite = true
        vm.persistExisting(bookmark)

        #expect(analyticsMock.reportedEvents.filter { $0.label == AnalyticsLabels.addBookmark }.isEmpty)
    }

    @Test @MainActor
    func `Persist does not report analytics for stop bookmark`() throws {
        let stop = try makeStop()
        let analyticsMock = AnalyticsMock()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: analyticsMock)

        let vm = EditBookmarkViewModel(application: app, source: .stop(stop), bookmark: nil)
        vm.name = "Stop"
        let outcome = vm.prepareToSave()

        guard case .readyToSaveNew(let bookmark) = outcome else {
            Issue.record("Expected .readyToSaveNew"); return
        }

        vm.persistNew(bookmark)

        let addBookmarkEvents = analyticsMock.reportedEvents.filter { $0.label == AnalyticsLabels.addBookmark }
        #expect(addBookmarkEvents.isEmpty)
    }

    @Test @MainActor
    func `Confirming duplicate persists and reports analytics for trip bookmark`() throws {
        let arrivalDep = try makeArrivalDeparture()
        let analyticsMock = AnalyticsMock()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: analyticsMock)

        let existing = try #require(Bookmark(name: "Route", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDep))
        app.userDataStore.add(existing, to: nil)

        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrivalDep), bookmark: nil)
        vm.name = "Route"
        guard case .duplicateRequiresConfirmation(let dup) = vm.prepareToSave() else {
            Issue.record("Expected .duplicateRequiresConfirmation")
            return
        }

        vm.resolveDuplicate(.createDuplicate(dup))

        #expect(app.userDataStore.findBookmark(id: dup.id) != nil)
        #expect(app.userDataStore.bookmarks.count == 2)
        #expect(analyticsMock.reportedEvents.filter { $0.label == AnalyticsLabels.addBookmark }.count == 1)
    }

    /// #1145 lives in the Cancel `UIAlertAction` on `EditBookmarkViewController.save()`,
    /// not in `resolveDuplicate(.cancelled)` (that branch is a bare `return`).
    /// Drive the alert the rider actually taps.
    @Test @MainActor
    func `Cancelling the duplicate alert from save does not report analytics`() async throws {
        let arrivalDep = try makeArrivalDeparture()
        let analyticsMock = AnalyticsMock()
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: analyticsMock)

        let existing = try #require(Bookmark(name: arrivalDep.routeAndHeadsign, regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDep))
        app.userDataStore.add(existing, to: nil)

        let editor = EditBookmarkViewController(
            application: app,
            arrivalDeparture: arrivalDep,
            bookmark: nil,
            delegate: nil
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = editor
        window.makeKeyAndVisible()
        editor.loadViewIfNeeded()
        editor.view.layoutIfNeeded()

        #expect(app.currentRegion != nil, "save() presents the region-error alert when currentRegion is nil")
        editor.save()
        for _ in 0..<40 where editor.presentedViewController == nil {
            try await Task.sleep(for: .milliseconds(50))
        }

        let alert = try #require(editor.presentedViewController as? UIAlertController)
        let cancel = try #require(alert.actions.first(where: { $0.style == .cancel }))
        triggerAlertAction(cancel)

        #expect(app.userDataStore.bookmarks.count == 1)
        #expect(app.userDataStore.findBookmark(id: existing.id) != nil)
        #expect(analyticsMock.reportedEvents.filter { $0.label == AnalyticsLabels.addBookmark }.isEmpty)

        window.isHidden = true
    }

    /// `UIAlertAction.handler` is not public. This is the same KVC reach the
    /// controller test needs to fire the Cancel closure `save()` actually installed.
    private func triggerAlertAction(_ action: UIAlertAction) {
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        guard let block = action.value(forKey: "handler") else {
            Issue.record("Expected a handler on the \(action.title ?? "untitled") alert action")
            return
        }
        unsafeBitCast(block as AnyObject, to: Handler.self)(action)
    }

    @Test @MainActor
    func `Choosing a destination on a long-name-only route uses routeDisplayName instead of blank parens`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [
            "agencies": [[
                "id": "95",
                "name": "Washington State Ferries",
                "url": "https://example.com",
                "timezone": "America/Los_Angeles",
                "lang": "en",
                "phone": "555-0195",
                "privateService": false
            ]],
            "routes": [[
                "id": "95_73",
                "agencyId": "95",
                "shortName": "",
                "longName": "Seattle - Bainbridge Island",
                "type": 4
            ]],
            "stops": [[
                "id": "95_pier52",
                "code": "52",
                "name": "Pier 52",
                "lat": 47.602,
                "lon": -122.338,
                "locationType": 0,
                "routeIds": ["95_73"]
            ]]
        ])
        let nowMs = Int64(Date().addingTimeInterval(300).timeIntervalSince1970 * 1000)
        let arrival = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": nowMs,
            "numberOfStopsAway": 1,
            "predicted": true,
            "routeId": "95_73",
            "routeShortName": "",
            "scheduledArrivalTime": nowMs,
            "scheduledDepartureTime": nowMs,
            "serviceDate": nowMs,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "95_pier52",
            "stopSequence": 1,
            "tripHeadsign": "Bainbridge Island",
            "tripId": "95_trip_1",
            "vehicleId": "95_vessel_1"
        ])
        arrival.loadReferences(references, regionIdentifier: pugetSoundRegionIdentifier)

        let destination = try makeStop()
        let boardingStop = try #require(arrival.stop)
        let vm = EditBookmarkViewModel(application: app, source: .arrivalDeparture(arrival), bookmark: nil)
        vm.setDestination(destination)

        let expectedName = "\(boardingStop.name) → \(destination.name) (Seattle - Bainbridge Island)"
        #expect(BookmarkSource.arrivalDeparture(arrival).dataObjectName(destination: destination) == expectedName)
        #expect(vm.name == expectedName)
    }
}

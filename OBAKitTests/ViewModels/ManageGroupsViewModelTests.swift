//
//  ManageGroupsViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Tests for `ManageGroupsViewModel`. Covers group list access and the replace-all mutation.
@Suite(.serialized)
final class ManageGroupsViewModelTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func createApplication(dataLoader: MockDataLoader) -> Application {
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
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )

        return Application(config: config)
    }

    // MARK: - bookmarkGroups

    @Test @MainActor
    func `Bookmark groups starts empty`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let vm = ManageGroupsViewModel(application: app)

        #expect(vm.bookmarkGroups.isEmpty)
    }

    @Test @MainActor
    func `Bookmark groups reflects data store`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let vm = ManageGroupsViewModel(application: app)

        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        app.userDataStore.upsert(bookmarkGroup: group)

        #expect(vm.bookmarkGroups.count == 1)
        #expect(vm.bookmarkGroups.first?.name == "Commute")
    }

    // MARK: - replaceGroups

    @Test @MainActor
    func `Replace groups updates data store`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let vm = ManageGroupsViewModel(application: app)

        let old = BookmarkGroup(name: "Old Group", sortOrder: 0)
        app.userDataStore.upsert(bookmarkGroup: old)

        let newGroup1 = BookmarkGroup(name: "Alpha", sortOrder: 0)
        let newGroup2 = BookmarkGroup(name: "Beta", sortOrder: 1)
        vm.replaceGroups([newGroup1, newGroup2])

        #expect(vm.bookmarkGroups.count == 2)
        let groupNames = vm.bookmarkGroups.map(\.name)
        #expect(groupNames.contains("Alpha"))
        #expect(groupNames.contains("Beta"))
    }

    @Test @MainActor
    func `Replace groups with empty clears all groups`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let vm = ManageGroupsViewModel(application: app)

        let group = BookmarkGroup(name: "Work", sortOrder: 0)
        app.userDataStore.upsert(bookmarkGroup: group)

        vm.replaceGroups([])

        #expect(vm.bookmarkGroups.isEmpty)
    }

    @Test @MainActor
    func `Replace groups preserves existing group IDs`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let vm = ManageGroupsViewModel(application: app)

        let existingID = UUID()
        let group = BookmarkGroup(name: "Original", id: existingID, sortOrder: 0)
        app.userDataStore.upsert(bookmarkGroup: group)

        let renamed = BookmarkGroup(name: "Renamed", id: existingID, sortOrder: 0)
        vm.replaceGroups([renamed])

        #expect(vm.bookmarkGroups.first?.id == existingID)
        #expect(vm.bookmarkGroups.first?.name == "Renamed")
    }

    // MARK: - groups(from:)

    private typealias Draft = ManageGroupsViewModel.GroupDraft

    @Test @MainActor
    func `Groups from numbers drafts in order`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let vm = ManageGroupsViewModel(application: app)

        let groups = vm.groups(from: [Draft(id: UUID(), name: "Alpha"), Draft(id: UUID(), name: "Beta")])

        #expect(groups.count == 2)
        #expect(groups[0].name == "Alpha")
        #expect(groups[0].sortOrder == 0)
        #expect(groups[1].name == "Beta")
        #expect(groups[1].sortOrder == 1)
    }

    @Test @MainActor
    func `Groups from skips empty and whitespace only names`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let vm = ManageGroupsViewModel(application: app)

        let groups = vm.groups(from: [
            Draft(id: UUID(), name: ""),
            Draft(id: UUID(), name: "Valid"),
            Draft(id: UUID(), name: " \n ")
        ])

        #expect(groups.map(\.name) == ["Valid"])
        #expect(groups.first?.sortOrder == 0)
    }

    @Test @MainActor
    func `Groups from keeps each draft's ID`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let vm = ManageGroupsViewModel(application: app)

        let existingID = UUID()
        let groups = vm.groups(from: [Draft(id: existingID, name: "Renamed Group")])

        #expect(groups.first?.id == existingID)
        #expect(groups.first?.name == "Renamed Group")
    }

    // MARK: - Drafts

    @Test @MainActor
    func `Drafts offer one blank row when there are no groups`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let vm = ManageGroupsViewModel(application: app)

        #expect(vm.drafts.count == 1)
        #expect(vm.drafts.first?.name == "")
    }

    @Test @MainActor
    func `Commit writes renamed, reordered, added and deleted drafts`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let work = BookmarkGroup(name: "Work", sortOrder: 0)
        let home = BookmarkGroup(name: "Home", sortOrder: 1)
        let gym = BookmarkGroup(name: "Gym", sortOrder: 2)
        app.userDataStore.replaceBookmarkGroups(with: [work, home, gym])
        let vm = ManageGroupsViewModel(application: app)

        vm.drafts[0].name = "Office"
        vm.moveDrafts(from: IndexSet(integer: 1), to: 0)
        vm.deleteDrafts(at: IndexSet(integer: 2))
        vm.addDraft()
        vm.drafts[vm.drafts.count - 1].name = "School"
        vm.addDraft() // left blank: skipped
        vm.commit()

        let stored = app.userDataStore.bookmarkGroups.sorted { $0.sortOrder < $1.sortOrder }
        #expect(stored.map(\.name) == ["Home", "Office", "School"])
        #expect(stored[0].id == home.id)
        #expect(stored[1].id == work.id)
    }

    @Test @MainActor
    func `Commit keeps bookmarks from a deleted group`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let work = BookmarkGroup(name: "Work", sortOrder: 0)
        app.userDataStore.replaceBookmarkGroups(with: [work])
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        app.userDataStore.add(bookmark, to: work)
        let vm = ManageGroupsViewModel(application: app)

        vm.deleteDrafts(at: IndexSet(integer: 0))
        vm.commit()

        #expect(app.userDataStore.bookmarkGroups.isEmpty)
        #expect(app.userDataStore.findBookmark(id: bookmark.id) != nil)
    }

    @Test @MainActor
    func `Move drafts ignores out-of-bounds source and destination`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let work = BookmarkGroup(name: "Work", sortOrder: 0)
        let home = BookmarkGroup(name: "Home", sortOrder: 1)
        app.userDataStore.replaceBookmarkGroups(with: [work, home])
        let vm = ManageGroupsViewModel(application: app)

        vm.moveDrafts(from: IndexSet(integer: 5), to: 0)
        #expect(vm.drafts.map(\.name) == ["Work", "Home"])

        vm.moveDrafts(from: IndexSet(integer: 0), to: -1)
        #expect(vm.drafts.map(\.name) == ["Work", "Home"])

        vm.moveDrafts(from: IndexSet(integer: 0), to: 99)
        #expect(vm.drafts.map(\.name) == ["Work", "Home"])
    }

    @Test @MainActor
    func `Delete drafts skips out-of-bounds offsets without crashing`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let work = BookmarkGroup(name: "Work", sortOrder: 0)
        let home = BookmarkGroup(name: "Home", sortOrder: 1)
        app.userDataStore.replaceBookmarkGroups(with: [work, home])
        let vm = ManageGroupsViewModel(application: app)

        vm.deleteDrafts(at: IndexSet(integer: 10))
        #expect(vm.drafts.map(\.name) == ["Work", "Home"])

        vm.deleteDrafts(at: IndexSet([0, 10]))
        #expect(vm.drafts.map(\.name) == ["Home"])
    }
}

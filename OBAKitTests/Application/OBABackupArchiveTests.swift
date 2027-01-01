//
//  OBABackupArchiveTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import SwiftUI
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class OBABackupArchiveTests: OBATestCase {

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "org.onebusaway.tests.backup.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    private func sampleStop(id: String = "1_75403", name: String = "15th Ave NE & NE 42nd St") -> Stop {
        Stop(
            id: id,
            name: name,
            code: "75403",
            direction: "N",
            location: CLLocation(latitude: 47.65, longitude: -122.30)
        )
    }

    @Test func `Archive exports, encodes, decodes, and restores bookmarks, groups, and custom regions`() throws {
        let (sourceDefaults, sourceSuite) = makeDefaults()
        let (targetDefaults, targetSuite) = makeDefaults()
        defer {
            UserDefaults().removePersistentDomain(forName: sourceSuite)
            UserDefaults().removePersistentDomain(forName: targetSuite)
        }

        let sourceStore = UserDefaultsStore(userDefaults: sourceDefaults)
        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        sourceStore.upsert(bookmarkGroup: group)

        let bookmark = Bookmark(name: "Home Stop", regionIdentifier: 1, stop: sampleStop())
        sourceStore.add(bookmark, to: group)

        let customRegion = Region(
            name: "Custom Transit",
            OBABaseURL: URL(string: "https://oba.example.com/")!,
            coordinateRegion: MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3),
                span: MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)
            ),
            contactEmail: "help@example.com",
            regionIdentifier: 901
        )

        let archive = OBABackupArchive.export(
            from: sourceStore,
            customRegions: [customRegion],
            appVersion: "26.5.0"
        )
        let data = try archive.encodedJSONData()
        let decoded = try OBABackupArchive.decode(from: data)

        #expect(decoded.bookmarkGroups.count == 1)
        #expect(decoded.bookmarks.count == 1)
        #expect(decoded.customRegions.count == 1)
        #expect(decoded.customRegions.first?.regionIdentifier == 901)

        let targetStore = UserDefaultsStore(userDefaults: targetDefaults)
        let existing = Bookmark(name: "Existing", regionIdentifier: 1, stop: sampleStop(id: "1_99999", name: "Existing Stop"))
        targetStore.add(existing, to: nil)

        // Merge keeps existing bookmark and imports missing group/bookmark.
        let restoredRegions = try decoded.restore(into: targetStore, mode: .merge)
        #expect(restoredRegions.count == 1)
        #expect(targetStore.bookmarks.count == 2)
        #expect(targetStore.bookmarkGroups.count == 1)

        // Merge also dedupes bookmarks with a different UUID but identical stop/route identity (`checkForDuplicates`).
        let sameStopDifferentUUID = Bookmark(name: "Home Stop", regionIdentifier: 1, stop: sampleStop())
        let dupArchive = OBABackupArchive(bookmarkGroups: [], bookmarks: [sameStopDifferentUUID], customRegions: [])
        _ = try dupArchive.restore(into: targetStore, mode: .merge)
        #expect(targetStore.bookmarks.count == 2)

        // Replace overwrites store with archive contents cleanly.
        _ = try decoded.restore(into: targetStore, mode: .replace)
        #expect(targetStore.bookmarks.count == 1)
        #expect(targetStore.bookmarks.first?.name == "Home Stop")
    }

    @Test func `Corrupted payload and unsupported future schema versions fail cleanly in decode`() throws {
        #expect(throws: OBABackupArchiveError.corruptedArchive) {
            _ = try OBABackupArchive.decode(from: Data("not json".utf8))
        }

        // Future v2 archive with an incompatible body shape must fail on schemaVersion first.
        let futurePayload = Data(#"{"schemaVersion": 2, "unexpectedBody": {"v2Field": true}}"#.utf8)
        #expect(throws: OBABackupArchiveError.unsupportedSchemaVersion(2)) {
            _ = try OBABackupArchive.decode(from: futurePayload)
        }
    }

    @Test func `SettingsViewModel exports and imports backup archives`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let viewModel = SettingsViewModel(application: application)

        let bookmark = Bookmark(name: "Campus Stop", regionIdentifier: 1, stop: sampleStop())
        application.userDataStore.add(bookmark, to: nil)

        var exportedURL: URL?
        viewModel.share = { result in
            if case .success(let url) = result {
                exportedURL = url
            }
        }
        viewModel.exportBackupArchive()
        let url = try #require(exportedURL)
        defer { try? FileManager.default.removeItem(at: url) }

        // Clear existing bookmark, then restore from the exported archive via SettingsViewModel.
        application.userDataStore.delete(bookmark: bookmark)
        #expect(application.userDataStore.bookmarks.isEmpty)

        let importedCount = try await viewModel.importBackupArchive(from: url, mode: .merge)
        #expect(importedCount == 1)
        #expect(application.userDataStore.bookmarks.count == 1)
        #expect(application.userDataStore.bookmarks.first?.name == "Campus Stop")

        // Verify direct file export (used by ShareLink in SettingsSheetView) matches and SettingsView renders in both modes.
        let shareLinkURL = try viewModel.exportBackupArchiveFile()
        defer { try? FileManager.default.removeItem(at: shareLinkURL) }
        let decoded = try OBABackupArchive.decode(from: Data(contentsOf: shareLinkURL))
        #expect(decoded.bookmarks.count == 1)
        _ = try HostedRender(SettingsView(viewModel: viewModel, usesNativeShareLink: true), size: CGSize(width: 390, height: 600))
    }

    @Test func `SettingsViewModel exports saved custom regions and skips overwriting them on merge import`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let viewModel = SettingsViewModel(application: application)

        let originalRegion = Region(
            name: "Custom Transit",
            OBABaseURL: URL(string: "https://oba.example.com/")!,
            coordinateRegion: MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3),
                span: MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)
            ),
            contactEmail: "help@example.com",
            regionIdentifier: 901
        )
        try await application.regionsService.add(customRegion: originalRegion)

        let exportURL = try viewModel.exportBackupArchiveFile()
        defer { try? FileManager.default.removeItem(at: exportURL) }

        let decoded = try OBABackupArchive.decode(from: Data(contentsOf: exportURL))
        #expect(decoded.customRegions.count == 1)
        #expect(decoded.customRegions.first?.regionIdentifier == 901)
        #expect(decoded.customRegions.first?.name == "Custom Transit")

        // Replace local custom region with a newer definition sharing the same identifier.
        let updatedRegion = Region(
            name: "Updated Custom Transit",
            OBABaseURL: URL(string: "https://updated.example.com/")!,
            coordinateRegion: MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3),
                span: MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)
            ),
            contactEmail: "help@example.com",
            regionIdentifier: 901
        )
        try await application.regionsService.add(customRegion: updatedRegion)

        // Merge import must not overwrite the existing custom region.
        _ = try await viewModel.importBackupArchive(from: exportURL, mode: .merge)
        let preserved = try #require(application.regionsService.customRegions.first { $0.regionIdentifier == 901 })
        #expect(preserved.name == "Updated Custom Transit")
        #expect(preserved.OBABaseURL == URL(string: "https://updated.example.com/")!)
    }

    @Test func `Restore preserves bookmark sortOrder within a group regardless of array order`() throws {
        let (targetDefaults, targetSuite) = makeDefaults()
        defer { UserDefaults().removePersistentDomain(forName: targetSuite) }

        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        let first = Bookmark(name: "First Stop", regionIdentifier: 1, stop: sampleStop(id: "1_1001", name: "First"))
        first.groupID = group.id
        first.sortOrder = 0

        let second = Bookmark(name: "Second Stop", regionIdentifier: 1, stop: sampleStop(id: "1_1002", name: "Second"))
        second.groupID = group.id
        second.sortOrder = 1

        // Store out of sortOrder in the archive array.
        let archive = OBABackupArchive(
            bookmarkGroups: [group],
            bookmarks: [second, first],
            customRegions: []
        )

        let targetStore = UserDefaultsStore(userDefaults: targetDefaults)
        _ = try archive.restore(into: targetStore, mode: .replace)

        let restoredNames = targetStore.bookmarksInGroup(group).map(\.name)
        #expect(restoredNames == ["First Stop", "Second Stop"])
    }

    // MARK: - Saved routes

    private func savedRoute(_ id: RouteID, _ shortName: String, agencyName: String? = nil) throws -> SavedRoute {
        SavedRoute(regionIdentifier: 1, route: try RouteEntityMappingTests.makeRoute(id: id, shortName: shortName, agencyName: agencyName))
    }

    @Test func `Saved routes come back from a backup, and one already here keeps its copy`() throws {
        let (sourceDefaults, sourceSuite) = makeDefaults()
        let (targetDefaults, targetSuite) = makeDefaults()
        defer {
            UserDefaults().removePersistentDomain(forName: sourceSuite)
            UserDefaults().removePersistentDomain(forName: targetSuite)
        }
        let source = UserDefaultsStore(userDefaults: sourceDefaults)
        source.add(savedRoute: try savedRoute("1_44", "44 old"))
        source.add(savedRoute: try savedRoute("1_8", "8", agencyName: "Metro Transit"))
        let data = try OBABackupArchive.export(from: source, customRegions: []).encodedJSONData()
        let archive = try OBABackupArchive.decode(from: data)

        let target = UserDefaultsStore(userDefaults: targetDefaults)
        target.add(savedRoute: try savedRoute("1_44", "44 new"))
        target.add(savedRoute: try savedRoute("1_9", "9"))
        try archive.restore(into: target, mode: .merge)
        #expect(target.savedRoutes.map(\.route.shortName) == ["44 new", "9", "8"])
        #expect(target.savedRoutes.last?.route.agency?.name == "Metro Transit")

        try archive.restore(into: target, mode: .replace)
        #expect(target.savedRoutes.map(\.route.shortName) == ["44 old", "8"])
    }

    /// Refusing the file for it would lose the rider's bookmarks as well.
    @Test func `One unreadable saved route is left out of a backup, and the rest comes back`() throws {
        let (sourceDefaults, sourceSuite) = makeDefaults()
        let (targetDefaults, targetSuite) = makeDefaults()
        defer {
            UserDefaults().removePersistentDomain(forName: sourceSuite)
            UserDefaults().removePersistentDomain(forName: targetSuite)
        }
        let source = UserDefaultsStore(userDefaults: sourceDefaults)
        source.add(Bookmark(name: "Home Stop", regionIdentifier: 1, stop: sampleStop()), to: nil)
        for (id, shortName) in [("1_8", "8"), ("1_44", "44"), ("1_49", "49")] {
            source.add(savedRoute: try savedRoute(id, shortName))
        }
        let exportedAt = Date(timeIntervalSince1970: 1_798_000_000)
        let exported = try OBABackupArchive.export(from: source, customRegions: [], appVersion: "26.5.0", exportedAt: exportedAt).encodedJSONData()
        var file = try #require(try JSONSerialization.jsonObject(with: exported) as? [String: Any])
        var routes = try #require(file["savedRoutes"] as? [[String: Any]])
        routes[1]["route"] = "not a route"
        file["savedRoutes"] = routes

        let archive = try OBABackupArchive.decode(from: JSONSerialization.data(withJSONObject: file))
        let target = UserDefaultsStore(userDefaults: targetDefaults)
        try archive.restore(into: target, mode: .merge)

        #expect(target.savedRoutes.map(\.route.shortName) == ["8", "49"])
        #expect(target.bookmarks.map(\.name) == ["Home Stop"])
        #expect(archive.appVersion == "26.5.0")
        #expect(archive.exportedAt == exportedAt)
    }

    /// Archives from before routes could be saved have no such key. They say
    /// nothing about saved routes, so even replacing keeps the rider's.
    @Test func `A backup from before saved routes leaves them alone`() throws {
        let (defaults, suite) = makeDefaults()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let store = UserDefaultsStore(userDefaults: defaults)
        let exported = try OBABackupArchive.export(from: store, customRegions: []).encodedJSONData()
        var old = try #require(try JSONSerialization.jsonObject(with: exported) as? [String: Any])
        try #require(old.removeValue(forKey: "savedRoutes") != nil)
        let archive = try OBABackupArchive.decode(from: JSONSerialization.data(withJSONObject: old))
        store.add(savedRoute: try savedRoute("1_44", "44"))

        try archive.restore(into: store, mode: .replace)

        #expect(store.savedRoutes.map(\.route.id) == ["1_44"])
    }

    /// The import picker takes any file, so one far beyond a real archive's
    /// size is refused before it is read into memory.
    @Test func `SettingsViewModel refuses an oversized backup file`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let viewModel = SettingsViewModel(application: application)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oversized-\(UUID().uuidString).obabackup")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(count: SettingsViewModel.maximumBackupArchiveSize + 1).write(to: url)

        await #expect(throws: OBABackupArchiveError.corruptedArchive) {
            _ = try await viewModel.importBackupArchive(from: url, mode: .merge)
        }
    }
}

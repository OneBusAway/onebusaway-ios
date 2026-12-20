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
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct OBABackupArchiveTests {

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

        // Replace overwrites store with archive contents cleanly.
        _ = try decoded.restore(into: targetStore, mode: .replace)
        #expect(targetStore.bookmarks.count == 1)
        #expect(targetStore.bookmarks.first?.name == "Home Stop")
    }

    @Test func `Corrupted payload and unsupported future schema versions fail cleanly`() throws {
        #expect(throws: OBABackupArchiveError.corruptedArchive) {
            _ = try OBABackupArchive.decode(from: Data("not json".utf8))
        }

        let unsupported = OBABackupArchive(
            schemaVersion: 99,
            bookmarkGroups: [],
            bookmarks: [],
            customRegions: []
        )
        #expect(throws: OBABackupArchiveError.unsupportedSchemaVersion(99)) {
            _ = try unsupported.validate()
        }
    }
}

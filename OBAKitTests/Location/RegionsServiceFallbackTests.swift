//
//  RegionsServiceFallbackTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
@testable import OBAKitCore
import Testing

@MainActor
@Suite(.serialized)
struct RegionsServiceFallbackTests {
    @Test func storedFallbackUpdatesWithoutChangingSelection() throws {
        let fixture = try FallbackFixture()
        defer { fixture.cleanUp() }

        #expect(fixture.service.currentRegion?.name == "Original")
        let updated = try FallbackFixture.region(identifier: 701, name: "Updated")
        ResolvedRegionStore(userDefaults: fixture.defaults).write(updated)

        #expect(fixture.service.currentRegion?.name == "Updated")
    }

    @Test func newlyStoredFallbackReplacesMissingResult() throws {
        let fixture = try FallbackFixture(storeResolved: false)
        defer { fixture.cleanUp() }

        #expect(fixture.service.currentRegion == nil)
        ResolvedRegionStore(userDefaults: fixture.defaults).write(fixture.selected)

        #expect(fixture.service.currentRegion == fixture.selected)
    }

    @Test func changingSelectionDoesNotReuseAnotherRegionsFallback() throws {
        let other = try FallbackFixture.region(identifier: 704, name: "Other")
        let fixture = try FallbackFixture(additionalBundledRegions: [other])
        defer { fixture.cleanUp() }

        #expect(fixture.service.currentRegion == fixture.selected)
        fixture.service.currentRegion = other

        #expect(fixture.service.currentRegion == other)
    }

    @Test func droppedRegionDoesNotReturnCachedFallback() throws {
        let fixture = try FallbackFixture()
        defer { fixture.cleanUp() }

        #expect(fixture.service.currentRegion == fixture.selected)
        RegionsService.recordDroppedRegionIdentifier(701, userDefaults: fixture.defaults)

        #expect(fixture.service.currentRegion == nil)
    }

    @Test func reselectingDroppedRegionClearsDroppedMarkerAndNotifiesDelegates() throws {
        let fixture = try FallbackFixture()
        defer { fixture.cleanUp() }

        let delegate = RecordingRegionsDelegate()
        fixture.service.addDelegate(delegate)
        RegionsService.recordDroppedRegionIdentifier(701, userDefaults: fixture.defaults)
        #expect(fixture.service.currentRegion == nil)

        fixture.service.currentRegion = fixture.selected

        #expect(!RegionsService.isDroppedRegionIdentifier(701, userDefaults: fixture.defaults))
        #expect(fixture.service.currentRegion == fixture.selected)
        #expect(delegate.selectedRegions == [fixture.selected])
    }

    @Test func successfulRefreshRetiresCachedServerRegion() async throws {
        let fixture = try FallbackFixture()
        defer { fixture.cleanUp() }

        #expect(fixture.service.currentRegion == fixture.selected)
        try await fixture.service.refreshRegions()

        #expect(fixture.service.currentRegion == nil)
        #expect(ResolvedRegionStore(userDefaults: fixture.defaults).storedRegion == nil)
        #expect(RegionsService.isDroppedRegionIdentifier(701, userDefaults: fixture.defaults))
    }

    @Test func registeredCustomRegionTakesPrecedenceOverFallback() throws {
        let fixture = try FallbackFixture()
        defer { fixture.cleanUp() }

        #expect(fixture.service.currentRegion == fixture.selected)
        let custom = Region(
            name: "Custom",
            OBABaseURL: URL(string: "https://custom.example.com/")!,
            coordinateRegion: MKCoordinateRegion(),
            contactEmail: "",
            regionIdentifier: 701
        )
        try fixture.service.registerCustomRegionIfNeeded(custom)

        #expect(fixture.service.currentRegion == custom)
    }
}

@MainActor
private struct FallbackFixture {
    let defaults: UserDefaults
    let selected: Region
    let service: RegionsService
    private let suite: String
    private let directory: URL

    init(storeResolved: Bool = true, additionalBundledRegions: [Region] = []) throws {
        suite = "RegionsServiceFallbackTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        selected = try Self.region(identifier: 701, name: "Original")
        let known = try [Self.region(identifier: 702, name: "First"), Self.region(identifier: 703, name: "Second")]
        let bundledPath = directory.appendingPathComponent("regions.json")
        try Self.response(regions: known + additionalBundledRegions).write(to: bundledPath)
        defaults.set(false, forKey: RegionsService.automaticallySelectRegionUserDefaultsKey)
        defaults.set(701, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        if storeResolved { ResolvedRegionStore(userDefaults: defaults).write(selected) }

        let api = RegionsAPIService.standalone(
            baseURL: URL(string: "https://regions.example.com/")!,
            apiKey: "test",
            appVersion: "test",
            uuid: "test",
            dataLoader: FallbackDataLoader(data: try Self.response(regions: known))
        )
        service = RegionsService(
            apiService: api,
            locationService: LocationService(userDefaults: defaults, locationManager: LocationManagerMock()),
            userDefaults: defaults,
            bundledRegionsFilePath: bundledPath.path,
            apiPath: "regions.json",
            fileStorage: MockRegionsFileStorage(defaultRegions: known)
        )
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    static func region(identifier: Int, name: String) throws -> Region {
        let custom = Region(
            name: name,
            OBABaseURL: URL(string: "https://region.example.com/")!,
            coordinateRegion: MKCoordinateRegion(),
            contactEmail: "",
            regionIdentifier: identifier
        )
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(custom)) as? [String: Any])
        object["custom"] = false
        return try JSONDecoder().decode(Region.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static func response(regions: [Region]) throws -> Data {
        let list = try JSONSerialization.jsonObject(with: JSONEncoder().encode(regions))
        return try JSONSerialization.data(withJSONObject: [
            "code": 200, "text": "OK", "version": 3, "data": ["list": list]
        ])
    }
}

private final class FallbackDataLoader: NSObject, URLDataLoader {
    let response: Data

    init(data: Data) {
        response = data
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        (response, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
    }
}

@MainActor
private final class RecordingRegionsDelegate: NSObject, RegionsServiceDelegate {
    var selectedRegions: [Region] = []

    func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        selectedRegions.append(region)
    }
}

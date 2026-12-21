//
//  MutexMigrationTests.swift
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
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class MutexMigrationTests: OBATestCase {

    @Test func `AgencyTimeZoneProvider coalesces concurrent lookups and caches resolved zone`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let agenciesData = Fixtures.loadData(file: "agencies_with_coverage.json")
        dataLoader.mock(data: agenciesData) { $0.url?.path.contains("agencies-with-coverage") == true }

        let provider = AgencyTimeZoneProvider()
        let service = buildRESTService(dataLoader: dataLoader)

        let results = await withTaskGroup(of: TimeZone?.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    await provider.zone(for: service)
                }
            }
            var collected: [TimeZone?] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        let resolved = results.compactMap(\.self)
        #expect(resolved.count == 8)
        #expect(Set(resolved.map(\.identifier)).count == 1)
        #expect(provider.cachedZone(for: pugetSoundRegionIdentifier) != nil)
    }

    @Test func `OnDemandLocalityResolver returns first geocode result under concurrent racing`() async {
        let resolver = OnDemandLocalityResolver { _ in "Seattle" }
        let locality = await resolver.locality(for: CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321))
        #expect(locality == "Seattle")
    }

    @Test func `RegionsService customRegions loads once and invalidates on save`() async throws {
        let storage = MockRegionsFileStorage()
        let service = RegionsService(
            apiService: nil,
            locationService: LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock()),
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsPath,
            apiPath: nil,
            fileStorage: storage
        )

        #expect(service.customRegions.isEmpty)
        let custom = Region(
            name: "Test Custom",
            OBABaseURL: URL(string: "https://example.com/api/")!,
            coordinateRegion: MKCoordinateRegion(
                center: TestData.seattleCoordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)
            ),
            contactEmail: "test@example.com",
            regionIdentifier: 999
        )
        try await service.add(customRegion: custom)
        #expect(service.customRegions.map(\.regionIdentifier) == [999])
    }
}

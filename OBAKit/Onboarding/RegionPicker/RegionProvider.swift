//
//  RegionProvider.swift
//  OBAKit
//
//  Created by Alan Chu on 1/23/23.
//

import CoreLocation
import OBAKitCore

public protocol RegionProvider: ObservableObject {
    /// OBA-regions and custom regions.
    var allRegions: [Region] { get }
    var currentRegion: Region? { get }

    /// The user's most recent location, if available.
    var currentLocation: CLLocation? { get }

    var automaticallySelectRegion: Bool { get set }

    func refreshRegions() async throws

    /// A ``currentRegion`` setter that is `async throws`.
    func setCurrentRegion(to newRegion: Region) async throws

    /// Adds the provided custom region to the RegionsService.
    func add(customRegion newRegion: Region) async throws

    /// Saves a new custom region using an identifier that is currently available.
    func addNewCustomRegion(_ makeRegion: (Int) -> Region) async throws

    /// Deletes the provided custom region.
    func delete(customRegion region: Region) async throws

    /// Fetches the agencies served by the OneBusAway server at `baseURL`.
    /// Used to validate a custom region's server before saving it.
    func fetchAgenciesWithCoverage(baseURL: URL) async throws -> [AgencyWithCoverage]

    /// Returns whether trip planning is enabled for the specified region.
    func isTripPlanningEnabled(for region: Region) -> Bool

    /// Sets trip planning enabled/disabled for the specified region.
    func setTripPlanningEnabled(_ enabled: Bool, for region: Region)
}

public extension RegionProvider {
    func addNewCustomRegion(_ makeRegion: (Int) -> Region) async throws {
        try await add(customRegion: makeRegion(unusedCustomRegionIdentifier(in: allRegions)))
    }
}

extension RegionProvider {
    func unusedCustomRegionIdentifier(in regions: [Region]) -> Int {
        let identifiers = Set(regions.map(\.regionIdentifier))
        // Watch bookmark synchronization stores region identifiers as Int32.
        var candidate: Int
        repeat {
            candidate = Int.random(in: 1_000...Int(Int32.max))
        } while identifiers.contains(candidate)
        return candidate
    }
}

//
//  RegionPickerCoordinator.swift
//  OBAKit
//
//  Created by Alan Chu on 1/19/23.
//

import CoreLocation
import OBAKitCore

/// The coordinator for a SwiftUI-friendly (`ObservableObject`) version of `RegionsServices`.
/// Under-the-hood, this class implements RegionsServiceDelegate, which subsequently publishes new values.
public class RegionPickerCoordinator: ObservableObject, RegionProvider, RegionsServiceDelegate {
    var regionsService: RegionsService
    var userDataStore: UserDataStore

    public init(regionsService: RegionsService, userDataStore: UserDataStore) {
        self.regionsService = regionsService
        self.userDataStore = userDataStore

        self.allRegions = regionsService.allRegions
        self.currentRegion = regionsService.currentRegion
        self.automaticallySelectRegion = regionsService.automaticallySelectRegion
        self.currentLocation = regionsService.currentLocation

        regionsService.addDelegate(self)
    }

    isolated deinit {
        regionsService.removeDelegate(self)
    }

    // MARK: - RegionProvider implementation
    @Published public private(set) var allRegions: [Region]
    @Published public private(set) var currentRegion: Region?
    @Published public var automaticallySelectRegion: Bool {
        didSet {
            regionsService.automaticallySelectRegion = automaticallySelectRegion
        }
    }

    public func refreshRegions() async throws {
        try await regionsService.refreshRegions()
    }

    public func setCurrentRegion(to newRegion: OBAKitCore.Region) async throws {
        await MainActor.run {
            regionsService.currentRegion = newRegion
        }
    }

    public func add(customRegion newRegion: OBAKitCore.Region) async throws {
        try await regionsService.add(customRegion: newRegion)
        try await selectAddedRegion(newRegion)
    }

    public func addNewCustomRegion(_ makeRegion: (Int) -> Region) async throws {
        // Keep allocating the identifier and saving the region in the same main actor turn.
        let newRegion = makeRegion(unusedCustomRegionIdentifier(in: regionsService.allRegions))
        try regionsService.saveCustomRegion(newRegion)
        try await selectAddedRegion(newRegion)
    }

    private func selectAddedRegion(_ newRegion: Region) async throws {
        await MainActor.run {
            self.allRegions = regionsService.allRegions
            self.automaticallySelectRegion = false
        }

        // Automatically set new regions to be the current region.
        try await setCurrentRegion(to: newRegion)
    }

    public func delete(customRegion region: OBAKitCore.Region) async throws {
        try await regionsService.delete(customRegion: region)

        await MainActor.run {
            self.allRegions = regionsService.allRegions
        }
    }

    /// Published so views that derive something from it redraw when a fix
    /// arrives. A pass-through to `regionsService.currentLocation` read the right
    /// value but never told SwiftUI it changed, so onboarding almost never showed
    /// the detected region.
    @Published public private(set) var currentLocation: CLLocation?

    public func fetchAgenciesWithCoverage(baseURL: URL) async throws -> [AgencyWithCoverage] {
        try await regionsService.fetchAgenciesWithCoverage(baseURL: baseURL)
    }

    // MARK: - RegionsServiceDelegate implementation
    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        Task { @MainActor in
            self.currentRegion = service.currentRegion
        }
    }

    public func regionsService(_ service: RegionsService, changedAutomaticRegionSelection value: Bool) {
        Task { @MainActor in
            if service.automaticallySelectRegion != self.automaticallySelectRegion {
                self.automaticallySelectRegion = service.automaticallySelectRegion
            }
        }
    }

    public func regionsService(_ service: RegionsService, updatedRegionsList regions: [Region]) {
        Task { @MainActor in
            self.allRegions = service.allRegions
        }
    }

    public func regionsService(_ service: RegionsService, updatedLocation location: CLLocation) {
        // Location fixes arrive about once a second. Republishing each one would
        // redraw onboarding and re-sort its nearest-first list under the rider's
        // finger, so only the first fix and real moves get through.
        if let currentLocation, location.distance(from: currentLocation) < Self.republishDistance {
            return
        }
        currentLocation = location
    }

    /// How far the rider has to move before `currentLocation` is republished.
    static let republishDistance: CLLocationDistance = 100

    public func regionsServiceUnableToSelectRegion(_ service: RegionsService) {
        Task { @MainActor in
            // Unable to automatically select a region.
            self.automaticallySelectRegion = false
        }
    }

    // MARK: - Trip Planning

    public func isTripPlanningEnabled(for region: Region) -> Bool {
        return userDataStore.isTripPlanningEnabled(for: region)
    }

    public func setTripPlanningEnabled(_ enabled: Bool, for region: Region) {
        userDataStore.setTripPlanningEnabled(enabled, for: region)
    }
}

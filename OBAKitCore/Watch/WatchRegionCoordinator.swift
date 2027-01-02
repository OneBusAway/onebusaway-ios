//
//  WatchRegionCoordinator.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation

/// Coordinates the watch host's active `Region` and `StandaloneAPIServiceProvider`
/// across `RegionsService` delegate callbacks and companion-synced fallbacks so
/// `currentRegion` and `apiService` never diverge.
@MainActor
public final class WatchRegionCoordinator: NSObject, RegionsServiceDelegate {
    public private(set) var currentRegion: Region?
    public private(set) var isRegionFromSync: Bool
    public var onCurrentRegionChanged: (@MainActor (Region?) -> Void)?
    public var onRegionsListChanged: (@MainActor ([Region]) -> Void)?
    public var onAutomaticSelectionChanged: (@MainActor (Bool) -> Void)?
    /// Called when complication timelines and configuration recommendations
    /// should refresh: when the active region identifier changes or when a
    /// synced bookmark payload is accepted without changing the region.
    public var onComplicationDataChanged: (@MainActor () -> Void)?

    private let regionsService: RegionsService
    private let apiServiceProvider: StandaloneAPIServiceProvider
    private let bookmarkStore: WatchBookmarkStore
    private let userDefaults: UserDefaults
    private var isApplyingSyncedRegion = false
    private var isPreservingSyncOrigin = false

    static let isRegionFromSyncUserDefaultsKey = "WatchAppHost.isRegionFromSync"

    public init(
        regionsService: RegionsService,
        apiServiceProvider: StandaloneAPIServiceProvider,
        bookmarkStore: WatchBookmarkStore,
        userDefaults: UserDefaults,
        onCurrentRegionChanged: (@MainActor (Region?) -> Void)? = nil
    ) {
        self.regionsService = regionsService
        self.apiServiceProvider = apiServiceProvider
        self.bookmarkStore = bookmarkStore
        self.userDefaults = userDefaults
        self.isRegionFromSync = userDefaults.bool(forKey: Self.isRegionFromSyncUserDefaultsKey)
        self.onCurrentRegionChanged = onCurrentRegionChanged

        if let syncedRegion = bookmarkStore.syncedRegion, syncedRegion.isCustom == true {
            do {
                try regionsService.saveCustomRegion(syncedRegion)
            } catch {
                Logger.error("WatchRegionCoordinator: Failed to register synced custom region: \(error)")
            }
        }

        let initialRegion = regionsService.currentRegion
        self.currentRegion = initialRegion
        super.init()

        self.apiServiceProvider.sync(with: initialRegion)
        regionsService.addDelegate(self)
    }

    /// Switches to `region` for an incoming deep link while preserving whether
    /// region selection originated from companion phone sync and leaving
    /// `automaticallySelectRegion` unchanged.
    public func applyDeepLinkRegion(_ region: Region) {
        let preservedSyncFlag = currentRegion == nil ? true : isRegionFromSync
        isPreservingSyncOrigin = true
        defer { isPreservingSyncOrigin = false }

        if region.isCustom == true {
            do {
                try regionsService.saveCustomRegion(region)
            } catch {
                Logger.error("WatchRegionCoordinator: Failed to register custom region for deep link: \(error)")
                return
            }
        }

        regionsService.currentRegion = region
        setRegionState(region, isFromSync: preservedSyncFlag)
    }

    /// Manually selects `region` for standalone watch operation, disabling
    /// automatic region selection so companion sync or missing location fixes
    /// will not override the user's explicit choice.
    public func selectRegionManually(_ region: Region) {
        if region.isCustom == true {
            do {
                try regionsService.saveCustomRegion(region)
            } catch {
                Logger.error("WatchRegionCoordinator: Failed to register custom region during manual selection: \(error)")
            }
        }

        regionsService.automaticallySelectRegion = false
        regionsService.currentRegion = region
        setRegionState(region, isFromSync: false)
    }

    /// Re-enables automatic region selection from location or companion sync.
    public func enableAutomaticRegionSelection() {
        regionsService.automaticallySelectRegion = true

        if regionsService.physicallyLocatedRegion != nil {
            setRegionFromSync(false)
            return
        }

        if let syncedRegion = validSyncedFallback(in: regionsService), applySyncedRegion(syncedRegion) {
            return
        }

        // No location fix and no synced fallback: drop the manual pick so the
        // watch returns to automatic standby and accepts later phone payloads.
        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        ResolvedRegionStore(userDefaults: userDefaults).write(nil)
        setRegionState(nil, isFromSync: true)
    }

    /// Applies the region from the same snapshot the bookmark store accepted.
    /// A repeated payload can still restore the previously accepted region.
    @discardableResult
    public func applySyncedPayload(_ payload: WatchSyncPayload) -> Bool {
        let previousRegionID = currentRegion?.regionIdentifier
        let updated = bookmarkStore.update(payload: payload)
        if let region = bookmarkStore.syncedRegion {
            applySyncedRegionIfNeeded(region)
        }
        if updated && currentRegion?.regionIdentifier == previousRegionID {
            onComplicationDataChanged?()
        }
        return updated
    }

    /// Applies `region` received from the companion app when no region is
    /// currently selected or the active selection already originated from sync.
    @discardableResult
    public func applySyncedRegionIfNeeded(_ region: Region) -> Bool {
        guard currentRegion == nil || isRegionFromSync,
              isValidSyncedRegion(region, in: regionsService) else {
            return false
        }
        return applySyncedRegion(region)
    }

    private func isValidSyncedRegion(_ region: Region, in service: RegionsService) -> Bool {
        if region.isCustom == true {
            return true
        }
        if RegionsService.isDroppedRegionIdentifier(region.regionIdentifier, userDefaults: userDefaults) {
            return false
        }
        if service.canTrustRegionsList {
            return service.regions.contains { $0.regionIdentifier == region.regionIdentifier }
        }
        return true
    }

    private func validSyncedFallback(in service: RegionsService) -> Region? {
        guard let syncedRegion = bookmarkStore.syncedRegion,
              isValidSyncedRegion(syncedRegion, in: service) else {
            return nil
        }
        return syncedRegion
    }

    @discardableResult
    private func applySyncedRegion(_ region: Region) -> Bool {
        isApplyingSyncedRegion = true
        defer { isApplyingSyncedRegion = false }

        if region.isCustom == true {
            do {
                try regionsService.saveCustomRegion(region)
            } catch {
                Logger.error("WatchRegionCoordinator: Failed to register custom region during sync: \(error)")
                return false
            }
        }

        regionsService.currentRegion = region
        setRegionState(region, isFromSync: true)
        return true
    }

    private func setRegionState(_ region: Region?, isFromSync: Bool) {
        let regionChanged = currentRegion != region
        let regionIdentifierChanged = currentRegion?.regionIdentifier != region?.regionIdentifier
        currentRegion = region
        apiServiceProvider.sync(with: region)
        setRegionFromSync(isFromSync)
        if regionChanged {
            onCurrentRegionChanged?(region)
        }
        if regionIdentifierChanged {
            onComplicationDataChanged?()
        }
    }

    private func setRegionFromSync(_ newValue: Bool) {
        isRegionFromSync = newValue
        userDefaults.set(newValue, forKey: Self.isRegionFromSyncUserDefaultsKey)
    }

    // MARK: - RegionsServiceDelegate

    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        let preserveSync = isApplyingSyncedRegion || isPreservingSyncOrigin
        setRegionState(region, isFromSync: preserveSync ? isRegionFromSync : false)
    }

    public func regionsServiceUnableToSelectRegion(_ service: RegionsService) {
        if let syncedRegion = validSyncedFallback(in: service), applySyncedRegion(syncedRegion) {
            return
        }
        setRegionState(nil, isFromSync: isApplyingSyncedRegion ? isRegionFromSync : false)
    }

    public func regionsService(_ service: RegionsService, updatedLocation location: CLLocation) {
        // If `unableToSelectRegion` previously cleared `currentRegion` and `apiService`,
        // re-entering the stored region won't fire `updatedRegion` because
        // `RegionsService.currentRegion`'s setter skips unchanged identifiers.
        guard currentRegion == nil,
              service.automaticallySelectRegion,
              let locatedRegion = service.physicallyLocatedRegion else {
            return
        }
        setRegionState(locatedRegion, isFromSync: false)
    }

    public func regionsService(_ service: RegionsService, updatedRegionsList regions: [Region]) {
        onRegionsListChanged?(service.allRegions)
        guard currentRegion != nil else {
            apiServiceProvider.sync(with: nil)
            return
        }

        if let serviceRegion = service.currentRegion {
            setRegionState(serviceRegion, isFromSync: isRegionFromSync)
        } else if let syncedRegion = validSyncedFallback(in: service), applySyncedRegion(syncedRegion) {
            return
        } else {
            setRegionState(nil, isFromSync: false)
        }
    }

    public func regionsService(_ service: RegionsService, updatedCustomRegions regions: [Region]) {
        onRegionsListChanged?(service.allRegions)
    }

    public func regionsService(_ service: RegionsService, changedAutomaticRegionSelection value: Bool) {
        onAutomaticSelectionChanged?(value)
    }
}

//
//  RegionsService.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import Synchronization

@objc(OBARegionsServiceDelegate)
@MainActor
public protocol RegionsServiceDelegate {
    @objc optional func regionsServiceUnableToSelectRegion(_ service: RegionsService)
    @objc optional func regionsService(_ service: RegionsService, updatedRegionsList regions: [Region])
    @objc optional func regionsService(_ service: RegionsService, willUpdateToRegion region: Region)
    @objc optional func regionsService(_ service: RegionsService, updatedRegion region: Region)
    @objc optional func regionsService(_ service: RegionsService, changedAutomaticRegionSelection value: Bool)

    /// A custom region was added, replaced, or deleted. `updatedRegion` does not
    /// cover this: editing the *current* custom region keeps its identifier, so
    /// the `currentRegion` setter never fires.
    @objc optional func regionsService(_ service: RegionsService, updatedCustomRegions regions: [Region])

    /// A requested custom-region deletion succeeded. The identifier remains
    /// available even when loading the remaining custom regions fails.
    @objc optional func regionsService(_ service: RegionsService, deletedCustomRegionIdentifier identifier: RegionIdentifier)

    /// This delegate method is called when the region list update is cancelled before retrieving data.
    ///
    /// The update will be cancelled when the regions list has been updated within the past day, and an update is not forced.
    /// - parameter service: The `RegionsService` object.
    @objc optional func regionsServiceListUpdateCancelled(_ service: RegionsService)

    @objc optional func regionsService(_ service: RegionsService, displayError error: Error)

    /// The device's location changed. `currentLocation` already holds it.
    ///
    /// Lets a delegate that shows something derived from the location (the
    /// onboarding region picker's "Detected near you" card and nearest-first
    /// list) redraw when the first fix arrives, rather than only when a regions
    /// refresh happens to land after it.
    @objc optional func regionsService(_ service: RegionsService, updatedLocation location: CLLocation)
}

/// Manages the app's list of `Region`s, including list updates, and which `Region` the user is currently located in.
@MainActor
public class RegionsService: NSObject, LocationServiceDelegate {

    /// Fallback API settings used by `fetchAgenciesWithCoverage(baseURL:)` when
    /// `apiService` is `nil` (for example, when `regionsBaseURL` is not configured).
    public struct CustomRegionProbeConfiguration: Sendable {
        public let apiKey: String
        public let appVersion: String
        public let dataLoader: URLDataLoader

        public init(apiKey: String, appVersion: String, dataLoader: URLDataLoader) {
            self.apiKey = apiKey
            self.appVersion = appVersion
            self.dataLoader = dataLoader
        }
    }

    private let apiService: RegionsAPIService?
    private let locationService: LocationService
    private let userDefaults: UserDefaults
    private let bundledRegionsFilePath: String
    private let apiPath: String?

    private let fileStorage: RegionsFileStorageProtocol
    private let fixedRegionName: String?
    private let fixedRegionOBABaseURL: URL?
    private let customRegionProbeConfiguration: CustomRegionProbeConfiguration?

    /// In-memory cache for custom regions. Loaded lazily and invalidated whenever a custom region is added or deleted.
    /// Guarded by `Mutex` to prevent data races between CoreLocation callbacks and async mutation methods (`add`/`delete`).
    private let customRegionsCache = Mutex<[Region]?>(nil)

    private struct RegionFallback {
        let identifier: Int
        let data: Data?
        let region: Region?
    }

    private var currentRegionFallback: RegionFallback?

    /// Initializes a `RegionsService` object, which coordinates the current region, downloading new data, and storage.
    /// - Parameters:
    ///   - apiService: Retrieves new data from the region server and turns it into models.
    ///   - locationService: A location service object.
    ///   - userDefaults: The user defaults object.
    ///   - bundledRegionsFilePath: The path to the bundled regions file. It is probably named "regions.json" or something similar.
    ///   - apiPath: The path to the remote regions.json file on the server. e.g. /path/to/regions.json
    ///   - fileStorage: The file-based storage implementation. Defaults to `RegionsFileStorage`.
    ///   - delegate: A delegate object for callbacks.
    ///   - fixedRegionName: A region name from `OBAKitConfig` to auto-select, bypassing the region picker.
    ///   - fixedRegionOBABaseURL: A fallback OBA base URL used when `fixedRegionName` doesn't match any known region.
    ///   - customRegionProbeConfiguration: Fallback API key, app version, and data loader used by
    ///     `fetchAgenciesWithCoverage(baseURL:)` when `apiService` is `nil`. Hosts where `regionsBaseURL`
    ///     can be `nil` must pass this; otherwise coverage probes fall back to `URLSession.shared` with no API key.
    public init(apiService: RegionsAPIService?, locationService: LocationService, userDefaults: UserDefaults, bundledRegionsFilePath: String, apiPath: String?, fileStorage: RegionsFileStorageProtocol = RegionsFileStorage(), delegate: RegionsServiceDelegate? = nil, fixedRegionName: String? = nil, fixedRegionOBABaseURL: URL? = nil, customRegionProbeConfiguration: CustomRegionProbeConfiguration? = nil) {
        self.apiService = apiService
        self.locationService = locationService
        self.userDefaults = userDefaults
        self.bundledRegionsFilePath = bundledRegionsFilePath
        self.apiPath = apiPath
        self.fileStorage = fileStorage

        self.fixedRegionName = fixedRegionName
        self.fixedRegionOBABaseURL = fixedRegionOBABaseURL
        self.customRegionProbeConfiguration = customRegionProbeConfiguration

        self.userDefaults.register(defaults: [
            RegionsService.automaticallySelectRegionUserDefaultsKey: true,
            RegionsService.alwaysRefreshRegionsOnLaunchUserDefaultsKey: false
        ])

        // One-time migration from UserDefaults to disk-based storage.
        RegionsService.migrateFromUserDefaultsIfNeeded(userDefaults: userDefaults, fileStorage: fileStorage)

        let loadedStoredRegions = RegionsService.loadStoredRegions(from: fileStorage)
        if let loadedStoredRegions, !loadedStoredRegions.isEmpty {
            self.regions = loadedStoredRegions
            self.hasCompletedSuccessfulRefresh = userDefaults.bool(forKey: RegionsService.hasCompletedSuccessfulRefreshUserDefaultsKey)
                || userDefaults.object(forKey: RegionsService.regionsUpdatedAtUserDefaultsKey) != nil
        }
        else {
            self.regions = RegionsService.bundledRegions(path: bundledRegionsFilePath)
            self.hasCompletedSuccessfulRefresh = false
        }

        super.init()

        // A saved successful list may predate dropped-region tracking.
        clearedRetiredRegionIdentifierOnInit = clearRetiredRegionFallback()

        if let delegate { addDelegate(delegate) }

        let autoSelectRegion = userDefaults.bool(forKey: RegionsService.automaticallySelectRegionUserDefaultsKey) || currentRegion == nil
        let autoSelectionRegions = self.autoSelectionRegions

        if autoSelectRegion, let location = locationService.currentLocation {
            currentRegion = RegionsService.firstRegion(in: autoSelectionRegions, containing: location)
        }

        // Fixed region from OBAKitConfig: match by name, then fall back to URL.
        // See: https://github.com/OneBusAway/onebusaway-ios/issues/608
        if currentRegion == nil, let fixedName = fixedRegionName {
            let match = self.regions.first(where: { $0.name == fixedName })
                ?? self.regions.first(where: { fixedRegionOBABaseURL != nil && $0.OBABaseURL == fixedRegionOBABaseURL })

            if let match {
                currentRegion = match
                userDefaults.set(false, forKey: RegionsService.automaticallySelectRegionUserDefaultsKey)
            } else {
                Logger.error("Fixed region '\(fixedName)' not found in bundled or stored regions")
            }
        }

        // Auto-select when only one active region is available.
        if currentRegion == nil {
            let activeRegions = autoSelectionRegions.filter { $0.isActive }
            if activeRegions.count == 1, let onlyRegion = activeRegions.first {
                currentRegion = onlyRegion
            }
        }

        self.locationService.addDelegate(self)
    }

    // MARK: - Delegates

    private let delegates = NSHashTable<RegionsServiceDelegate>.weakObjects()

    public func addDelegate(_ delegate: RegionsServiceDelegate) {
        delegates.add(delegate)
    }

    public func removeDelegate(_ delegate: RegionsServiceDelegate) {
        delegates.remove(delegate)
    }

    private func notifyDelegatesRegionChanged(_ region: Region, isEditing: Bool = false) {
        let previousIsEditing = isEditingCurrentRegion
        isEditingCurrentRegion = isEditing
        defer { isEditingCurrentRegion = previousIsEditing }

        for delegate in delegates.allObjects {
            delegate.regionsService?(self, willUpdateToRegion: region)
        }

        for delegate in delegates.allObjects {
            delegate.regionsService?(self, updatedRegion: region)
        }
    }

    private func notifyDelegatesRegionsListUpdated() {
        for delegate in delegates.allObjects {
            delegate.regionsService?(self, updatedRegionsList: regions)
        }
    }

    private func notifyDelegatesUnableToSelectRegion() {
        for delegate in delegates.allObjects {
            delegate.regionsServiceUnableToSelectRegion?(self)
        }
    }

    private func notifyDelegatesRegionListUpdateCancelled() {
        for delegate in delegates.allObjects {
            delegate.regionsServiceListUpdateCancelled?(self)
        }
    }

    private func notifyDelegatesAutomaticallySelectRegionChanged(value: Bool) {
        for delegate in delegates.allObjects {
            delegate.regionsService?(self, changedAutomaticRegionSelection: value)
        }
    }

    private func notifyDelegatesDisplayError(_ error: Error) {
        for delegate in delegates.allObjects {
            delegate.regionsService?(self, displayError: error)
        }
    }

    private func notifyDelegatesCustomRegionsUpdated() {
        let customRegions = self.customRegions
        for delegate in delegates.allObjects {
            delegate.regionsService?(self, updatedCustomRegions: customRegions)
        }
    }

    // MARK: - Regions Data

    /// Tracks whether a network refresh of the regions list has ever succeeded.
    ///
    /// Persisted under `hasCompletedSuccessfulRefreshUserDefaultsKey`, and also seeded from
    /// `regionsUpdatedAtUserDefaultsKey` when stored regions load from disk, so it lasts across
    /// launches. It starts false when the app falls back to the bundled regions, until a refresh succeeds.
    private var hasCompletedSuccessfulRefresh: Bool = false

    /// Whether the last network refresh of the regions list failed.
    public private(set) var lastRefreshFailed: Bool = false

    /// Whether the current regions list is trusted. Once any refresh has succeeded, trust lasts
    /// across launches. The list is untrusted while `lastRefreshFailed` is true, or when the app
    /// falls back to the bundled regions.
    var canTrustRegionsList: Bool {
        hasCompletedSuccessfulRefresh && !lastRefreshFailed
    }

    public private(set) var regions: [Region] {
        didSet {
            currentRegionFallback = nil
            if regions.count > 0 {
                storeRegions()
                // Record any retired-region dropped marker before notifying delegates so
                // region-scoped extensions reloading from `updatedRegionsList` never fall
                // back to the bundled regions file for a just-retired region (#2006).
                clearRetiredRegionFallback()
                notifyDelegatesRegionsListUpdated()
                updateCurrentRegionFromLocation()
            }
        }
    }

    /// The app's currently-selected `Region`.
    ///
    /// The region identifier is persisted in `UserDefaults`. On read, the full `Region` is
    /// looked up by identifier in the known regions list. If the identifier cannot be found in the
    /// current regions list and the list cannot be trusted (while `lastRefreshFailed` is true, or when
    /// the app has fallen back to the bundled regions), the getter falls back to the cached copy
    /// in `ResolvedRegionStore` to preserve the user's selection offline or during network outages.
    /// Once a network refresh succeeds, the regions list is trusted: if the stored identifier is not
    /// in the updated regions list (e.g. after a region is retired or deleted from the server), the
    /// getter returns `nil` and the cached copy is cleared. The same cleanup also runs at launch
    /// when the saved list is trusted. A region recorded as dropped stays `nil` while the list is
    /// untrusted, even if the bundled regions still include it.
    ///
    /// - Note: The getter returns `nil` when no region has been selected yet, when the stored
    ///   identifier cannot be resolved and no valid fallback exists, or after a trusted refresh shows
    ///   the region no longer exists. The setter silently ignores `nil` — assigning `nil` has no
    ///   effect and does not clear the stored identifier.
    public var currentRegion: Region? {
        get {
            guard let identifier = userDefaults.object(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) as? Int else {
                return nil
            }
            if let region = find(id: identifier) {
                // An untrusted list, such as the bundled one, can still hold a retired region.
                if !canTrustRegionsList, region.isCustom != true,
                   RegionsService.isDroppedRegionIdentifier(identifier, userDefaults: userDefaults) {
                    return nil
                }
                return region
            }

            if !canTrustRegionsList {
                if RegionsService.isDroppedRegionIdentifier(identifier, userDefaults: userDefaults) {
                    return nil
                }
                let data = userDefaults.data(forKey: ResolvedRegionStore.defaultsKey)
                if let cached = currentRegionFallback,
                   cached.identifier == identifier, cached.data == data {
                    return cached.region
                }

                let fallbackStore = ResolvedRegionStore(userDefaults: userDefaults)
                let fallbackRegion = fallbackStore.region(bundledRegionsFilePath: bundledRegionsFilePath)
                    .flatMap { $0.regionIdentifier == identifier ? $0 : nil }
                currentRegionFallback = RegionFallback(identifier: identifier, data: data, region: fallbackRegion)
                return fallbackRegion
            }

            return nil
        }
        set {
            guard let newValue else { return }

            let storedIdentifier = userDefaults.object(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) as? Int
            guard newValue.regionIdentifier != storedIdentifier else { return }

            RegionsService.removeDroppedRegionIdentifier(newValue.regionIdentifier, userDefaults: userDefaults)

            userDefaults.set(newValue.regionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
            notifyDelegatesRegionChanged(newValue)
        }
    }

    private var autoSelectionRegions: [Region] {
        guard !canTrustRegionsList else { return regions }
        return regions.filter {
            $0.isCustom == true || !RegionsService.isDroppedRegionIdentifier($0.regionIdentifier, userDefaults: userDefaults)
        }
    }

    /// The `Region`, if one exists, that the user is physically located in. Note that this may be different from `currentRegion`.
    public var physicallyLocatedRegion: Region? {
        guard let location = locationService.currentLocation else {
            return nil
        }

        return RegionsService.firstRegion(in: autoSelectionRegions, containing: location)
    }

    public var automaticallySelectRegion: Bool {
        get {
            userDefaults.bool(forKey: RegionsService.automaticallySelectRegionUserDefaultsKey)
        }
        set {
            userDefaults.set(newValue, forKey: RegionsService.automaticallySelectRegionUserDefaultsKey)
            if newValue {
                // When this value toggles to true, we should refresh the current region.
                updateCurrentRegionFromLocation()
            }
            notifyDelegatesAutomaticallySelectRegionChanged(value: newValue)
        }
    }

    public func find(id: Int) -> Region? {
        if let region = regions.first(where: { $0.regionIdentifier == id }) {
            return region
        } else {
            return customRegions.first { $0.regionIdentifier == id }
        }
    }

    // MARK: - Custom Regions

    /// True during callbacks for configuration changes to the selected region,
    /// such as a saved custom region edit or a published server address change.
    /// The callbacks rebuild services. Delegates can skip actions specific to
    /// selecting a different region while this flag is set.
    public private(set) var isEditingCurrentRegion = false

    /// Synchronously saves a custom region, replacing a saved one with the same
    /// identifier, and tells delegates the custom regions changed. When the
    /// stored current region identifier is this region's, it also sends the
    /// region-change callbacks: with `isEditingCurrentRegion` set if the region
    /// was already current, and without it if this save is what lets the stored
    /// identifier resolve. Does nothing for a region that isn't custom.
    /// - throws: Persistence storage errors.
    public func saveCustomRegion(_ region: Region) throws {
        guard region.isCustom == true else { return }
        let wasCurrent = currentRegion?.regionIdentifier == region.regionIdentifier
        try fileStorage.saveCustomRegion(region)
        customRegionsCache.withLock { $0 = nil }
        notifyDelegatesCustomRegionsUpdated()

        let storedIdentifier = userDefaults.object(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) as? Int
        if storedIdentifier == region.regionIdentifier {
            notifyDelegatesRegionChanged(region, isEditing: wasCurrent)
        }
    }

    /// Forwards to `saveCustomRegion(_:)`, for apps that still call the old name.
    @available(*, deprecated, renamed: "saveCustomRegion(_:)")
    public func registerCustomRegionIfNeeded(_ region: Region) throws {
        try saveCustomRegion(region)
    }

    /// Adds the provided custom region to the RegionsService.
    /// If an existing custom region with the same `regionIdentifier` exists, the new region replaces the existing region.
    /// - throws: Persistence storage errors.
    public func add(customRegion newRegion: Region) async throws {
        try saveCustomRegion(newRegion)
    }

    /// Deletes the custom region. If the region could not be found, this method exits normally.
    /// - parameter customRegion: The custom region to delete.
    /// - throws: If `customRegion` is the currently selected region, this method will throw.
    public func delete(customRegion: Region) async throws {
        try await delete(customRegionIdentifier: customRegion.regionIdentifier)
    }

    /// Deletes the custom region with the matching identifier. If a region with the given identifier could not be found, this method exits normally.
    /// - parameter identifier: The region identifier used to find the custom region to delete.
    /// - throws: If the custom region cannot be deleted.
    public func delete(customRegionIdentifier identifier: RegionIdentifier) async throws {
        guard self.currentRegion?.regionIdentifier != identifier else {
            throw UnstructuredError(
                "Cannot delete the current selected region",
                recoverySuggestion: "Choose a different region to be the currently selected region, before deleting this region.")
        }

        try fileStorage.deleteCustomRegion(identifier: identifier)
        customRegionsCache.withLock { $0 = nil }
        notifyDelegatesCustomRegionsUpdated()
        for delegate in delegates.allObjects {
            delegate.regionsService?(self, deletedCustomRegionIdentifier: identifier)
        }
    }

    public var customRegions: [Region] {
        customRegionsCache.withLock { cached in
            if let cached { return cached }
            do {
                let loaded = try fileStorage.loadCustomRegions()
                cached = loaded
                return loaded
            } catch {
                Logger.error("RegionsService: Failed to load custom regions: \(error)")
                // Deliberately not cached, unlike a successful load: the next access retries.
                return []
            }
        }
    }

    public var allRegions: [Region] {
        return regions + customRegions
    }

    /// Region IDs the app knows about, or nil when the list can't be trusted.
    /// Returns nil when the server list is untrusted, the custom-region file
    /// failed to load, or any custom-region file failed to read or decode, so
    /// callers never retire a region on the basis of a failed or partial read:
    /// a failed load looks like "no custom regions", and the prune would then
    /// treat every custom region's cache, including the selected one, as
    /// retired. One read decides both that custom regions are readable and
    /// what they are, mirroring `clearRetiredRegionFallback`. A legitimately
    /// empty custom-regions directory is a complete load and still returns
    /// the server regions' identifiers.
    /// This reads the custom-region file from disk on the main thread on every
    /// call. That is fine for launch and prune, but if anything starts calling
    /// it on a hot path it would be worth caching.
    var trustedKnownRegionIDs: Set<Int>? {
        guard canTrustRegionsList else { return nil }
        guard let loaded = try? fileStorage.loadCustomRegionsWithCompleteness(), loaded.complete else { return nil }
        let all = regions + loaded.regions
        return all.isEmpty ? nil : Set(all.map(\.regionIdentifier))
    }

    /// The user's most recent location, if available.
    public var currentLocation: CLLocation? {
        locationService.currentLocation
    }

    /// Contacts the OneBusAway server at `baseURL` and returns the agencies it serves.
    ///
    /// Use this to verify that `baseURL` points at a working OneBusAway server before
    /// saving a custom region for it.
    public func fetchAgenciesWithCoverage(baseURL: URL) async throws -> [AgencyWithCoverage] {
        try await makeCoverageService(baseURL: baseURL).getAgenciesWithCoverage().list
    }

    /// Builds the `RESTAPIService` used to probe a candidate custom region server.
    ///
    /// Precedence: `apiService` (preserves existing behavior when a regions server is
    /// configured) → `customRegionProbeConfiguration` (supplies app credentials and
    /// loader when `regionsBaseURL` is `nil`) → legacy unauthenticated fallback.
    func makeCoverageService(baseURL: URL) -> RESTAPIService {
        if let existing = apiService {
            let config = existing.configuration
            let configuration = APIServiceConfiguration(
                baseURL: baseURL,
                apiKey: config.apiKey,
                uuid: config.uuid,
                appVersion: config.appVersion,
                regionIdentifier: nil
            )
            return RESTAPIService(configuration, dataLoader: existing.dataLoader)
        }

        if let probe = customRegionProbeConfiguration {
            let configuration = APIServiceConfiguration(
                baseURL: baseURL,
                apiKey: probe.apiKey,
                uuid: UserUUID.value(in: userDefaults),
                appVersion: probe.appVersion,
                regionIdentifier: nil
            )
            return RESTAPIService(configuration, dataLoader: probe.dataLoader)
        }

        let configuration = APIServiceConfiguration(
            baseURL: baseURL,
            uuid: UserUUID.value(in: userDefaults),
            regionIdentifier: nil
        )
        return RESTAPIService(configuration, dataLoader: URLSession.shared)
    }

    // MARK: - Region Data Storage — UserDefaults Keys

    public static let alwaysRefreshRegionsOnLaunchUserDefaultsKey = "OBAAlwaysRefreshRegionsOnLaunchUserDefaultsKey"
    static let automaticallySelectRegionUserDefaultsKey = "OBAAutomaticallySelectRegionUserDefaultsKey"
    /// Readable off the main actor: App Intent entity queries are `nonisolated`
    /// and must look up the same key the service writes.
    public nonisolated static let currentRegionIdentifierUserDefaultsKey = "OBACurrentRegionIdentifierUserDefaultsKey"
    public nonisolated static let hasCompletedSuccessfulRefreshUserDefaultsKey = "OBAHasCompletedSuccessfulRefreshUserDefaultsKey"
    public nonisolated static let droppedRegionIdentifiersUserDefaultsKey = "OBADroppedRegionIdentifiersUserDefaultsKey"
    static let regionsUpdatedAtUserDefaultsKey = "OBARegionsUpdatedAtUserDefaultsKey"

    public nonisolated static func recordDroppedRegionIdentifier(_ identifier: Int, userDefaults: UserDefaults) {
        var dropped = userDefaults.array(forKey: droppedRegionIdentifiersUserDefaultsKey) as? [Int] ?? []
        if !dropped.contains(identifier) {
            dropped.append(identifier)
            userDefaults.set(dropped, forKey: droppedRegionIdentifiersUserDefaultsKey)
        }
    }

    public nonisolated static func isDroppedRegionIdentifier(_ identifier: Int, userDefaults: UserDefaults) -> Bool {
        let dropped = userDefaults.array(forKey: droppedRegionIdentifiersUserDefaultsKey) as? [Int] ?? []
        return dropped.contains(identifier)
    }

    public nonisolated static func removeDroppedRegionIdentifier(_ identifier: Int, userDefaults: UserDefaults) {
        guard var dropped = userDefaults.array(forKey: droppedRegionIdentifiersUserDefaultsKey) as? [Int],
              let index = dropped.firstIndex(of: identifier) else { return }
        dropped.remove(at: index)
        userDefaults.set(dropped, forKey: droppedRegionIdentifiersUserDefaultsKey)
    }

    // Legacy keys — kept only for the one-time migration read; not written after migration.
    static let legacyStoredRegionsUserDefaultsKey = "OBAStoredRegionsUserDefaultsKey"
    static let legacyStoredCustomRegionsUserDefaultsKey = "OBAStoredCustomRegionsUserDefaultsKey"
    static let legacyCurrentRegionUserDefaultsKey = "OBACurrentRegionUserDefaultsKey"

    // MARK: - Save Regions

    private func storeRegions() {
        do {
            try fileStorage.saveDefaultRegions(regions)
            userDefaults.set(Date(), forKey: RegionsService.regionsUpdatedAtUserDefaultsKey)
        }
        catch {
            Logger.error("RegionsService: Unable to write regions to disk: \(error)")
        }
    }

    // MARK: - Load Stored Regions

    private class func loadStoredRegions(from fileStorage: RegionsFileStorageProtocol) -> [Region]? {
        do {
            let regions = try fileStorage.loadDefaultRegions()
            if let regions = regions, !regions.isEmpty {
                return regions
            }
            return nil
        } catch {
            Logger.error("RegionsService: Unable to load regions from disk: \(error)")
            return nil
        }
    }

    // MARK: - UserDefaults → Disk Migration

    /// Performs a one-time migration of region data from the legacy UserDefaults
    /// storage format to the new disk-based storage format.
    ///
    /// After migrating, the legacy UserDefaults keys are removed so this runs only once.
    ///
    /// Internal (not private) so the migration paths can be unit tested directly.
    static func migrateFromUserDefaultsIfNeeded(userDefaults: UserDefaults, fileStorage: RegionsFileStorageProtocol) {
        let decoder = PropertyListDecoder()
        migrateDefaultRegions(userDefaults: userDefaults, fileStorage: fileStorage, decoder: decoder)
        migrateCustomRegions(userDefaults: userDefaults, fileStorage: fileStorage, decoder: decoder)
        migrateCurrentRegion(userDefaults: userDefaults, decoder: decoder)
    }

    /// Migrates the downloaded server region list from UserDefaults to disk.
    ///
    /// The legacy key is removed only after a successful disk write, so a failed write
    /// retries automatically on the next launch.
    private static func migrateDefaultRegions(userDefaults: UserDefaults, fileStorage: RegionsFileStorageProtocol, decoder: PropertyListDecoder) {
        guard let data = userDefaults.data(forKey: legacyStoredRegionsUserDefaultsKey) else { return }

        guard let regions = try? decoder.decode([Region].self, from: data) else {
            Logger.error("RegionsService: Could not decode legacy regions data (\(data)); discarding.")
            userDefaults.removeObject(forKey: legacyStoredRegionsUserDefaultsKey)
            return
        }

        guard !regions.isEmpty else {
            // Decoded successfully but no regions present — nothing to migrate; clear the key.
            userDefaults.removeObject(forKey: legacyStoredRegionsUserDefaultsKey)
            return
        }

        do {
            try fileStorage.saveDefaultRegions(regions)
            Logger.info("RegionsService: Migrated \(regions.count) regions from UserDefaults to disk.")
            userDefaults.removeObject(forKey: legacyStoredRegionsUserDefaultsKey)
        } catch {
            Logger.error("RegionsService: Migration failed for default regions: \(error)")
        }
    }

    /// Migrates custom regions from UserDefaults to disk, one region at a time.
    ///
    /// The legacy key is removed only if every region was saved successfully. If any
    /// save fails, the key is left intact so the full migration retries on the next launch.
    private static func migrateCustomRegions(userDefaults: UserDefaults, fileStorage: RegionsFileStorageProtocol, decoder: PropertyListDecoder) {
        guard let data = userDefaults.data(forKey: legacyStoredCustomRegionsUserDefaultsKey) else { return }

        guard let regions = try? decoder.decode([Region].self, from: data) else {
            Logger.error("RegionsService: Could not decode legacy custom regions data (\(data)); discarding.")
            userDefaults.removeObject(forKey: legacyStoredCustomRegionsUserDefaultsKey)
            return
        }

        let failedCount = regions.reduce(0) { count, region in
            do {
                try fileStorage.saveCustomRegion(region)
                return count
            } catch {
                Logger.error("RegionsService: Migration failed for custom region '\(region)': \(error)")
                return count + 1
            }
        }

        guard failedCount == 0 else { return }

        if !regions.isEmpty {
            Logger.info("RegionsService: Migrated \(regions.count) custom regions from UserDefaults to disk.")
        }
        userDefaults.removeObject(forKey: legacyStoredCustomRegionsUserDefaultsKey)
    }

    /// Migrates the selected region from a full stored `Region` object to just its integer identifier.
    ///
    /// The legacy key is always removed after this runs — either the identifier was
    /// successfully written or the data is unreadable, so there is nothing to retry.
    private static func migrateCurrentRegion(userDefaults: UserDefaults, decoder: PropertyListDecoder) {
        guard let data = userDefaults.data(forKey: legacyCurrentRegionUserDefaultsKey) else { return }

        defer { userDefaults.removeObject(forKey: legacyCurrentRegionUserDefaultsKey) }

        guard let region = try? decoder.decode(Region.self, from: data) else {
            Logger.error("RegionsService: Could not decode legacy current region data (\(data)); discarding.")
            return
        }

        userDefaults.set(region.regionIdentifier, forKey: currentRegionIdentifierUserDefaultsKey)
    }

    // MARK: - Bundled Regions

    // swiftlint:disable force_try

    private static func bundledRegions(path: String) -> [Region] {
        let data = try! NSData(contentsOfFile: path) as Data
        let response = try! JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[Region]>.self, from: data)
        return response.list
    }

    // swiftlint:enable force_try

    // MARK: - Update Helpers

    /// Returns `true` if the list of `Region`s should be updated from the server.
    ///
    /// By default, this method only returns `true` if it has been at least a day since the last successful refresh,
    /// however you can override this to force it to update the list of `Region`s on every launch if you set the
    /// `UserDefaults` key `RegionsService.alwaysRefreshRegionsOnLaunchUserDefaultsKey` to `true`.
    /// You can set this value to `true` either through some console trickery, or by toggling the setting in the Settings controller
    /// when Debug Mode is enabled in the `MoreViewController`.
    var shouldUpdateRegionList: Bool {
        if userDefaults.bool(forKey: RegionsService.alwaysRefreshRegionsOnLaunchUserDefaultsKey) {
            return true
        }

        guard let lastUpdatedAt = userDefaults.object(forKey: RegionsService.regionsUpdatedAtUserDefaultsKey) as? Date else {
            return true
        }

        // True if it has been at least the number of seconds in a day since the last update.
        return abs(lastUpdatedAt.timeIntervalSinceNow) >= 86400
    }

    // MARK: - Public Methods

    /// Fetches the current list of `Region`s from the network.
    public func refreshRegions() async throws {
        guard let apiService, let apiPath else {
            return
        }

        do {
            let regions = try await apiService.getRegions(apiPath: apiPath).list
            guard !regions.isEmpty else {
                return
            }

            let previous = currentRegion
            hasCompletedSuccessfulRefresh = true
            userDefaults.set(true, forKey: RegionsService.hasCompletedSuccessfulRefreshUserDefaultsKey)
            lastRefreshFailed = false
            self.regions = regions

            // A new address for the selected region does not go through the
            // selection setter, which only sends callbacks when the ID changes.
            if let previous, let current = currentRegion,
               current.regionIdentifier == previous.regionIdentifier,
               current.OBABaseURL != previous.OBABaseURL {
                notifyDelegatesRegionChanged(current, isEditing: true)
            }
        } catch {
            lastRefreshFailed = true
            throw error
        }
    }

    /// If `init` found that the saved current region was retired, holds its identifier so
    /// `ResolvedRegionPersister` (constructed right after `RegionsService`) still detects the
    /// transition to `nil` and notifies region-scoped observers (#2006). This is set even when
    /// `ResolvedRegionStore` was already empty, because extensions were then resolving the
    /// retired region through the bundled regions file (#2013).
    private(set) var clearedRetiredRegionIdentifierOnInit: Int?

    @discardableResult
    private func clearRetiredRegionFallback() -> Int? {
        guard canTrustRegionsList,
              let identifier = userDefaults.object(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) as? Int else { return nil }

        if regions.contains(where: { $0.regionIdentifier == identifier }) {
            RegionsService.removeDroppedRegionIdentifier(identifier, userDefaults: userDefaults)
            return nil
        }

        // One read decides both that custom regions are readable and that this one is absent.
        guard let customRegions = try? fileStorage.loadCustomRegions(),
              !customRegions.contains(where: { $0.regionIdentifier == identifier }) else { return nil }

        // The selected custom region cannot be deleted, so a missing one means its file failed to load.
        let store = ResolvedRegionStore(userDefaults: userDefaults)
        let cached = store.storedRegion
        if let cached, cached.regionIdentifier == identifier, cached.isCustom == true { return nil }

        store.write(nil)
        RegionsService.recordDroppedRegionIdentifier(identifier, userDefaults: userDefaults)
        return identifier
    }

    /// Fetches the current list of `Region`s from the network.
    /// - Parameter forceUpdate: Forces an update of the regions list, even if the last update happened less than one day ago.
    public func updateRegionsList(forceUpdate: Bool = false) async {
        // only update once per day, unless forceUpdate is true.
        if !shouldUpdateRegionList && !forceUpdate {
            notifyDelegatesRegionListUpdateCancelled()
            return
        }

        do {
            try await refreshRegions()
            updateCurrentRegionFromLocation()
        } catch {
            notifyDelegatesDisplayError(error)
        }
    }

    // MARK: - LocationServiceDelegate

    public func locationService(_ service: LocationService, locationChanged location: CLLocation) {
        updateCurrentRegionFromLocation()
        for delegate in delegates.allObjects {
            delegate.regionsService?(self, updatedLocation: location)
        }
    }

    private class func firstRegion(in regions: [Region], containing location: CLLocation) -> Region? {
        return (regions.filter { $0.contains(location: location) }).first
    }

    /// Refreshes the `currentRegion` based upon the user's current location.
    /// - Note: If `locationService.currentLocation` returns `nil`, then this method will do nothing.
    public func updateCurrentRegionFromLocation() {
        // We can't do anything here if we can't get the user's current location.
        // Also, don't set the user's region if they've specifically told us not to.
        guard
            locationService.currentLocation != nil,
            automaticallySelectRegion
        else {
            return
        }

        // Prompt the user if their current location doesn't match a region.
        guard let newRegion = physicallyLocatedRegion else {
            notifyDelegatesUnableToSelectRegion()
            return
        }

        currentRegion = newRegion
    }
}

//
//  CoreAppConfig.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation

/// This is an application configuration object suitable for using in an
/// extension, non-graphical application, or basically anything that isn't
/// a traditional UIKit iOS app.
///
/// - Note: If you are building a traditional UIKit-based iOS app, check out
///         `OBAKit.AppConfig` instead. It offers additional features you'll
///         likely want to use in your app.
@objc(OBACoreAppConfig)
@MainActor
open class CoreAppConfig: NSObject {
    public let regionsBaseURL: URL?
    public let regionsAPIPath: String?
    public let apiKey: String
    public let appVersion: String
    public let queue: OperationQueue
    public let userDefaults: UserDefaults
    public let locationService: LocationService
    public let bundledRegionsFilePath: String
    public let dataLoader: URLDataLoader
    public let defaultArrivalDepartureFilter: ArrivalDepartureFilter

    /// UserDefaults key for the user's global arrival/departure filter preference.
    public static let arrivalDepartureFilterUserDefaultsKey = "CoreAppConfig.arrivalDepartureFilter"

    /// The name of a fixed region to auto-select at launch, bypassing the region picker.
    public let fixedRegionName: String?

    /// The OBA base URL for a fixed region, used as a fallback when `fixedRegionName` doesn't match.
    public let fixedRegionOBABaseURL: URL?

    /// Where the REST service records servers that lack `/api/ondemand`.
    /// Injectable so tests never share the process-wide cache.
    public let onDemandSupport: OnDemandSupport

    /// The stop cache database, or `nil` to open the shared file in
    /// Application Support. Injectable so tests never share that file.
    public let stopCacheDatabase: StopCacheDatabase?

    /// Where bookmarked stops' departures and timetables are saved for offline
    /// use, or `nil` to neither save them nor fall back to them. Injectable so
    /// tests never share the app's Caches folder.
    public let savedArrivals: SavedArrivalsStore?

    /// The network retry policy for transient errors on idempotent REST requests.
    public let retryPolicy: RetryPolicy

    /// Persistence backend for default and custom regions. Injectable so tests never
    /// share the on-disk regions directory.
    public let regionsFileStorage: RegionsFileStorageProtocol

    /// Network path policy driving adaptive polling cadence and background sync deferral.
    /// When `nil`, `CoreApplication` creates and owns its own policy instance.
    public let networkPathPolicy: NetworkPathPolicy?

    /// Convenience initializer that pulls from the host application's main `Bundle`.
    /// - Parameter appBundle: The application `Bundle` from which initialization properties will be extracted.
    /// - Parameter userDefaults: The user defaults object.
    /// - Parameter bundledRegionsFilePath: The path to the `regions.json` file in the app bundle.
    /// - Parameter retryPolicy: The retry policy for network requests.
    public convenience init(
        appBundle: Bundle,
        userDefaults: UserDefaults,
        bundledRegionsFilePath: String,
        retryPolicy: RetryPolicy = .standard
    ) {
        self.init(
            regionsBaseURL: appBundle.regionsServerBaseAddress!,
            apiKey: appBundle.restServerAPIKey!,
            appVersion: appBundle.appVersion,
            userDefaults: userDefaults,
            queue: OperationQueue(),
            locationService: LocationService(userDefaults: userDefaults, locationManager: CLLocationManager()),
            bundledRegionsFilePath: bundledRegionsFilePath,
            regionsAPIPath: appBundle.regionsServerAPIPath!,
            dataLoader: URLSession.shared,
            fixedRegionName: appBundle.fixedRegionName,
            fixedRegionOBABaseURL: appBundle.fixedRegionOBABaseURL,
            defaultArrivalDepartureFilter: appBundle.defaultArrivalDepartureFilter,
            savedArrivals: .appDefault,
            retryPolicy: retryPolicy
        )
    }

    /// This initializer will let you specify all properties.
    /// - Parameter regionsBaseURL: The base URL for the Regions server.
    /// - Parameter apiKey: Your API key for the REST API server.
    /// - Parameter appVersion: The version of the app.
    /// - Parameter userDefaults: The user defaults object.
    /// - Parameter queue: An operation queue.
    /// - Parameter locationService: The location service object.
    /// - Parameter bundledRegionsFilePath: The path to the `regions.json` file in the app bundle.
    /// - Parameter regionsAPIPath: The API Path on the Regions server to the regions file.
    /// - Parameter onDemandSupport: Where the REST service records servers that lack `/api/ondemand`.
    /// - Parameter stopCacheDatabase: The stop cache database, or `nil` for the shared file.
    /// - Parameter savedArrivals: Where bookmarks' departures are saved for offline use, or `nil` for none.
    /// - Parameter retryPolicy: The retry policy for network requests.
    /// - Parameter regionsFileStorage: Persistence backend for region lists.
    public init(
        regionsBaseURL: URL?,
        apiKey: String,
        appVersion: String,
        userDefaults: UserDefaults,
        queue: OperationQueue,
        locationService: LocationService,
        bundledRegionsFilePath: String,
        regionsAPIPath: String?,
        dataLoader: URLDataLoader,
        fixedRegionName: String? = nil,
        fixedRegionOBABaseURL: URL? = nil,
        defaultArrivalDepartureFilter: ArrivalDepartureFilter = .all,
        onDemandSupport: OnDemandSupport = .shared,
        stopCacheDatabase: StopCacheDatabase? = nil,
        savedArrivals: SavedArrivalsStore? = nil,
        retryPolicy: RetryPolicy = .standard,
        regionsFileStorage: RegionsFileStorageProtocol = RegionsFileStorage(),
        networkPathPolicy: NetworkPathPolicy? = nil
    ) {
        self.regionsBaseURL = regionsBaseURL
        self.apiKey = apiKey
        self.appVersion = appVersion
        self.queue = queue
        self.userDefaults = userDefaults
        self.locationService = locationService
        self.bundledRegionsFilePath = bundledRegionsFilePath
        self.regionsAPIPath = regionsAPIPath
        self.dataLoader = dataLoader
        self.fixedRegionName = fixedRegionName
        self.fixedRegionOBABaseURL = fixedRegionOBABaseURL
        self.defaultArrivalDepartureFilter = defaultArrivalDepartureFilter
        self.onDemandSupport = onDemandSupport
        self.stopCacheDatabase = stopCacheDatabase
        self.savedArrivals = savedArrivals
        self.retryPolicy = retryPolicy
        self.regionsFileStorage = regionsFileStorage
        self.networkPathPolicy = networkPathPolicy
    }
}

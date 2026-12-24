//
//  AppConfig.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import Foundation
import CoreLocation
import OBAKitCore

public class AppConfig: CoreAppConfig {

    let analytics: Analytics?
    @objc public var pushServiceProvider: PushServiceProvider?

    /// The app's App Shortcuts. OBAKit refreshes their bookmark parameter at
    /// launch, on region change, and whenever bookmarks change. It has to be
    /// declared in the app target: the metadata processor ignores an
    /// `AppShortcutsProvider` inside a Swift package.
    public var appShortcutsProvider: (any AppShortcutsProvider.Type)?

    /// The app's source of measured walking and cycling speeds, if it has one.
    public var speedSync: SpeedSyncConfiguration?

    /// The raw `OBAKitConfig.LaunchRouteID`: a route the map opens on at launch. See `LaunchRouteGate`.
    public let launchRouteID: String?

    /// The acronyms stop search knows in each region, from `OBAKitConfig.StopSearchAcronyms`.
    public let stopSearchAcronyms: [RegionIdentifier: StopSearchAcronyms]

    /// Convenience initializer that pulls from the host application's main `Bundle`.
    /// - Parameter appBundle: The application `Bundle` from which initialization properties will be extracted.
    /// - Parameter userDefaults: The user defaults object.
    /// - Parameter analytics: An object that conforms to the `Analytics` protocol.
    /// - Parameter retryPolicy: The retry policy for network requests.
    public convenience init(
        appBundle: Bundle,
        userDefaults: UserDefaults,
        analytics: Analytics?,
        retryPolicy: RetryPolicy = .standard
    ) {
        self.init(
            regionsBaseURL: appBundle.regionsServerBaseAddress,
            apiKey: appBundle.restServerAPIKey!,
            appVersion: appBundle.appVersion,
            userDefaults: userDefaults,
            analytics: analytics,
            queue: OperationQueue(),
            locationService: LocationService(userDefaults: userDefaults, locationManager: CLLocationManager()),
            bundledRegionsFilePath: appBundle.bundledRegionsFilePath!,
            regionsAPIPath: appBundle.regionsServerAPIPath,
            dataLoader: URLSession.shared,
            fixedRegionName: appBundle.fixedRegionName,
            fixedRegionOBABaseURL: appBundle.fixedRegionOBABaseURL,
            defaultArrivalDepartureFilter: appBundle.defaultArrivalDepartureFilter,
            launchRouteID: appBundle.launchRouteID,
            stopSearchAcronyms: appBundle.stopSearchAcronyms,
            savedArrivals: .appDefault,
            retryPolicy: retryPolicy
        )
    }

    /// This initializer will let you specify all properties.
    /// - Parameter regionsBaseURL: The base URL for the Regions server.
    /// - Parameter apiKey: Your API key for the REST API server.
    /// - Parameter appVersion: The version of the app.
    /// - Parameter userDefaults: The user defaults object.
    /// - Parameter analytics: An object that conforms to the `Analytics` protocol.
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
        analytics: Analytics?,
        queue: OperationQueue,
        locationService: LocationService,
        bundledRegionsFilePath: String,
        regionsAPIPath: String?,
        dataLoader: URLDataLoader,
        fixedRegionName: String? = nil,
        fixedRegionOBABaseURL: URL? = nil,
        defaultArrivalDepartureFilter: ArrivalDepartureFilter = .all,
        launchRouteID: String? = nil,
        stopSearchAcronyms: [RegionIdentifier: StopSearchAcronyms] = [:],
        onDemandSupport: OnDemandSupport = .shared,
        stopCacheDatabase: StopCacheDatabase? = nil,
        savedArrivals: SavedArrivalsStore? = nil,
        retryPolicy: RetryPolicy = .standard,
        regionsFileStorage: RegionsFileStorageProtocol = RegionsFileStorage()
    ) {
        self.analytics = analytics
        self.launchRouteID = launchRouteID
        self.stopSearchAcronyms = stopSearchAcronyms
        super.init(
            regionsBaseURL: regionsBaseURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsFilePath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: fixedRegionName,
            fixedRegionOBABaseURL: fixedRegionOBABaseURL,
            defaultArrivalDepartureFilter: defaultArrivalDepartureFilter,
            onDemandSupport: onDemandSupport,
            stopCacheDatabase: stopCacheDatabase,
            savedArrivals: savedArrivals,
            retryPolicy: retryPolicy,
            regionsFileStorage: regionsFileStorage
        )
    }
}

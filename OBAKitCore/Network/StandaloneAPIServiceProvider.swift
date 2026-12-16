//
//  StandaloneAPIServiceProvider.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Keeps a standalone `RESTAPIService` pointed at `RegionsService.currentRegion`
/// for hosts that build no `CoreApplication` (the watch app).
///
/// It is the region-to-service rule of `CoreApplication.refreshRESTAPIService`
/// with the survey and Obaco branches removed. Seeded from `currentRegion` at
/// init, because the `currentRegion` setter returns early on an unchanged
/// identifier and so delivers no `updatedRegion` on a warm launch. When
/// `observesRegionChanges` is true, rebuilt on `updatedRegion` and on
/// `updatedRegionsList` (a server-side edit to the current region arrives only
/// as a list update); nil when there is no region. Pass `false` when another
/// object (for example `WatchRegionCoordinator`) is the single owner that calls
/// `sync(with:)`.
///
/// `RegionsService` holds its delegates weakly. The owner retains this object.
@MainActor
public final class StandaloneAPIServiceProvider: NSObject, RegionsServiceDelegate {
    public private(set) var apiService: RESTAPIService?

    private let apiKey: String
    private let appVersion: String
    private let uuid: String
    private let dataLoader: URLDataLoader

    public init(
        regionsService: RegionsService,
        apiKey: String,
        appVersion: String,
        uuid: String,
        dataLoader: URLDataLoader = URLSession.shared,
        observesRegionChanges: Bool = true
    ) {
        self.apiKey = apiKey
        self.appVersion = appVersion
        self.uuid = uuid
        self.dataLoader = dataLoader
        super.init()

        rebuild(for: regionsService.currentRegion)
        if observesRegionChanges {
            regionsService.addDelegate(self)
        }
    }

    /// Aligns `apiService` with `region`, clearing it when `region` is `nil` and
    /// avoiding redundant reconstruction when the endpoint and identifier already match.
    public func sync(with region: Region?) {
        guard let region else {
            apiService = nil
            return
        }
        if apiService?.regionIdentifier == region.regionIdentifier,
           apiService?.baseURL == region.OBABaseURL {
            return
        }
        rebuild(for: region)
    }

    private func rebuild(for region: Region?) {
        if let region {
            apiService = RESTAPIService.standalone(
                region: region,
                apiKey: apiKey,
                appVersion: appVersion,
                uuid: uuid,
                dataLoader: dataLoader
            )
        } else {
            apiService = nil
        }
    }

    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        rebuild(for: region)
    }

    public func regionsService(_ service: RegionsService, updatedRegionsList regions: [Region]) {
        rebuild(for: service.currentRegion)
    }
}

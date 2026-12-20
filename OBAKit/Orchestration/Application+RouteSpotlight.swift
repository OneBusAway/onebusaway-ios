//
//  Application+RouteSpotlight.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore

// MARK: - Routes in Spotlight

extension Application {
    /// Starts keeping the current region's routes in Spotlight, and indexes
    /// them now, as `startStopSpotlightIndexing()` does for stops. See
    /// `RouteSpotlightIndexer.indexOrReplace()` for when that clears the index
    /// first. Called from `application(_:didFinishLaunching:)`, so only a
    /// launched app writes the index. It also becomes
    /// `RouteSpotlightIndexer.current`, so Spotlight's re-index requests reach it.
    func startRouteSpotlightIndexing() {
        let indexer = RouteSpotlightIndexer(
            userDataStore: userDataStore,
            routeCache: stopCacheRepository,
            userDefaults: userDefaults,
            currentRegion: { [weak self] in self?.currentRegion }
        )
        routeSpotlightIndexer = indexer
        RouteSpotlightIndexer.current = indexer
        indexer.indexOrReplace()
    }
}

//
//  WatchBookmarksModel+WatchAppHost.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

extension WatchBookmarksModel {
    public convenience init(host: WatchAppHost, loader: BookmarkArrivalsLoader = .watchDefault) {
        self.init(
            bookmarksProvider: { [weak host] in host?.bookmarkStore.bookmarks ?? [] },
            groupsProvider: { [weak host] in host?.bookmarkStore.groups ?? [] },
            regionProvider: { [weak host] in host?.currentRegion },
            apiServiceProvider: { [weak host] in host?.apiService },
            loader: loader
        )
    }
}

//
//  WatchSearchNavigation.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI

/// The Search tab's navigation stack state.
///
/// Kept outside `WatchRootView` so the region-change reset is covered by
/// `OBAKitTests`, which runs on iOS and can't link the watch-only SwiftUI views.
public struct WatchSearchNavigation {
    public var path = NavigationPath()

    public init() {}

    /// Pops everything pushed on the Search tab, such as a route's stop list
    /// from the region the rider just left. Does nothing when the stack is empty.
    public mutating func regionDidChange() {
        path = NavigationPath()
    }
}

//
//  WatchSearchNavigationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
@testable import OBAKitCore

@Suite
struct WatchSearchNavigationTests {

    @Test @MainActor func `Region change pops a pushed search path`() {
        var navigation = WatchSearchNavigation()
        navigation.path.append("route-stops")
        #expect(navigation.path.count == 1)

        navigation.regionDidChange()
        #expect(navigation.path.isEmpty)
    }

    @Test @MainActor func `Region change leaves an empty search path empty`() {
        var navigation = WatchSearchNavigation()

        navigation.regionDidChange()
        #expect(navigation.path.isEmpty)
    }
}

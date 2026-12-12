//
//  DataMigrationViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
final class DataMigrationViewTests: OBATestCase {

    @Test func `DataMigrationView renders without crashing across Dynamic Type sizes`() {
        let dataLoader = MockDataLoader(testName: name)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let app = buildApplication(queue: queue, dataLoader: dataLoader)

        var dismissed = false
        let view = DataMigrationView {
            dismissed = true
        }
        .environment(\.coreApplication, app)

        for size in [DynamicTypeSize.large, DynamicTypeSize.accessibility3] {
            let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, size))
            host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            host.view.layoutIfNeeded()
        }

        #expect(!dismissed)
    }
}

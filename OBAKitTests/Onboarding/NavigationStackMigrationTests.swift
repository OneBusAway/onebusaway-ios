//
//  NavigationStackMigrationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class NavigationStackMigrationTests: OBATestCase {
    private let queue = OperationQueue()

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test func `MoreViewController and onboarding SwiftUI sheets host cleanly in NavigationStack`() throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let moreVC = MoreViewController(application: app)
        _ = moreVC.view

        let pickerHost = UIHostingController(
            rootView: NavigationStack {
                RegionPickerView(
                    regionProvider: RegionPickerCoordinator(
                        regionsService: app.regionsService,
                        userDataStore: app.userDataStore
                    )
                )
            }
        )
        let size = pickerHost.sizeThatFits(in: CGSize(width: 360, height: 640))
        #expect(size.width > 0 && size.height > 0)

        let migrationReportHost = UIHostingController(
            rootView: NavigationStack {
                DataMigrationReportView(reports: DataMigrationReportView_Previews.sampleData)
            }
        )
        let reportSize = migrationReportHost.sizeThatFits(in: CGSize(width: 360, height: 640))
        #expect(reportSize.width > 0 && reportSize.height > 0)
    }
}

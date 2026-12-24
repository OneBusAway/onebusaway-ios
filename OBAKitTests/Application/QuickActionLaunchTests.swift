//
//  QuickActionLaunchTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import App
@testable import OBAKit
@testable import OBAKitCore

/// A tapped Home Screen quick action, from a cold launch and while running. With
/// no root view controller here, a stop that would open is stashed in
/// `pendingStopID`, as every other stop entry point does before the UI exists.
@MainActor
@Suite(.serialized)
final class QuickActionLaunchTests: OBATestCase {
    private var queue: OperationQueue!
    private var application: Application!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func item(stopID: StopID, regionID: Int) -> UIApplicationShortcutItem {
        StopQuickAction(title: "Work", subtitle: nil, source: .bookmark, stopID: stopID, regionID: regionID).shortcutItem
    }

    /// The kind of item #182 was about: left in the menu by an older version.
    private var oldItem: UIApplicationShortcutItem {
        UIApplicationShortcutItem(type: "org.onebusaway.iphone.stop", localizedTitle: "Old stop")
    }

    private func restoredActivity() throws -> NSUserActivity {
        let activity = NSUserActivity(activityType: try #require(application.userActivityBuilder).stopActivityType)
        activity.userInfo = [
            UserActivityBuilder.UserInfoKeys.stopID: "1_restored",
            UserActivityBuilder.UserInfoKeys.regionID: pugetSoundRegionIdentifier
        ]
        return activity
    }

    private func launch(with shortcutItem: UIApplicationShortcutItem) throws {
        SceneDelegate.handleLaunchConnection(
            app: application,
            urls: [],
            userActivities: [],
            shortcutItem: shortcutItem,
            stateRestorationActivity: try restoredActivity(),
            skipsStateRestoration: false
        )
    }

    // MARK: - Cold launch

    @Test func `A cold launch from a quick action opens its stop, not the restored one`() throws {
        try launch(with: item(stopID: "1_quick", regionID: pugetSoundRegionIdentifier))

        #expect(application.pendingStopID == "1_quick")
        #expect(application.pendingStopRegionID == pugetSoundRegionIdentifier)
    }

    /// An item that opens nothing mustn't cost the rider the screen they left.
    @Test func `A cold launch from an item this version doesn't publish still restores`() throws {
        try launch(with: oldItem)

        #expect(application.pendingStopID == "1_restored")
    }

    // MARK: - While running

    @Test func `A quick action while running opens its stop`() {
        #expect(SceneDelegate.performQuickAction(item(stopID: "1_quick", regionID: pugetSoundRegionIdentifier), app: application))

        #expect(application.pendingStopID == "1_quick")
        #expect(application.pendingStopRegionID == pugetSoundRegionIdentifier)
    }

    /// Published before the rider switched regions. The item is handled, so the
    /// system doesn't fall back to anything, but this region's server never sees the stop.
    @Test func `A quick action for another region doesn't open its stop`() throws {
        let current = try #require(application.currentRegion?.regionIdentifier)

        #expect(SceneDelegate.performQuickAction(item(stopID: "0_tampa", regionID: current + 1), app: application))

        #expect(application.pendingStopID == nil)
    }

    @Test func `An unknown item, or no application, opens nothing`() {
        #expect(!SceneDelegate.performQuickAction(oldItem, app: application))
        #expect(!SceneDelegate.performQuickAction(item(stopID: "1_quick", regionID: pugetSoundRegionIdentifier), app: nil))

        #expect(application.pendingStopID == nil)
    }
}

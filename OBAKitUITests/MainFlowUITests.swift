//
//  MainFlowUITests.swift
//  OBAKitUITests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import XCTest

/// Smoke tests for the main app UI with a region already selected.
///
/// The region and the onboarding seen-step store are both injected through the
/// UserDefaults argument domain, so the app reaches the main UI without relying
/// on anything left on the simulator. See `OnboardingBypass` for why the region
/// alone is not enough.
// nonisolated: the target defaults to the main actor, and XCTestCase\'s
// initializers and setUp are nonisolated.
nonisolated final class MainFlowUITests: XCTestCase {

    @MainActor private var app: XCUIApplication!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false

        app = XCUIApplication()
        // These tests run against the live network: a real high-severity alert in
        // the region would otherwise pop a modal bulletin over the UI mid-test
        // unless TEST_SUPPRESS_ALERT_BULLETINS is enabled (default in configure).
        // The bulletin itself is covered by test_regionWideAlertBulletin_appears_andIsDismissible.
        OnboardingBypass.configure(app, useClassicUI: true)

        // The map requests location authorization on first appearance; dismiss the
        // system alert so it can't block tab interactions.
        addUIInterruptionMonitor(withDescription: "Location permission") { alert in
            for label in ["Allow Once", "Allow While Using App", "Allow While Using the App", "Don't Allow"] {
                let button = alert.buttons[label]
                if button.exists {
                    button.tap()
                    return true
                }
            }
            return false
        }

        app.launch()
    }

    @MainActor func test_appLaunches_withTabBar_andOnboardingIsSkipped() throws {
        XCTAssertTrue(
            app.tabBars.firstMatch.waitForExistence(timeout: 30),
            "Tab bar should appear on launch when a region is already selected")
        XCTAssertFalse(
            app.staticTexts["Choose Region"].exists,
            "Onboarding must not appear when a region is already selected")
        XCTAssertFalse(
            app.staticTexts["Welcome!"].exists,
            "Welcome step must not appear when onboarding is bypassed")
    }

    @MainActor func test_mapPanelMode_launchesDirectlyToMap_withoutOnboarding() throws {
        let mapPanelApp = XCUIApplication()
        OnboardingBypass.configure(mapPanelApp, useClassicUI: false, suppressTips: true)
        mapPanelApp.launch()

        let mapSearch = mapPanelApp.buttons["home_search_button"]
        XCTAssertTrue(
            mapSearch.waitForExistence(timeout: 30),
            "Map panel search button should appear on launch without onboarding")
        XCTAssertFalse(mapPanelApp.staticTexts["Choose Region"].exists)
        XCTAssertFalse(mapPanelApp.staticTexts["Welcome!"].exists)
    }

    @MainActor func test_allTabs_openWithoutCrashing() throws {
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 30))

        for tabName in ["tab_recent", "tab_bookmarks", "tab_more", "tab_map"] {
            let tab = tabBar.buttons[tabName]
            XCTAssertTrue(tab.waitForExistence(timeout: 10), "Tab '\(tabName)' should exist")
            tab.tap()
            // Re-tap the (already selected) tab: a harmless interaction that gives the
            // interruption monitor a chance to dismiss any permission alert. A blind
            // center-screen tap could hit a row and navigate away.
            tab.tap()
            XCTAssertTrue(tabBar.exists, "App should still be running after opening '\(tabName)'")
        }
    }

    /// Regression test: a high-severity region-wide alert must surface as a modal
    /// bulletin above all other content. Region-wide alerts (empty GTFS-RT `agency_id`,
    /// as served by sidecar.onebusaway.org) used to be silently dropped during parsing,
    /// so the bulletin never appeared.
    @MainActor func test_regionWideAlertBulletin_appears_andIsDismissible() throws {
        // Relaunch with the bulletin suppression removed and a synthetic
        // region-wide alert injected (DEBUG-only hook), so this test does not
        // depend on a real alert being live in the region.
        app.launchEnvironment.removeValue(forKey: "TEST_SUPPRESS_ALERT_BULLETINS")
        app.launchEnvironment["TEST_INJECT_REGION_WIDE_ALERT"] = "1"
        app.launch()

        // The alert is seeded in `applicationDidBecomeActive`, which the system
        // withholds while a permission dialog is up. Clear the notification and
        // location prompts first so the scene can become active and seed the alert.
        dismissSystemPermissionDialogs()

        let title = app.staticTexts["Test Region-Wide Alert"]
        XCTAssertTrue(
            title.waitForExistence(timeout: 30),
            "The region-wide alert bulletin should appear above the main UI")

        let dismissButton = app.buttons["Dismiss"]
        XCTAssertTrue(dismissButton.waitForExistence(timeout: 5))
        dismissButton.tap()

        XCTAssertTrue(
            title.waitForNonExistence(timeout: 10),
            "The bulletin should disappear after tapping Dismiss")
        XCTAssertTrue(app.tabBars.firstMatch.exists, "Main UI should still be present after dismissal")
    }

    /// Dismisses the notification and location permission dialogs that the OS presents
    /// on first launch. These are SpringBoard alerts, so they're tapped through the
    /// SpringBoard proxy rather than `app` — and directly, rather than via an
    /// interruption monitor, since a withheld scene never delivers the interaction
    /// an interruption monitor depends on.
    @MainActor private func dismissSystemPermissionDialogs() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let buttonLabels = ["Allow", "Allow Once", "Allow While Using App", "Allow While Using the App", "OK", "Don't Allow"]

        // Two passes: one for the notification prompt, one for the location prompt.
        for _ in 0..<2 {
            guard let button = buttonLabels
                .map({ springboard.buttons[$0] })
                .first(where: { $0.waitForExistence(timeout: 5) })
            else {
                break
            }
            button.tap()
        }
    }

    @MainActor func test_tripPlannerTip_rendersContent() throws {
        // Relaunch with all tips forced visible (DEBUG-only hook) so the test
        // doesn't depend on TipKit's display-frequency or invalidation state.
        app.launchEnvironment["TEST_SHOW_ALL_TIPS"] = "1"
        app.launch()

        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 30))

        // On iOS 26, TipUIPopoverViewController rendered the tip as an empty
        // bubble: its content view was never resized to the popover and the
        // text was clipped out of view. TipHostingViewController fixes this;
        // assert the tip's actual content is visible.
        XCTAssertTrue(
            app.staticTexts["Plan Your Trip"].waitForExistence(timeout: 15),
            "Trip planner tip popover should display its title")
        XCTAssertTrue(
            app.staticTexts["Tap here to search for places and plan your journey with transit directions."].exists,
            "Trip planner tip popover should display its message")
    }

    @MainActor func test_moreTab_showsSettingsContent() throws {
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 30))

        let moreTab = tabBar.buttons["tab_more"]
        moreTab.tap()
        // Re-tap to trigger the interruption monitor without touching screen content.
        moreTab.tap()

        let moreNavBar = app.navigationBars["More"]
        XCTAssertTrue(moreNavBar.waitForExistence(timeout: 10), "More tab should display its navigation bar")
        XCTAssertTrue(
            moreNavBar.buttons["Settings"].waitForExistence(timeout: 10),
            "More tab should have a Settings button in its navigation bar")
    }
}

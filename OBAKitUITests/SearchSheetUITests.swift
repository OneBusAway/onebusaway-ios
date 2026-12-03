//
//  SearchSheetUITests.swift
//  OBAKitUITests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import XCTest

// nonisolated: the target defaults to main-actor isolation, and XCTestCase's
// initializers and setUp are nonisolated.
nonisolated final class SearchSheetUITests: XCTestCase {

    @MainActor private var app: XCUIApplication!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false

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

        app = makeConfiguredApp()
        app.launch()
    }

    @MainActor func test_searchSheet_nativeSearchableAndScopingTags() throws {
        let searchField = openSearchSheet(on: app)

        for scopeTitle in ["All", "Stops", "Routes", "Places"] {
            XCTAssertTrue(app.buttons[scopeTitle].waitForExistence(timeout: 5), "Missing scope tag '\(scopeTitle)'")
        }

        searchField.tap()
        searchField.typeText("10")

        let routeSuggestion = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Route: 10")).firstMatch
        let stopSuggestion = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Stop: 10")).firstMatch
        let addressSuggestion = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Address: 10")).firstMatch
        XCTAssertTrue(routeSuggestion.waitForExistence(timeout: 5))
        XCTAssertTrue(stopSuggestion.exists)
        XCTAssertTrue(addressSuggestion.exists)

        app.buttons["Stops"].tap()
        XCTAssertTrue(stopSuggestion.waitForExistence(timeout: 5))
        XCTAssertFalse(routeSuggestion.exists)
        XCTAssertFalse(addressSuggestion.exists)

        app.buttons["Routes"].tap()
        XCTAssertTrue(routeSuggestion.waitForExistence(timeout: 5))
        XCTAssertFalse(stopSuggestion.exists)
        XCTAssertFalse(addressSuggestion.exists)

        app.buttons["Places"].tap()
        XCTAssertTrue(addressSuggestion.waitForExistence(timeout: 5))
        XCTAssertFalse(routeSuggestion.exists)
        XCTAssertFalse(stopSuggestion.exists)
    }

    /// Launches at `UIContentSizeCategoryAccessibilityXXXL` (AX3) and verifies search
    /// suggestion rows expand to fit full multi-line titles without clipping, scope filter pills
    /// remain accessible within bounds, >= 44x44 pt hit targets hold, and screenshots are captured.
    @MainActor func test_searchSheet_dynamicTypeAX3_wrapsWithoutTruncationOrSmallTargets() throws {
        // Measure baseline suggestion row height pinned to default Large Dynamic Type.
        app.terminate()
        let defaultApp = makeConfiguredApp(contentSizeCategory: "UICTContentSizeCategoryL")
        defaultApp.launch()

        let defaultSearchField = openSearchSheet(on: defaultApp)
        defaultSearchField.tap()
        defaultSearchField.typeText("10")
        let baselineSuggestion = defaultApp.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Route: 10")).firstMatch
        XCTAssertTrue(baselineSuggestion.waitForExistence(timeout: 5), "Baseline route suggestion should appear")
        let baselineRowHeight = baselineSuggestion.frame.height
        XCTAssertLessThan(baselineRowHeight, 64, "Default-size single-line row should stay compact without minHeight bloat: \(baselineSuggestion.frame)")
        attachScreenshot(defaultApp, name: "SearchSheet-Default-AllSuggestions")

        // Relaunch at AX3 (`UICTContentSizeCategoryAccessibilityXXXL`).
        defaultApp.terminate()
        let ax3App = makeConfiguredApp(contentSizeCategory: "UICTContentSizeCategoryAccessibilityXXXL")
        ax3App.launch()

        let ax3SearchField = openSearchSheet(on: ax3App)
        let screenBounds = ax3App.frame

        let scopeTitles = ["All", "Stops", "Routes", "Places"]
        for scopeTitle in scopeTitles {
            let pill = ax3App.buttons[scopeTitle]
            XCTAssertTrue(pill.waitForExistence(timeout: 5), "Missing scope tag '\(scopeTitle)' at AX3")
            XCTAssertGreaterThanOrEqual(pill.frame.width, 44, "Scope pill '\(scopeTitle)' width below 44pt: \(pill.frame)")
            XCTAssertGreaterThanOrEqual(pill.frame.height, 28, "Scope pill '\(scopeTitle)' unexpectedly collapsed: \(pill.frame)")
            XCTAssertGreaterThanOrEqual(pill.frame.minX, screenBounds.minX, "Scope pill '\(scopeTitle)' clipped on leading edge")
            XCTAssertLessThanOrEqual(pill.frame.maxX, screenBounds.maxX, "Scope pill '\(scopeTitle)' clipped on trailing edge")
        }

        let longQuery = "University of Washington Medical Center"
        ax3SearchField.tap()
        ax3SearchField.typeText(longQuery)

        let routeSuggestion = ax3App.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Route: \(longQuery)")).firstMatch
        let stopSuggestion = ax3App.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Stop: \(longQuery)")).firstMatch
        let addressSuggestion = ax3App.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Address: \(longQuery)")).firstMatch

        XCTAssertTrue(routeSuggestion.waitForExistence(timeout: 5), "Route suggestion missing at AX3")
        XCTAssertTrue(addressSuggestion.waitForExistence(timeout: 5), "Address suggestion missing at AX3")

        let ax3Traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let ax3BodyFont = UIFont.preferredFont(forTextStyle: .body, compatibleWith: ax3Traits)
        let ax3LineHeight = ceil(ax3BodyFont.lineHeight)

        for suggestion in [routeSuggestion, addressSuggestion] {
            assertWrappedSuggestionRow(
                suggestion,
                ax3BodyFont: ax3BodyFont,
                ax3LineHeight: ax3LineHeight,
                screenBounds: screenBounds
            )
        }

        XCTAssertGreaterThan(
            routeSuggestion.frame.height,
            baselineRowHeight * 2,
            "AX3 wrapped suggestion height (\(routeSuggestion.frame.height)) should expand across multiple lines vs default (\(baselineRowHeight))"
        )

        attachScreenshot(ax3App, name: "SearchSheet-AX3-AllSuggestions")

        ax3App.buttons["Stops"].tap()
        XCTAssertTrue(stopSuggestion.waitForExistence(timeout: 5), "Stop suggestion missing at AX3 under Stops scope")
        assertWrappedSuggestionRow(
            stopSuggestion,
            ax3BodyFont: ax3BodyFont,
            ax3LineHeight: ax3LineHeight,
            screenBounds: screenBounds
        )
        attachScreenshot(ax3App, name: "SearchSheet-AX3-StopsScope")
    }

    @MainActor private func assertWrappedSuggestionRow(
        _ suggestion: XCUIElement,
        ax3BodyFont: UIFont,
        ax3LineHeight: CGFloat,
        screenBounds: CGRect
    ) {
        let frame = suggestion.frame
        XCTAssertGreaterThanOrEqual(frame.width, 44, "Suggestion row width below 44pt: \(frame)")
        XCTAssertGreaterThanOrEqual(frame.height, 44, "Suggestion row height below 44pt: \(frame)")
        XCTAssertGreaterThanOrEqual(frame.minX, screenBounds.minX, "Suggestion row clipped on leading edge: \(frame)")
        XCTAssertLessThanOrEqual(frame.maxX, screenBounds.maxX, "Suggestion row clipped on trailing edge: \(frame)")

        // Compare the rendered row height against the height needed for the full
        // AX3 string within the row's width (after icon/padding margins). A clipped
        // or single-line-truncated row falls below this height.
        let maxTextWidth = max(frame.width - 72, 80)
        let neededTextHeight = ceil((suggestion.label as NSString).boundingRect(
            with: CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: ax3BodyFont],
            context: nil
        ).height)
        XCTAssertGreaterThanOrEqual(
            frame.height,
            ax3LineHeight * 2,
            "Long AX3 row '\(suggestion.label)' did not wrap across multiple lines: frame=\(frame), lineHeight=\(ax3LineHeight)"
        )
        XCTAssertGreaterThanOrEqual(
            frame.height,
            neededTextHeight,
            "AX3 row '\(suggestion.label)' height (\(frame.height)) is shorter than needed for wrapped text (\(neededTextHeight))"
        )
    }

    // MARK: - Helpers

    @MainActor private func makeConfiguredApp(contentSizeCategory: String? = nil) -> XCUIApplication {
        let configured = XCUIApplication()
        configured.launchArguments += OnboardingBypass.launchArguments
        configured.launchArguments += ["-OBAUseMapPanelExperience", "YES"]
        if let contentSizeCategory {
            configured.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSizeCategory]
        }
        configured.launchEnvironment["TEST_SUPPRESS_ALERT_BULLETINS"] = "1"
        return configured
    }

    @MainActor private func openSearchSheet(on application: XCUIApplication) -> XCUIElement {
        // Matched by identifier: its label is the placeholder, which varies by
        // region (trip planning or not) and locale.
        let homeSearchButton = application.buttons["home_search_button"]
        XCTAssertTrue(homeSearchButton.waitForExistence(timeout: 30), "Home search trigger missing")
        XCTAssertGreaterThanOrEqual(homeSearchButton.frame.width, 44, "Home search button width below 44pt")
        XCTAssertGreaterThanOrEqual(homeSearchButton.frame.height, 44, "Home search button height below 44pt")
        homeSearchButton.tap()

        let searchField = application.searchFields.firstMatch
        if !searchField.waitForExistence(timeout: 8), homeSearchButton.exists && homeSearchButton.isHittable {
            // Re-tap once in case a system location prompt intercepted the first tap.
            homeSearchButton.tap()
        }
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), "Native search field missing")

        let closeButton = application.buttons["Close"]
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "Close toolbar button should stay visible while search is active")

        return searchField
    }

    @MainActor private func attachScreenshot(_ application: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: application.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

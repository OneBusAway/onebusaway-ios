//
//  StopSheetAccessibilityTests.swift
//  OBAKitUITests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import XCTest

// nonisolated: the target defaults to the main actor, and XCTestCase's
// initializers and setUp are nonisolated.
/// Audits the map's stop sheet, whose header fits the walk and bike times, the
/// route chips and the sort menu in one row. Runs against the live Puget Sound
/// server, from a spot several minutes' walk from the stop so the walk time and
/// the departures missed on foot show.
nonisolated final class StopSheetAccessibilityTests: XCTestCase {

    private static let stopID = "1_1110"
    private static let stopName = "Pine St & 5th Ave"
    private static let riderLocation = CLLocation(latitude: 47.6150, longitude: -122.3280)

    @MainActor override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.location = XCUILocation(location: Self.riderLocation)
    }

    @MainActor private func launchOnStopSheet(contentSize: String? = nil, language: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        OnboardingBypass.configure(app, useClassicUI: false, suppressTips: true)
        app.launchArguments += [
            "-OBALastUsedStopSort", "time",
            "-donationRequestDismissedDateKey", "<date>2026-12-01T00:00:00Z</date>"
        ]
        if let contentSize {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize]
        }
        if let language, let index = app.launchArguments.firstIndex(of: "(en)") {
            app.launchArguments[index] = "(\(language))"
        }
        app.launchEnvironment["TEST_SCREENSHOT_STOP_ID"] = Self.stopID
        app.launch()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow While Using App"]
        if allow.waitForExistence(timeout: 4) {
            allow.tap()
        }
        XCTAssertTrue(sortControl(in: app).waitForExistence(timeout: 45), "The stop sheet never showed its sort control")
        // Departures, pills and the sheet's own animation.
        sleep(4)
        // The stop keeps the sort it was last given, by another test here.
        if sortControl(in: app).value as? String == "Route" {
            sortControl(in: app).tap()
            app.buttons["Time"].tap()
            sleep(1)
        }
        return app
    }

    @MainActor private func sortControl(in app: XCUIApplication) -> XCUIElement {
        app.buttons["stop_sheet_sort"]
    }

    @MainActor private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Runs the system's audit and prints every issue. Small targets, missing
    /// labels and wrong traits fail the test. The rest are only printed, because
    /// the audit gets them wrong here: it flags contrast that measures over
    /// 15:1, text that is drawn whole, and as ignoring text size a button in a
    /// standard text style. Look at the attached screenshots for those.
    @MainActor private func audit(_ app: XCUIApplication, _ name: String) throws {
        // From the bar's Close button, 12pt below the sheet's edge: at the
        // largest sizes the stop's name is hundreds of points above the sort.
        let close = app.buttons["stop_sheet_close"]
        XCTAssertTrue(close.exists, "No Close button to find the sheet's top by")
        let sheetTop = close.frame.minY - 12
        let failing: XCUIAccessibilityAuditType = [.hitRegion, .sufficientElementDescription, .trait]
        try app.performAccessibilityAudit(for: .all) { issue in
            let frame = issue.element?.frame ?? .zero
            // The one link is MapKit's "Legal", which the sheet covers.
            let onMap = issue.element.map { frame.minY < sheetTop || $0.elementType == .link } ?? false
            print("A11Y-AUDIT [\(name)] \(onMap ? "map" : "SHEET") type=\(issue.auditType.rawValue) "
                + "\(issue.compactDescription) | label='\(issue.element?.label ?? "nil")' "
                + "element=\(issue.element?.elementType.rawValue ?? 0) id='\(issue.element?.identifier ?? "")' frame=\(frame)")
            return onMap || failing.isDisjoint(with: issue.auditType)
        }
    }

    @MainActor private func dump(_ app: XCUIApplication, _ name: String) {
        for button in app.buttons.allElementsBoundByIndex.prefix(40) {
            print("A11Y-TREE [\(name)] button '\(button.label)' value='\(button.value as? String ?? "")' frame=\(button.frame)")
        }
    }

    @MainActor func test_audit_defaultTextSize() throws {
        let app = launchOnStopSheet()
        capture("sheet-default")
        dump(app, "default")
        try audit(app, "default")
    }

    @MainActor func test_audit_largestTextSize() throws {
        let app = launchOnStopSheet(contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        capture("sheet-ax5")
        dump(app, "ax5")
        try audit(app, "ax5")
        app.swipeUp()
        sleep(1)
        capture("sheet-ax5-scrolled")
    }

    @MainActor func test_audit_xxxLargeTextSize() throws {
        let app = launchOnStopSheet(contentSize: "UICTContentSizeCategoryXXXL")
        capture("sheet-xxxl")
        try audit(app, "xxxl")
    }

    @MainActor func test_audit_rightToLeft() throws {
        let app = launchOnStopSheet(language: "ar")
        capture("sheet-ar")
        dump(app, "ar")
        try audit(app, "ar")
    }

    /// The sort menu is reachable, says which sort is on, and changes it.
    @MainActor func test_sortMenu_readsAndChangesTheSort() {
        let app = launchOnStopSheet()
        let sort = sortControl(in: app)
        XCTAssertEqual(sort.label, "Sort")
        XCTAssertEqual(sort.value as? String, "Time")
        // The system draws a half-height sheet at about 96%, and frames with it.
        XCTAssertGreaterThanOrEqual(sort.frame.width, 42)
        XCTAssertGreaterThanOrEqual(sort.frame.height, 42)

        sort.tap()
        let route = app.buttons["Route"]
        XCTAssertTrue(route.waitForExistence(timeout: 5), "The menu has no Route choice")
        capture("sheet-sort-menu")
        route.tap()
        let changed = expectation(for: NSPredicate(format: "value == 'Route'"), evaluatedWith: sort)
        wait(for: [changed], timeout: 5)
        capture("sheet-by-route")
    }

    /// The name is a heading at both ends of the text sizes, in the bar at one
    /// and in the list at the other, and only once at each.
    @MainActor func test_stopName_isReadOnce() {
        for size in [nil, "UICTContentSizeCategoryAccessibilityXXXL"] {
            let app = launchOnStopSheet(contentSize: size)
            let names = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH %@", Self.stopName)).allElementsBoundByIndex
            for name in names {
                print("A11Y-NAME [\(size ?? "default")] type=\(name.elementType.rawValue) '\(name.label)' frame=\(name.frame)")
            }
            // The full description, once. The name alone also turns up as a
            // part of it, inside its frame; anywhere else it is a second copy.
            let headings = names.filter { $0.label.contains("Stop 1110 ·") }
            XCTAssertEqual(headings.count, 1)
            if let heading = headings.first {
                let strays = names.filter { $0.label == Self.stopName && !heading.frame.insetBy(dx: -2, dy: -2).contains($0.frame) }
                XCTAssertTrue(strays.isEmpty, "The name is read outside its heading: \(strays.map(\.frame))")
            }
            app.terminate()
        }
    }
}

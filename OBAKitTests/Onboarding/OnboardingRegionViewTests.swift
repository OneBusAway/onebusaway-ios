//
//  OnboardingRegionViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
final class OnboardingRegionViewTests: OBATestCase {

    // Test provider with no current region or location - makes Continue disabled
    private final class EmptyRegionProvider: RegionProvider {
        var allRegions: [Region] = []
        var currentRegion: Region? = nil
        var currentLocation: CLLocation? = nil
        var automaticallySelectRegion: Bool = false

        func refreshRegions() async throws {}

        func setCurrentRegion(to newRegion: Region) async throws {}

        func add(customRegion newRegion: Region) async throws {}

        func delete(customRegion region: Region) async throws {}

        func fetchAgenciesWithCoverage(baseURL: URL) async throws -> [AgencyWithCoverage] {
            return []
        }

        func isTripPlanningEnabled(for region: Region) -> Bool {
            return false
        }

        func setTripPlanningEnabled(_ enabled: Bool, for region: Region) {}
    }

    // Fixture provider with a single region - makes Continue enabled when region is selected
    private final class SingleRegionProvider: RegionProvider {
        let region: Region
        var allRegions: [Region] { [region] }
        var currentRegion: Region?
        var currentLocation: CLLocation? = nil
        var automaticallySelectRegion: Bool = false

        init(region: Region) {
            self.region = region
            self.currentRegion = region // Pre-select the region so the card shows
        }

        func refreshRegions() async throws {}

        func setCurrentRegion(to newRegion: Region) async throws {
            currentRegion = newRegion
        }

        func add(customRegion newRegion: Region) async throws {}

        func delete(customRegion region: Region) async throws {}

        func fetchAgenciesWithCoverage(baseURL: URL) async throws -> [AgencyWithCoverage] {
            return []
        }

        func isTripPlanningEnabled(for region: Region) -> Bool {
            return false
        }

        func setTripPlanningEnabled(_ enabled: Bool, for region: Region) {}
    }

    @Test func `OnboardingRegionView renders with RegionPickerCoordinator`() {
        let dataLoader = MockDataLoader(testName: name)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let app = buildApplication(queue: queue, dataLoader: dataLoader)
        let coordinator = RegionPickerCoordinator(regionsService: app.regionsService)

        let view = OnboardingRegionView(
            progress: (index: 0, total: 3),
            regionProvider: coordinator,
            advance: {}
        )

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        // Verify view is created without crashing
        #expect(host.view != nil)
    }

    @Test func `OnboardingRegionView disables Continue button when no region selected`() {
        let provider = EmptyRegionProvider()

        let view = OnboardingRegionView(
            progress: (index: 0, total: 3),
            regionProvider: provider,
            advance: {}
        )

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        // The Continue button should be disabled when no region is selected
        let button = host.view.findViews(ofType: UIButton.self).first { $0.titleLabel?.text == Strings.continue }
        #expect(button != nil, "Continue button should exist")
        #expect(button?.isEnabled == false, "Continue button should be disabled when no region is selected")
    }

    @Test func `OnboardingRegionView shows region card when region is selected`() {
        let pugetSound = Region(
            name: "Puget Sound",
            regionIdentifier: 1,
            obaBaseURL: URL(string: "https://api.pugetsound.onebusaway.org/")!,
            otpBaseURL: URL(string: "https://otp.pugetsound.onebusaway.org/")!,
            timeZone: TimeZone(identifier: "America/Los_Angeles")!
        )
        let provider = SingleRegionProvider(region: pugetSound)

        let view = OnboardingRegionView(
            progress: (index: 0, total: 3),
            regionProvider: provider,
            advance: {}
        )

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        // Assert that the selected region card's content exists
        let cardText = host.view.findViews(ofType: UILabel.self).first { label in
            label.text?.contains("Puget Sound") == true
        }
        #expect(cardText != nil, "Selected region card should display the region name")
    }
}
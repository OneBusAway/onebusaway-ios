//
//  MapViewControllerRegionWeatherTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// The forecast is per region. The classic map fetched it only on appear and on
/// return to the foreground, so after the rider changed region the weather card
/// kept naming the region they had left until the app was backgrounded.
@MainActor
@Suite(.serialized)
final class MapViewControllerRegionWeatherTests: OBATestCase {

    private var application: Application!
    private var dataLoader: MockDataLoader!

    override init() async throws {
        try await super.init()
        dataLoader = MockDataLoader(testName: name)
        // The map probes for on-demand services when it settles.
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
    }

    @Test func `Changing region reloads the weather forecast`() async throws {
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
        let controller = MapViewController(application: application)
        let region = try #require(application.currentRegion)

        // Attach the map without presenting it, so viewDidAppear doesn't fetch weather.
        let window = UIWindow(windowScene: try testWindowScene())
        window.addSubview(controller.view)
        defer { withExtendedLifetime(window) {} }
        #expect(controller.viewModel.weatherDisplay == nil)

        controller.regionsService(application.regionsService, updatedRegion: region)

        var display: WeatherDisplay?
        for _ in 0..<40 {
            display = controller.viewModel.weatherDisplay
            if display != nil { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        #expect(try #require(display).header.regionName == "Puget Sound")
    }
}

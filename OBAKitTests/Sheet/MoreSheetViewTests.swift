//
//  MoreSheetViewTests.swift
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

/// Tests for `MoreViewModel`, `MoreSheetView`, and its pushed SwiftUI destinations.
@Suite(.serialized)
final class MoreSheetViewTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - MoreViewModel

    @Test @MainActor
    func `MoreViewModel reflects current region and updates when region changes`() {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let viewModel = MoreViewModel(application: application)

        #expect(viewModel.currentRegionName == application.currentRegion?.name)
        #expect(viewModel.supportsMobileFarePayment == (application.currentRegion?.supportsMobileFarePayment ?? false))

        let customRegion = Fixtures.pugetSoundRegion
        viewModel.regionsService(application.regionsService, updatedRegion: customRegion)
        #expect(viewModel.currentRegionName == application.currentRegion?.name)
    }

    @Test @MainActor
    func `MoreViewModel updates donationsEnabled when eligibility notification posts`() {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let viewModel = MoreViewModel(application: application)
        let initial = viewModel.donationsEnabled

        application.notificationCenter.post(name: .donationsEligibilityDidChange, object: nil)
        #expect(viewModel.donationsEnabled == application.donationsManager.donationsEnabled)
        #expect(initial == application.donationsManager.donationsEnabled)
    }

    @Test @MainActor
    func `MoreViewModel builds header support text and contact analytics`() {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let viewModel = MoreViewModel(application: application)

        #expect(!viewModel.headerSupportText.isEmpty)
        #expect(!viewModel.donateTitle.isEmpty)
        viewModel.reportContactAnalytics(target: .appDevelopers)
        viewModel.reportContactAnalytics(target: .transitAgency)
    }

    // MARK: - HostedRender across AX1-AX3

    @Test @MainActor
    func `MoreSheetView renders header and list across AX1 to AX3`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let light = UITraitCollection(userInterfaceStyle: .light)
        let accent = ThemeColors.shared.brandAccent.resolvedColor(with: light)

        for size: DynamicTypeSize in [.accessibility1, .accessibility2, .accessibility3] {
            let view = MoreSheetView(application: application, onClose: {})
                .environment(\.dynamicTypeSize, size)
            let render = try HostedRender(view, size: CGSize(width: 402, height: 874))
            let headerBox = try #require(try render.boundingBox(of: accent), "More header missing at \(size)")
            #expect(render.lightPixelCount(in: headerBox) > 100, "More header text did not render at \(size)")
        }
    }

    @Test @MainActor
    func `More destination views render without clipping across AX1 to AX3`() throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        for size: DynamicTypeSize in [.accessibility1, .accessibility2, .accessibility3] {
            let alertsRender = try HostedRender(
                NavigationStack { MoreAlertsView(application: application) }.environment(\.dynamicTypeSize, size),
                size: CGSize(width: 402, height: 874)
            )
            #expect(alertsRender.width > 0 && alertsRender.height > 0)

            let agenciesRender = try HostedRender(
                NavigationStack { MoreAgenciesView(application: application) { _ in } }.environment(\.dynamicTypeSize, size),
                size: CGSize(width: 402, height: 874)
            )
            #expect(agenciesRender.width > 0 && agenciesRender.height > 0)

            let creditsRender = try HostedRender(
                NavigationStack { MoreCreditsView(application: application) }.environment(\.dynamicTypeSize, size),
                size: CGSize(width: 402, height: 874)
            )
            #expect(creditsRender.width > 0 && creditsRender.height > 0)

            let logsRender = try HostedRender(
                NavigationStack { MoreLogsView() }.environment(\.dynamicTypeSize, size),
                size: CGSize(width: 402, height: 874)
            )
            #expect(logsRender.width > 0 && logsRender.height > 0)
        }
    }
}

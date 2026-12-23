//
//  WatchAmbientModeTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import Testing
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
struct WatchAmbientModeTests {

    @Test func `Normal style preserves full opacity and disables border stroke`() {
        let style = WatchAmbientStyle(isLuminanceReduced: false)
        #expect(style.contentOpacity == 1.0)
        #expect(style.badgeFillOpacity == 1.0)
        #expect(style.badgeBorderOpacity == 0.0)
        #expect(style.badgeBorderLineWidth == 0)
        #expect(style.pausesLiveUpdates == false)
    }

    @Test func `Wrist-down style dims fills, enables badge outline, and pauses live updates`() {
        let style = WatchAmbientStyle(isLuminanceReduced: true)
        #expect(style.contentOpacity < 1.0)
        #expect(style.badgeFillOpacity < 0.25)
        #expect(style.badgeBorderOpacity > 0.5)
        #expect(style.badgeBorderLineWidth > 0)
        #expect(style.pausesLiveUpdates == true)
    }

    @Test func `A departure out of walking reach is not faded with increased contrast or the wrist down`() {
        let raised = WatchAmbientStyle(isLuminanceReduced: false)
        #expect(raised.missedDepartureOpacity(increasedContrast: false) == 0.85)
        #expect(raised.missedDepartureOpacity(increasedContrast: true) == 1.0)
        let lowered = WatchAmbientStyle(isLuminanceReduced: true)
        #expect(lowered.missedDepartureOpacity(increasedContrast: false) == 1.0)
        #expect(lowered.missedDepartureOpacity(increasedContrast: true) == 1.0)
    }

    @Test func `Live updates run only when visible, active, and wrist is raised`() {
        #expect(WatchAmbientStyle.shouldRunLiveUpdates(isVisible: true, isActiveScene: true, isLuminanceReduced: false) == true)
        #expect(WatchAmbientStyle.shouldRunLiveUpdates(isVisible: true, isActiveScene: true, isLuminanceReduced: true) == false)
        #expect(WatchAmbientStyle.shouldRunLiveUpdates(isVisible: false, isActiveScene: true, isLuminanceReduced: false) == false)
        #expect(WatchAmbientStyle.shouldRunLiveUpdates(isVisible: true, isActiveScene: false, isLuminanceReduced: false) == false)
    }

    @Test func `Seconds show only with the wrist up and a redraw every second`() {
        let raised = WatchAmbientStyle(isLuminanceReduced: false)
        let lowered = WatchAmbientStyle(isLuminanceReduced: true)
        #expect(raised.showsSeconds(refreshesEverySecond: true))
        #expect(!raised.showsSeconds(refreshesEverySecond: false))
        #expect(!lowered.showsSeconds(refreshesEverySecond: true))
        #expect(!lowered.showsSeconds(refreshesEverySecond: false))
    }

    @Test func `CountdownView renders cleanly in normal and luminance-reduced environments`() throws {
        let departure = Date().addingTimeInterval(300)
        let normal = CountdownView(departure: departure, isRealTime: true, color: .green)
            .environment(\.isLuminanceReduced, false)
        let reduced = CountdownView(departure: departure, isRealTime: true, color: .green)
            .environment(\.isLuminanceReduced, true)

        let normalRender = try HostedRender(normal, size: CGSize(width: 120, height: 44))
        let reducedRender = try HostedRender(reduced, size: CGSize(width: 120, height: 44))

        #expect(normalRender.width > 0 && normalRender.height > 0)
        #expect(reducedRender.width > 0 && reducedRender.height > 0)
    }
}

//
//  MapPanelVoiceOverTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import SwiftUI
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// A VoiceOver rider used to land on a home sheet holding only a search field.
@Suite
struct MapPanelVoiceOverTests {

    private let collapsed = AppSheetRoute.homeCollapsedDetent

    @Test func `VoiceOver raises the collapsed home sheet`() {
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: true, expandsSheet: true, currentDetent: collapsed, isCovered: false) == .medium)
    }

    @Test func `The setting, VoiceOver off, or a sheet already moved leaves it alone`() {
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: true, expandsSheet: false, currentDetent: collapsed, isCovered: false) == nil)
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: false, expandsSheet: true, currentDetent: collapsed, isCovered: false) == nil)
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: true, expandsSheet: true, currentDetent: AppSheetRoute.largeDetent, isCovered: false) == nil)
    }

    /// #1623 follow-up: turning VoiceOver on with a stop open resized the home
    /// sheet hidden underneath it.
    @Test func `A home sheet under a stacked sheet stays where it is`() {
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: true, expandsSheet: true, currentDetent: collapsed, isCovered: true) == nil)
    }

    @Test func `transitSummaryAnnouncement stays silent when VoiceOver is off and speaks bearing when on`() {
        let user = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let stop = Stop(
            id: "s1",
            name: "3rd Ave & Pike St",
            location: CLLocation(latitude: 47.6062, longitude: -122.3221),
            routeIDs: ["r1", "r2"]
        )

        #expect(MapPanelVoiceOver.transitSummaryAnnouncement(
            stops: [stop],
            userCoordinate: user,
            viewportCenter: nil,
            isVoiceOverRunning: false
        ) == nil)

        let enBundlePath = Bundle.obaKitCore.path(forResource: "en", ofType: "lproj")!
        let enBundle = Bundle(path: enBundlePath)!
        let announcement = MapPanelVoiceOver.transitSummaryAnnouncement(
            stops: [stop],
            userCoordinate: nil,
            viewportCenter: user,
            isVoiceOverRunning: true,
            locale: Locale(identifier: "en"),
            bundle: enBundle
        )

        #expect(announcement?.contains("1 nearby stop.") == true)
        #expect(announcement?.contains("Nearest stop: 3rd Ave & Pike St") == true)
        #expect(announcement?.contains("To the East") == true)
        #expect(announcement?.contains("2 routes") == true)
    }

    @Test func `announceTransitSummaryIfNeeded deduplicates repeated summaries`() {
        let origin = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let stop = Stop(
            id: "s1",
            name: "Westlake",
            location: CLLocation(latitude: 47.6112, longitude: -122.3321),
            routeIDs: ["r1"]
        )
        let enBundle = Bundle(path: Bundle.obaKitCore.path(forResource: "en", ofType: "lproj")!)!

        var spoken: [String] = []
        let first = MapPanelVoiceOver.announceTransitSummaryIfNeeded(
            stops: [stop],
            userCoordinate: origin,
            viewportCenter: nil,
            previousSummary: nil,
            isVoiceOverRunning: true,
            locale: Locale(identifier: "en"),
            bundle: enBundle,
            announcer: { spoken.append($0) }
        )
        let second = MapPanelVoiceOver.announceTransitSummaryIfNeeded(
            stops: [stop],
            userCoordinate: origin,
            viewportCenter: nil,
            previousSummary: first,
            isVoiceOverRunning: true,
            locale: Locale(identifier: "en"),
            bundle: enBundle,
            announcer: { spoken.append($0) }
        )

        #expect(spoken.count == 1)
        #expect(first == second)
    }

    @Test func `stopBearingAnnouncement formats compass direction and route count`() {
        let origin = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let stop = Stop(
            id: "s2",
            name: "Broadway & Pine",
            location: CLLocation(latitude: 47.6162, longitude: -122.3200),
            routeIDs: ["r1", "r2", "r3"]
        )
        let enBundle = Bundle(path: Bundle.obaKitCore.path(forResource: "en", ofType: "lproj")!)!

        let summary = MapPanelVoiceOver.stopBearingAnnouncement(
            for: stop,
            userCoordinate: origin,
            viewportCenter: nil,
            locale: Locale(identifier: "en"),
            bundle: enBundle
        )

        #expect(summary?.contains("Broadway & Pine") == true)
        #expect(summary?.contains("To the Northeast") == true)
        #expect(summary?.contains("3 routes") == true)
    }
}

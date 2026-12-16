//
//  TripLiveActivitySmallCardTests.swift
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
@testable import OBAKitCore

/// Verifies empty/elapsed-state UI and VoiceOver fallbacks on
/// `TripLiveActivitySmallCardView` (Watch Smart Stack and CarPlay `.small`).
@MainActor
@Suite(.serialized)
final class TripLiveActivitySmallCardTests {
    private static let formatters = Formatters(
        locale: Locale(identifier: "en_US"),
        calendar: Calendar(identifier: .gregorian),
        themeColors: ThemeColors.shared
    )
    private let presenter = TripActivityPresenter(formatters: TripLiveActivitySmallCardTests.formatters)
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private let staticData = TripAttributes.StaticData(
        routeShortName: "49",
        routeHeadsign: "Downtown Seattle",
        stopID: "1_75403",
        regionID: 1,
        tripID: "trip_49"
    )

    private func arrival(
        offsetSeconds: Int,
        status: TripAttributes.ContentState.ScheduleStatusValue = .onTime,
        deviation: Int = 0
    ) -> TripAttributes.ContentState.ArrivalInfo {
        TripAttributes.ContentState.ArrivalInfo(
            departureTime: Int(now.timeIntervalSince1970) + offsetSeconds,
            scheduleStatus: status,
            scheduleDeviation: deviation,
            isArrival: false
        )
    }

    private var emptyAndElapsedStates: [TripAttributes.ContentState] {
        [
            TripAttributes.ContentState(arrivals: []),
            TripAttributes.ContentState(arrivals: [arrival(offsetSeconds: -60)])
        ]
    }

    @Test func `Display state shows countdown and status when departures remain`() {
        let upcoming = arrival(offsetSeconds: 300)
        let card = TripLiveActivitySmallCardView(
            staticData: staticData,
            contentState: TripAttributes.ContentState(arrivals: [upcoming]),
            isStale: false,
            now: now
        )

        let state = card.displayState(at: now)
        #expect(state.trailingState == .countdown(upcoming))
        #expect(state.statusText != nil)
        #expect(state.statusText != presenter.emptyStateStatusText)
    }

    @Test func `Display state shows fallback dash and status text when empty or elapsed`() {
        for contentState in emptyAndElapsedStates {
            let freshCard = TripLiveActivitySmallCardView(
                staticData: staticData,
                contentState: contentState,
                isStale: false,
                now: now
            )
            let freshDisplay = freshCard.displayState(at: now)
            #expect(
                freshDisplay.trailingState
                    == .fallback(
                        text: presenter.countdownFallbackText,
                        accessibilityLabel: presenter.emptyStateStatusText
                    )
            )
            #expect(freshDisplay.statusText == presenter.emptyStateStatusText)

            let staleCard = TripLiveActivitySmallCardView(
                staticData: staticData,
                contentState: contentState,
                isStale: true,
                now: now
            )
            let staleDisplay = staleCard.displayState(at: now)
            #expect(
                staleDisplay.trailingState
                    == .fallback(
                        text: presenter.countdownFallbackText,
                        accessibilityLabel: presenter.emptyStateStatusText
                    )
            )
            #expect(staleDisplay.statusText == nil)
        }
    }

    @Test func `Accessibility segments announce No upcoming departures when arrivals elapse`() {
        let activeState = TripAttributes.ContentState(arrivals: [arrival(offsetSeconds: 300)])
        let activeSegments = TripLiveActivitySmallCardView.accessibilitySegments(
            staticData: staticData,
            contentState: activeState,
            isStale: false,
            now: now,
            presenter: presenter
        )
        let activeSpoken = TripActivityPresenter.spokenString(activeSegments, now: now)
        #expect(activeSpoken.contains("in 5 minutes"))
        #expect(!activeSpoken.contains(presenter.emptyStateStatusText))

        for emptyOrElapsed in emptyAndElapsedStates {
            let freshSegments = TripLiveActivitySmallCardView.accessibilitySegments(
                staticData: staticData,
                contentState: emptyOrElapsed,
                isStale: false,
                now: now,
                presenter: presenter
            )
            #expect(
                TripActivityPresenter.spokenString(freshSegments, now: now)
                    == "Route 49, Downtown Seattle, No upcoming departures"
            )

            let staleSegments = TripLiveActivitySmallCardView.accessibilitySegments(
                staticData: staticData,
                contentState: emptyOrElapsed,
                isStale: true,
                now: now,
                presenter: presenter
            )
            #expect(
                TripActivityPresenter.spokenString(staleSegments, now: now)
                    == "Route 49, Downtown Seattle, No upcoming departures, \(LiveActivityStaleChrome.warningText)"
            )
        }

        let unresolvedRouteData = TripAttributes.StaticData(
            routeShortName: "",
            routeDisplayName: "Link Light Rail",
            routeHeadsign: "Downtown Seattle",
            stopID: "1_75403"
        )
        let unresolvedSegments = TripLiveActivitySmallCardView.accessibilitySegments(
            staticData: unresolvedRouteData,
            contentState: TripAttributes.ContentState(arrivals: []),
            isStale: false,
            now: now,
            presenter: presenter
        )
        #expect(
            TripActivityPresenter.spokenString(unresolvedSegments, now: now)
                == "Route Link Light Rail, Downtown Seattle, No upcoming departures"
        )
    }

    @Test func `Small card renders compactly across active, elapsed, and stale states`() {
        let targetSize = CGSize(width: 180, height: 200)
        let activeCard = TripLiveActivitySmallCardView(
            staticData: staticData,
            contentState: TripAttributes.ContentState(arrivals: [arrival(offsetSeconds: 300)]),
            isStale: false,
            now: now
        )
        let elapsedCard = TripLiveActivitySmallCardView(
            staticData: staticData,
            contentState: TripAttributes.ContentState(arrivals: [arrival(offsetSeconds: -60)]),
            isStale: false,
            now: now
        )
        let staleElapsedCard = TripLiveActivitySmallCardView(
            staticData: staticData,
            contentState: TripAttributes.ContentState(arrivals: [arrival(offsetSeconds: -60)]),
            isStale: true,
            now: now
        )

        let activeSize = UIHostingController(rootView: activeCard).sizeThatFits(in: targetSize)
        let elapsedSize = UIHostingController(rootView: elapsedCard).sizeThatFits(in: targetSize)
        let staleSize = UIHostingController(rootView: staleElapsedCard).sizeThatFits(in: targetSize)

        #expect(activeSize.height > 0)
        #expect(elapsedSize.height > 0)
        #expect(staleSize.height > 0)
        // The elapsed and stale states swap text in place, so neither should
        // grow the card past the active layout (1 pt allows for rounding).
        #expect(elapsedSize.height <= activeSize.height + 1)
        #expect(staleSize.height <= activeSize.height + 1)
    }
}

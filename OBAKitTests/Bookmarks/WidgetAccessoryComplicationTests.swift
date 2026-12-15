//
//  WidgetAccessoryComplicationTests.swift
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

@MainActor
@Suite(.serialized)
struct WidgetAccessoryComplicationTests {
    private static let formatters = Formatters(
        locale: Locale(identifier: "en_US"),
        calendar: Calendar(identifier: .gregorian),
        themeColors: ThemeColors.shared
    )

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func makePresentation(
        title: String = "15th & Galer",
        departures: [ComplicationDepartureItem],
        isEmptyState: Bool = false,
        isStale: Bool = false
    ) -> ComplicationPresentation {
        ComplicationPresentation(
            title: title,
            departures: departures,
            fallbackMessage: "No departures in the next 60 min",
            isEmptyState: isEmptyState,
            isStale: isStale
        )
    }

    private func makeDepartureItem(
        id: String,
        route: String,
        headsign: String?,
        countdown: String,
        status: ScheduleStatus = .onTime,
        isRealTime: Bool = true
    ) -> ComplicationDepartureItem {
        ComplicationDepartureItem(
            id: id,
            routeName: route,
            headsign: headsign,
            countdownText: countdown,
            clockTimeText: "9:46 AM",
            scheduleStatus: status,
            isRealTime: isRealTime,
            accessibilityLabel: "\(route) \(headsign ?? ""), \(countdown)"
        )
    }

    private func renderSnapshotData(
        presentation: ComplicationPresentation,
        family: ComplicationFamily,
        renderingMode: ComplicationRenderingMode = .fullColor,
        isLuminanceReduced: Bool = false
    ) throws -> (image: CGImage, data: Data) {
        let size: CGSize = switch family {
        case .accessoryRectangular:
            CGSize(width: 170, height: 72)
        case .accessoryCircular:
            CGSize(width: 54, height: 54)
        case .accessoryInline:
            CGSize(width: 200, height: 24)
        }

        let view = NextDepartureComplicationContentView(
            presentation: presentation,
            family: family,
            renderingMode: renderingMode,
            statusColor: { status in
                Color(Self.formatters.colorForScheduleStatus(status))
            }
        )
        .frame(width: size.width, height: size.height)
        .environment(\.isLuminanceReduced, isLuminanceReduced)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        let cgImage = try #require(renderer.cgImage)
        let uiImage = UIImage(cgImage: cgImage)
        let png = try #require(uiImage.pngData())
        return (cgImage, png)
    }

    // MARK: - Presentation Logic

    @Test func `Empty bookmark produces empty presentation`() {
        let presentation = ComplicationPresentation(
            bookmark: nil,
            departures: nil,
            scheduledDepartures: nil,
            formatters: Self.formatters,
            now: now,
            emptyTitle: "Next Departure",
            fallbackMessage: "Turn on Show in Today View widget"
        )

        #expect(presentation.isEmptyState)
        #expect(presentation.departures.isEmpty)
        #expect(!presentation.isMultiRoute)
        #expect(presentation.primaryDeparture == nil)
    }

    @Test func `Single-route and multi-route presentations are distinguished`() {
        let singleRoute = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", countdown: "4m"),
            makeDepartureItem(id: "2", route: "44", headsign: "Ballard", countdown: "19m")
        ])
        #expect(!singleRoute.isMultiRoute)
        #expect(singleRoute.primaryDeparture?.routeName == "44")

        let multiRoute = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", countdown: "4m"),
            makeDepartureItem(id: "2", route: "8", headsign: "Seattle Center", countdown: "9m")
        ])
        #expect(multiRoute.isMultiRoute)
    }

    @Test func `Filters past departures and falls back to scheduled timetable when offline`() throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(
            name: "Work Stop",
            regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier,
            stop: stop
        )
        let pastScheduled = ScheduledDeparture(
            tripID: "past_trip",
            routeID: "1_44",
            tripHeadsign: "Ballard",
            route: nil,
            date: now.addingTimeInterval(-120)
        )
        let upcomingScheduled = ScheduledDeparture(
            tripID: "future_trip",
            routeID: "1_44",
            tripHeadsign: "Ballard",
            route: nil,
            date: now.addingTimeInterval(360)
        )

        let presentation = ComplicationPresentation(
            bookmark: bookmark,
            departures: [],
            scheduledDepartures: [pastScheduled, upcomingScheduled],
            formatters: Self.formatters,
            now: now,
            emptyTitle: "Next Departure",
            fallbackMessage: "No departures",
            isStale: true
        )

        #expect(!presentation.isEmptyState)
        #expect(presentation.isStale)
        #expect(presentation.departures.count == 1)
        #expect(presentation.primaryDeparture?.isRealTime == false)
        #expect(presentation.primaryDeparture?.scheduleStatus == .unknown)
    }

    @Test func `WidgetKinds registers nextDepartureWidget in timelineKinds`() {
        #expect(WidgetKinds.timelineKinds.contains(WidgetKinds.nextDepartureWidget))
    }

    // MARK: - Snapshot & Rendering Mode Tests

    @Test(arguments: ComplicationFamily.allCases)
    func `Snapshot renders non-empty bitmap for all accessory families`(family: ComplicationFamily) throws {
        let presentation = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "49", headsign: "Downtown", countdown: "5m")
        ])

        let snapshot = try renderSnapshotData(presentation: presentation, family: family)
        #expect(snapshot.image.width > 0)
        #expect(snapshot.image.height > 0)
        #expect(!snapshot.data.isEmpty)
    }

    @Test func `Single-route and multi-route accessoryRectangular layouts render distinct snapshots`() throws {
        let singleRoute = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", countdown: "4m"),
            makeDepartureItem(id: "2", route: "44", headsign: "Ballard", countdown: "16m")
        ])
        let multiRoute = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", countdown: "4m"),
            makeDepartureItem(id: "2", route: "8", headsign: "Capitol Hill", countdown: "11m")
        ])

        let singleSnap = try renderSnapshotData(presentation: singleRoute, family: .accessoryRectangular)
        let multiSnap = try renderSnapshotData(presentation: multiRoute, family: .accessoryRectangular)
        #expect(singleSnap.data != multiSnap.data)
    }

    @Test func `Dimmed luminance and tinted rendering modes adapt rectangular complication output`() throws {
        let presentation = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "10", headsign: "Capitol Hill", countdown: "3m", status: .delayed)
        ])

        let fullColor = try renderSnapshotData(
            presentation: presentation,
            family: .accessoryRectangular,
            renderingMode: .fullColor,
            isLuminanceReduced: false
        )
        let tinted = try renderSnapshotData(
            presentation: presentation,
            family: .accessoryRectangular,
            renderingMode: .accented,
            isLuminanceReduced: false
        )
        let vibrant = try renderSnapshotData(
            presentation: presentation,
            family: .accessoryRectangular,
            renderingMode: .vibrant,
            isLuminanceReduced: false
        )
        let dimmed = try renderSnapshotData(
            presentation: presentation,
            family: .accessoryRectangular,
            renderingMode: .fullColor,
            isLuminanceReduced: true
        )

        #expect(fullColor.data != tinted.data)
        #expect(fullColor.data != vibrant.data)
        #expect(fullColor.data != dimmed.data)
    }
}

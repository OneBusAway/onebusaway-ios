//
//  WidgetAccessoryComplicationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreGraphics
import Foundation
import SwiftUI
import Testing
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
        departures: [StopBoardDepartureItem],
        isEmptyState: Bool = false,
        isStale: Bool = false
    ) -> StopBoardPresentation {
        StopBoardPresentation(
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
        minutesFromNow: TimeInterval,
        countdown: String,
        status: ScheduleStatus = .onTime,
        isRealTime: Bool = true
    ) -> StopBoardDepartureItem {
        StopBoardDepartureItem(
            id: id,
            routeName: route,
            headsign: headsign,
            departureDate: now.addingTimeInterval(minutesFromNow * 60),
            countdownText: countdown,
            clockTimeText: "9:46 AM",
            scheduleStatus: status,
            isRealTime: isRealTime,
            accessibilityLabel: "\(route) \(headsign ?? ""), \(countdown)"
        )
    }

    private func renderSnapshotData(
        presentation: StopBoardPresentation,
        family: StopBoardFamily,
        renderingMode: StopBoardRenderingMode = .fullColor,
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

        let view = StopBoardContentView(
            presentation: presentation,
            family: family,
            renderingMode: renderingMode,
            referenceDate: now,
            statusColor: { status in
                Color(Self.formatters.colorForScheduleStatus(status))
            }
        )
        .frame(width: size.width, height: size.height)
        .environment(\.isLuminanceReduced, isLuminanceReduced)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        let cgImage = try #require(renderer.cgImage)

        // Draw into an explicit RGBA8 buffer so comparisons don't depend on
        // ImageIO PNG encoding (which can fail in headless CI environments).
        let width = cgImage.width
        let height = cgImage.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (cgImage, Data(buffer))
    }

    // MARK: - Presentation Logic

    @Test func `Empty bookmark produces empty presentation`() {
        let presentation = StopBoardPresentation(
            bookmark: nil,
            departures: nil,
            scheduledDepartures: nil,
            formatters: Self.formatters,
            now: now,
            emptyTitle: "Stop Departures Board",
            fallbackMessage: "Turn on Show in Today View widget"
        )

        #expect(presentation.isEmptyState)
        #expect(presentation.departures.isEmpty)
        #expect(!presentation.isMultiRoute)
        #expect(presentation.additionalCount == 0)
        #expect(presentation.primaryDeparture == nil)
        #expect(presentation.progressFraction(at: now) == 0)
    }

    @Test func `Single-route and multi-route presentations are distinguished`() {
        let singleRoute = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", minutesFromNow: 4, countdown: "4m"),
            makeDepartureItem(id: "2", route: "44", headsign: "Ballard", minutesFromNow: 19, countdown: "19m")
        ])
        #expect(!singleRoute.isMultiRoute)
        #expect(singleRoute.additionalCount == 1)
        #expect(singleRoute.primaryDeparture?.routeName == "44")

        let multiRoute = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", minutesFromNow: 4, countdown: "4m"),
            makeDepartureItem(id: "2", route: "8", headsign: "Seattle Center", minutesFromNow: 9, countdown: "9m")
        ])
        #expect(multiRoute.isMultiRoute)
        #expect(multiRoute.additionalCount == 1)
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

        let presentation = StopBoardPresentation(
            bookmark: bookmark,
            departures: [],
            scheduledDepartures: [pastScheduled, upcomingScheduled],
            formatters: Self.formatters,
            now: now,
            emptyTitle: "Stop Departures Board",
            fallbackMessage: "No departures",
            isStale: true
        )

        #expect(!presentation.isEmptyState)
        #expect(presentation.isStale)
        #expect(presentation.departures.count == 1)
        #expect(presentation.primaryDeparture?.isRealTime == false)
        #expect(presentation.primaryDeparture?.scheduleStatus == .unknown)
        #expect(presentation.primaryDeparture?.departureDate == upcomingScheduled.date)
    }

    @Test func `Timeline planner adds 59s pre-NOW boundary and minute ticks up to 64-entry cap and reloads at last entry when capped`() {
        let departure = now.addingTimeInterval(25 * 60)
        let plan = StopBoardTimelinePlanner().plan(
            liveDates: [departure],
            scheduledDates: [],
            now: now
        )

        #expect(plan.entryDates.first == now)
        #expect(plan.entryDates.contains(departure))
        #expect(plan.entryDates.contains(departure.addingTimeInterval(-59)))
        #expect(plan.entryDates.contains(now.addingTimeInterval(60)))
        #expect(plan.entryDates.count <= 64)
        #expect(plan.reloadDate == now.addingTimeInterval(30 * 60))

        // Verify strict monotonic increasing timestamps.
        for pair in zip(plan.entryDates, plan.entryDates.dropFirst()) {
            #expect(pair.0 < pair.1)
        }

        // Busy stop with > 64 boundaries caps at 64 entries and pulls reloadDate in to the last emitted entry.
        let busyDepartures = (1...35).map { now.addingTimeInterval(Double($0) * 45) }
        let busyPlan = StopBoardTimelinePlanner().plan(
            liveDates: busyDepartures,
            scheduledDates: [],
            now: now
        )
        #expect(busyPlan.entryDates.count == 64)
        #expect(busyPlan.reloadDate == busyPlan.entryDates.last)
        #expect(busyPlan.reloadDate < now.addingTimeInterval(30 * 60))
    }

    @Test func `Fallback message distinguishes live empty fetches from failed or offline-depleted caches`() {
        let liveEmpty = StopBoardPresentation.fallbackMessage(
            hasBookmark: true,
            isMissingSelection: false,
            hasLoadedDepartures: true,
            savedAt: nil,
            noBookmarksMessage: "empty",
            chooseBookmarkMessage: "choose",
            noDataMessage: "tap",
            noDeparturesMessage: "none60"
        )
        #expect(liveEmpty == "none60")

        let failedFetch = StopBoardPresentation.fallbackMessage(
            hasBookmark: true,
            isMissingSelection: false,
            hasLoadedDepartures: false,
            savedAt: nil,
            noBookmarksMessage: "empty",
            chooseBookmarkMessage: "choose",
            noDataMessage: "tap",
            noDeparturesMessage: "none60"
        )
        #expect(failedFetch == "tap")

        let offlineDepleted = StopBoardPresentation.fallbackMessage(
            hasBookmark: true,
            isMissingSelection: false,
            hasLoadedDepartures: true,
            savedAt: now.addingTimeInterval(-300),
            noBookmarksMessage: "empty",
            chooseBookmarkMessage: "choose",
            noDataMessage: "tap",
            noDeparturesMessage: "none60"
        )
        #expect(offlineDepleted == "tap")

        let missingSelection = StopBoardPresentation.fallbackMessage(
            hasBookmark: false,
            isMissingSelection: true,
            hasLoadedDepartures: false,
            savedAt: nil,
            noBookmarksMessage: "empty",
            chooseBookmarkMessage: "choose",
            noDataMessage: "tap",
            noDeparturesMessage: "none60"
        )
        #expect(missingSelection == "choose")

        let noBookmarks = StopBoardPresentation.fallbackMessage(
            hasBookmark: false,
            isMissingSelection: false,
            hasLoadedDepartures: false,
            savedAt: nil,
            noBookmarksMessage: "empty",
            chooseBookmarkMessage: "choose",
            noDataMessage: "tap",
            noDeparturesMessage: "none60"
        )
        #expect(noBookmarks == "empty")
    }

    @Test func `Missing selection presentation avoids duplicate header and body text across families`() throws {
        let boardViewPresentation = StopBoardPresentation(
            bookmark: nil,
            departures: nil,
            scheduledDepartures: nil,
            formatters: Self.formatters,
            now: now,
            emptyTitle: WidgetStrings.stopBoardDisplayName,
            fallbackMessage: WidgetStrings.controlChooseBookmark,
            inlineEmptyText: WidgetStrings.controlChooseBookmark
        )
        #expect(boardViewPresentation.title == WidgetStrings.stopBoardDisplayName)
        #expect(boardViewPresentation.fallbackMessage == WidgetStrings.controlChooseBookmark)
        #expect(boardViewPresentation.title != boardViewPresentation.fallbackMessage)
        #expect(boardViewPresentation.accessibilityLabel(for: .accessoryRectangular) == "\(WidgetStrings.stopBoardDisplayName), \(WidgetStrings.controlChooseBookmark)")
        #expect(boardViewPresentation.accessibilityLabel(for: .accessoryInline) == "\(WidgetStrings.stopBoardDisplayName), \(WidgetStrings.controlChooseBookmark)")

        let duplicatedFallback = StopBoardPresentation(
            bookmark: nil,
            departures: nil,
            scheduledDepartures: nil,
            formatters: Self.formatters,
            now: now,
            emptyTitle: WidgetStrings.controlChooseBookmark,
            fallbackMessage: WidgetStrings.controlChooseBookmark
        )
        #expect(duplicatedFallback.accessibilityLabel(for: .accessoryRectangular) == WidgetStrings.controlChooseBookmark)
        #expect(duplicatedFallback.accessibilityLabel(for: .accessoryCircular) == WidgetStrings.controlChooseBookmark)
        #expect(duplicatedFallback.accessibilityLabel(for: .accessoryInline) == WidgetStrings.controlChooseBookmark)

        let boardSnap = try renderSnapshotData(presentation: boardViewPresentation, family: .accessoryRectangular)
        let dedupSnap = try renderSnapshotData(presentation: duplicatedFallback, family: .accessoryRectangular)
        let inlineSnap = try renderSnapshotData(presentation: boardViewPresentation, family: .accessoryInline)
        #expect(boardSnap.data != dedupSnap.data)
        #expect(!inlineSnap.data.isEmpty)
    }

    @Test func `Single-route upcoming departures exclude subsequent departures on other routes`() throws {
        let mixedAfterTwo = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", minutesFromNow: 4, countdown: "4m"),
            makeDepartureItem(id: "2", route: "44", headsign: "Ballard", minutesFromNow: 8, countdown: "8m"),
            makeDepartureItem(id: "3", route: "8", headsign: "Seattle Center", minutesFromNow: 9, countdown: "9m")
        ])

        #expect(!mixedAfterTwo.isMultiRoute)
        #expect(mixedAfterTwo.sameRouteUpcomingDepartures.map(\.routeName) == ["44"])
        #expect(mixedAfterTwo.sameRouteUpcomingDepartures.map(\.countdownText) == ["8m"])

        let allSameRoute = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", minutesFromNow: 4, countdown: "4m"),
            makeDepartureItem(id: "2", route: "44", headsign: "Ballard", minutesFromNow: 8, countdown: "8m"),
            makeDepartureItem(id: "3", route: "44", headsign: "Ballard", minutesFromNow: 9, countdown: "9m")
        ])
        #expect(allSameRoute.sameRouteUpcomingDepartures.map(\.countdownText) == ["8m", "9m"])

        let mixedSnap = try renderSnapshotData(presentation: mixedAfterTwo, family: .accessoryRectangular)
        let sameSnap = try renderSnapshotData(presentation: allSameRoute, family: .accessoryRectangular)
        #expect(mixedSnap.data != sameSnap.data)
    }

    @Test func `Missing or cross-region selected bookmark returns missingSelection instead of falling back to top favorite`() throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let region1ID = Fixtures.pugetSoundRegion.regionIdentifier
        let region2ID = region1ID + 100

        let favorite = Bookmark(name: "Top Fav", regionIdentifier: region1ID, stop: stop)
        favorite.isFavorite = true
        let otherSelected = Bookmark(name: "Chosen", regionIdentifier: region1ID, stop: stop)
        let crossRegion = Bookmark(name: "Other Region", regionIdentifier: region2ID, stop: stop)

        // Nil selection falls back to top favorite.
        let defaultResolution = StopBoardBookmarkResolution.resolve(
            bookmarkID: nil,
            allBookmarks: [favorite, otherSelected, crossRegion],
            favoriteBookmarks: [favorite],
            regionIdentifier: region1ID
        )
        #expect(defaultResolution == .resolved(favorite.snapshot))

        // Valid selection resolves to itself.
        let explicitResolution = StopBoardBookmarkResolution.resolve(
            bookmarkID: otherSelected.id,
            allBookmarks: [favorite, otherSelected, crossRegion],
            favoriteBookmarks: [favorite],
            regionIdentifier: region1ID
        )
        #expect(explicitResolution == .resolved(otherSelected.snapshot))

        // Deleted bookmark ID returns missingSelection even when favorite exists.
        let deletedResolution = StopBoardBookmarkResolution.resolve(
            bookmarkID: UUID(),
            allBookmarks: [favorite, otherSelected, crossRegion],
            favoriteBookmarks: [favorite],
            regionIdentifier: region1ID
        )
        #expect(deletedResolution == .missingSelection)

        // Cross-region bookmark ID returns missingSelection in region1.
        let crossRegionResolution = StopBoardBookmarkResolution.resolve(
            bookmarkID: crossRegion.id,
            allBookmarks: [favorite, otherSelected, crossRegion],
            favoriteBookmarks: [favorite],
            regionIdentifier: region1ID
        )
        #expect(crossRegionResolution == .missingSelection)
    }

    @Test func `Default selection resolves top favorite from WidgetBookmarkGroupCatalog group order`() {
        let regionID = Fixtures.pugetSoundRegion.regionIdentifier
        let groupA = BookmarkGroupSnapshot(name: "Morning", sortOrder: 0)
        let groupB = BookmarkGroupSnapshot(name: "Evening", sortOrder: 1)

        let ungroupedFav = BookmarkSnapshot(
            groupID: nil,
            name: "Ungrouped",
            regionIdentifier: regionID,
            stopID: "1_1",
            stopName: "Stop 1",
            isFavorite: true,
            sortOrder: 0
        )
        let groupBFav = BookmarkSnapshot(
            groupID: groupB.id,
            name: "Evening Bus",
            regionIdentifier: regionID,
            stopID: "1_2",
            stopName: "Stop 2",
            isFavorite: true,
            sortOrder: 0
        )
        let groupAFav = BookmarkSnapshot(
            groupID: groupA.id,
            name: "Morning Bus",
            regionIdentifier: regionID,
            stopID: "1_3",
            stopName: "Stop 3",
            isFavorite: true,
            sortOrder: 0
        )

        let all = [ungroupedFav, groupBFav, groupAFav]
        let selection = WidgetBookmarkGroupCatalog.favorites(
            inGroup: nil,
            bookmarks: all,
            groups: [groupB, groupA],
            regionIdentifier: regionID
        )
        guard case .bookmarks(let favorites) = selection else {
            Issue.record("Expected .bookmarks selection for groupID == nil")
            return
        }

        let resolved = StopBoardBookmarkResolution.resolve(
            bookmarkID: nil,
            allBookmarks: all,
            favoriteBookmarks: favorites,
            regionIdentifier: regionID
        )
        #expect(resolved == .resolved(groupAFav))
    }

    @Test func `Offline saved departures render circular offline indicator and include saved label in VoiceOver across all families`() throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(
            name: "15th & Galer",
            regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier,
            stop: stop
        )
        let savedAt = now.addingTimeInterval(-600)
        let expectedSavedText = Self.formatters.timeFormatter.string(from: savedAt)

        let scheduled = ScheduledDeparture(
            tripID: "offline_trip",
            routeID: "1_44",
            tripHeadsign: "Ballard",
            route: nil,
            date: now.addingTimeInterval(360)
        )

        let livePresentation = makePresentation(
            departures: [makeDepartureItem(id: "1", route: "44", headsign: "Ballard", minutesFromNow: 6, countdown: "6m")],
            isStale: false
        )
        let offlinePresentation = StopBoardPresentation(
            bookmark: bookmark,
            departures: [],
            scheduledDepartures: [scheduled],
            formatters: Self.formatters,
            now: now,
            emptyTitle: "Stop Departures Board",
            fallbackMessage: "Tap for more information",
            isStale: true,
            savedAt: savedAt
        )

        for family in StopBoardFamily.allCases {
            let label = offlinePresentation.accessibilityLabel(for: family)
            #expect(label.contains(expectedSavedText))
        }

        let liveCircular = try renderSnapshotData(presentation: livePresentation, family: .accessoryCircular)
        let offlineCircular = try renderSnapshotData(presentation: offlinePresentation, family: .accessoryCircular)
        #expect(liveCircular.data != offlineCircular.data)
    }

    @Test func `WidgetKinds registers stopBoardWidget in timelineKinds`() {
        #expect(WidgetKinds.timelineKinds.contains(WidgetKinds.stopBoardWidget))
    }

    // MARK: - Snapshot & Rendering Mode Tests

    @Test(arguments: StopBoardFamily.allCases)
    func `Snapshot renders non-empty bitmap for all accessory families`(family: StopBoardFamily) throws {
        let presentation = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "49", headsign: "Downtown", minutesFromNow: 5, countdown: "5m")
        ])

        let snapshot = try renderSnapshotData(presentation: presentation, family: family)
        #expect(snapshot.image.width > 0)
        #expect(snapshot.image.height > 0)
        #expect(!snapshot.data.isEmpty)
    }

    @Test func `Single-route and multi-route accessoryRectangular layouts render distinct snapshots`() throws {
        let singleRoute = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", minutesFromNow: 4, countdown: "4m"),
            makeDepartureItem(id: "2", route: "44", headsign: "Ballard", minutesFromNow: 16, countdown: "16m")
        ])
        let multiRoute = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "44", headsign: "Ballard", minutesFromNow: 4, countdown: "4m"),
            makeDepartureItem(id: "2", route: "8", headsign: "Capitol Hill", minutesFromNow: 11, countdown: "11m")
        ])

        let singleSnap = try renderSnapshotData(presentation: singleRoute, family: .accessoryRectangular)
        let multiSnap = try renderSnapshotData(presentation: multiRoute, family: .accessoryRectangular)
        #expect(singleSnap.data != multiSnap.data)
    }

    @Test func `Dimmed luminance and tinted rendering modes adapt rectangular complication output`() throws {
        let presentation = makePresentation(departures: [
            makeDepartureItem(id: "1", route: "10", headsign: "Capitol Hill", minutesFromNow: 3, countdown: "3m", status: .delayed)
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

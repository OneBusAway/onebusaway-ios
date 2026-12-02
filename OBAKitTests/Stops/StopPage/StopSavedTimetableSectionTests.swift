//
//  StopSavedTimetableSectionTests.swift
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

/// Tests for `StopSavedTimetableSection` and its row presentation, filtering,
/// accessibility labeling, route badge fallback, and `StopDeparturesSections`
/// integration when offline timetable data is displayed.
@MainActor
@Suite(.serialized)
final class StopSavedTimetableSectionTests: OBATestCase {

    // MARK: - Fixtures & Helpers

    private let referenceDate = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func makeRoute(
        id: String = "1_100",
        shortName: String = "10",
        colorHex: String? = "0055AA",
        textColorHex: String? = "FFFFFF",
        agencyID: String = "1"
    ) throws -> Route {
        var dict: [String: Any] = [
            "id": id,
            "agencyId": agencyID,
            "shortName": shortName,
            "type": 3
        ]
        if let colorHex {
            dict["color"] = colorHex
        }
        if let textColorHex {
            dict["textColor"] = textColorHex
        }
        return try Fixtures.dictionaryToModel(type: Route.self, dictionary: dict)
    }

    private func makeScheduledDeparture(
        tripID: String = "trip_1",
        routeID: String = "1_100",
        tripHeadsign: String = "Downtown",
        route: Route? = nil,
        date: Date
    ) -> ScheduledDeparture {
        ScheduledDeparture(
            tripID: tripID,
            routeID: routeID,
            tripHeadsign: tripHeadsign,
            route: route,
            date: date
        )
    }

    private func makeFormatters(timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!) -> Formatters {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors()
        )
        formatters.timeFormatter.timeZone = timeZone
        return formatters
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
    }

    private struct HostedTimetable {
        var rowsPerSection: [Int] = []
        var totalRows: Int { rowsPerSection.reduce(0, +) }
        var cellAccessibilityLabels: [String] = []
    }

    private func hostSection(
        departures: [ScheduledDeparture],
        formatters: Formatters? = nil,
        reducedColors: Bool = false,
        compactMode: Bool = false,
        layoutDirection: LayoutDirection = .leftToRight,
        dynamicTypeSize: DynamicTypeSize = .large
    ) throws -> HostedTimetable {
        let suiteName = "StopSavedTimetableSectionTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.set(reducedColors, forKey: UserDefaultsStore.stopUIReducedColorsKey)
        defaults.set(compactMode, forKey: UserDefaultsStore.stopTripCompactModeKey)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let resolvedFormatters = formatters ?? makeFormatters()
        let rootView = List {
            StopSavedTimetableSection(departures: departures)
        }
        .environment(\.obaFormatters, resolvedFormatters)
        .environment(\.layoutDirection, layoutDirection)
        .environment(\.dynamicTypeSize, dynamicTypeSize)
        .defaultAppStorage(defaults)

        let controller = UIHostingController(rootView: rootView)
        let window = UIWindow(windowScene: try testWindowScene())
        window.overrideUserInterfaceStyle = .light
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 2400)
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date())

        let collectionView = try #require(
            descendants(of: controller.view).lazy.compactMap { $0 as? UICollectionView }.first
        )
        collectionView.layoutIfNeeded()

        var result = HostedTimetable()
        result.rowsPerSection = (0..<collectionView.numberOfSections).map {
            collectionView.numberOfItems(inSection: $0)
        }

        let visibleIndexPaths = collectionView.indexPathsForVisibleItems.sorted()
        for indexPath in visibleIndexPaths {
            guard let cell = collectionView.cellForItem(at: indexPath) else { continue }
            if let a11yLabel = cell.accessibilityLabel, !a11yLabel.isEmpty {
                result.cellAccessibilityLabels.append(a11yLabel)
            } else {
                let subA11y = descendants(of: cell)
                    .compactMap(\.accessibilityLabel)
                    .filter { !$0.isEmpty }
                if let first = subA11y.first {
                    result.cellAccessibilityLabels.append(first)
                }
            }
        }

        return result
    }

    private func makeStopPageContent(
        departures: [ArrivalDeparture] = [],
        scheduledDepartures: [ScheduledDeparture] = [],
        hasLoadedArrivals: Bool = false,
        hasError: Bool = true
    ) -> StopPageContent {
        StopPageContent(
            stop: nil,
            allDepartures: departures,
            hasLoadedArrivals: hasLoadedArrivals,
            preferences: StopPreferences(),
            isListFiltered: false,
            arrivalDepartureFilter: .all,
            isLoading: false,
            hasError: hasError,
            isBrokenBookmark: false,
            scheduledDepartures: scheduledDepartures
        )
    }

    private func hostDeparturesSections(
        _ content: StopPageContent
    ) throws -> [Int] {
        let view = StopDeparturesSections(
            content: content,
            survey: nil,
            stopID: "1_10020",
            serviceAlerts: [],
            onDemandServices: [],
            sortType: content.isGrouped ? .route : .time,
            walkMinutes: nil,
            pillDirections: .none,
            minutesAfter: 30,
            isBrokenBookmark: false,
            errorText: nil,
            showsDonation: false,
            isLoadMoreExhausted: false,
            isLoading: false,
            pastCollapsed: false,
            expandedRouteID: nil,
            highlightedTripID: nil,
            statusProvider: { DepartureStatus(arrivalDeparture: $0) },
            alarmLookup: { _ in nil },
            alarmLeadTime: { _ in 10 },
            canAlarm: { _ in false },
            actionsProvider: { _ in
                DepartureRowActions(
                    canAlarm: false,
                    hasAlarm: false,
                    onAlarmToggle: {},
                    onSchedule: {},
                    onBookmark: {},
                    onShowTrip: {},
                    onShareTrip: {},
                    makePreview: { AnyView(EmptyView()) }
                )
            },
            onSurveyNext: { _ in },
            onSurveyDismiss: {},
            onSurveyExternal: {},
            onDonate: {},
            onDonationClose: {},
            onSelectAlert: { _ in },
            onSelectOnDemandService: { _ in },
            onChangeMode: { _ in },
            onTogglePast: {},
            onToggleRoute: { _ in },
            onSelectDeparture: { _ in },
            onAlarmToggle: { _ in },
            onRetry: {},
            onShowAllRoutes: {},
            onShowAllDepartureTypes: {},
            onLoadMore: {}
        )

        let controller = UIHostingController(rootView: List { view })
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 2400)
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date())

        let collectionView = try #require(
            descendants(of: controller.view).lazy.compactMap { $0 as? UICollectionView }.first
        )
        collectionView.layoutIfNeeded()

        return (0..<collectionView.numberOfSections).map {
            collectionView.numberOfItems(inSection: $0)
        }
    }

    // MARK: - Section Filtering & Future/Past Boundaries

    @Test func `Section filters out past departures and keeps present and future departures`() throws {
        let now = Date()
        let pastTwoMin = makeScheduledDeparture(
            tripID: "past_2m",
            routeID: "1_10",
            tripHeadsign: "Past Trip",
            date: now.addingTimeInterval(-120)
        )
        let pastSixtyOneSec = makeScheduledDeparture(
            tripID: "past_61s",
            routeID: "1_11",
            tripHeadsign: "Just Missed",
            date: now.addingTimeInterval(-61)
        )
        let presentNow = makeScheduledDeparture(
            tripID: "present",
            routeID: "1_12",
            tripHeadsign: "Departing Now",
            date: now.addingTimeInterval(10)
        )
        let futureTenMin = makeScheduledDeparture(
            tripID: "future_10m",
            routeID: "1_13",
            tripHeadsign: "Future Trip",
            date: now.addingTimeInterval(600)
        )

        let hosted = try hostSection(departures: [pastTwoMin, pastSixtyOneSec, presentNow, futureTenMin])
        #expect(hosted.rowsPerSection == [2])
    }

    @Test func `Section renders zero rows when all scheduled departures are in the past`() throws {
        let now = Date()
        let departures = [
            makeScheduledDeparture(tripID: "p1", tripHeadsign: "Old 1", date: now.addingTimeInterval(-300)),
            makeScheduledDeparture(tripID: "p2", tripHeadsign: "Old 2", date: now.addingTimeInterval(-120)),
            makeScheduledDeparture(tripID: "p3", tripHeadsign: "Old 3", date: now.addingTimeInterval(-65))
        ]

        let hosted = try hostSection(departures: departures)
        #expect(hosted.rowsPerSection == [0])
    }

    @Test func `Section renders zero rows when departures array is empty`() throws {
        let hosted = try hostSection(departures: [])
        #expect(hosted.rowsPerSection == [0])
    }

    @Test func `Section renders all upcoming departures`() throws {
        let now = Date()
        let first = makeScheduledDeparture(tripID: "t1", routeID: "1_1", tripHeadsign: "First Stop", date: now.addingTimeInterval(180))
        let second = makeScheduledDeparture(tripID: "t2", routeID: "1_2", tripHeadsign: "Second Stop", date: now.addingTimeInterval(420))
        let third = makeScheduledDeparture(tripID: "t3", routeID: "1_3", tripHeadsign: "Third Stop", date: now.addingTimeInterval(900))

        let hosted = try hostSection(departures: [first, second, third])
        #expect(hosted.rowsPerSection == [3])
    }

    // MARK: - Route Name Fallback & Badge Presentation

    struct RouteFallbackCase: Sendable {
        let description: String
        let routeID: String
        let routeShortName: String?
        let expectedDisplayName: String
    }

    @Test(arguments: [
        RouteFallbackCase(
            description: "Uses route shortName when route model is present",
            routeID: "1_100",
            routeShortName: "44",
            expectedDisplayName: "44"
        ),
        RouteFallbackCase(
            description: "Falls back to routeID when route model is nil",
            routeID: "1_999",
            routeShortName: nil,
            expectedDisplayName: "1_999"
        ),
        RouteFallbackCase(
            description: "Uses RapidRide shortName when route model has multi-character name",
            routeID: "1_102581",
            routeShortName: "E Line",
            expectedDisplayName: "E Line"
        )
    ])
    func `Row resolves route name from route shortName or falls back to routeID`(
        testCase: RouteFallbackCase
    ) throws {
        let route = try testCase.routeShortName.map {
            try makeRoute(id: testCase.routeID, shortName: $0)
        }
        let now = Date()
        let departure = makeScheduledDeparture(
            tripID: "trip_fallback",
            routeID: testCase.routeID,
            tripHeadsign: "University District",
            route: route,
            date: now.addingTimeInterval(300)
        )

        let hosted = try hostSection(departures: [departure])
        #expect(hosted.rowsPerSection == [1])
        let actualLabel = try #require(hosted.cellAccessibilityLabels.first)
        #expect(actualLabel.hasPrefix("\(testCase.expectedDisplayName), "))
    }

    @Test func `Row renders custom route color and falls back to brand color when route is nil`() throws {
        let suiteName = "StopSavedTimetableSectionTests-color-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.set(false, forKey: UserDefaultsStore.stopUIReducedColorsKey)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let now = Date()
        let departureDate = now.addingTimeInterval(300)
        let redRoute = try makeRoute(id: "1_7", shortName: "7", colorHex: "CC0000", textColorHex: "FFFFFF")
        let withRoute = makeScheduledDeparture(
            tripID: "t_red",
            routeID: "1_7",
            tripHeadsign: "Rainier Beach",
            route: redRoute,
            date: departureDate
        )
        let withoutRoute = makeScheduledDeparture(
            tripID: "t_brand",
            routeID: "7",
            tripHeadsign: "Rainier Beach",
            route: nil,
            date: departureDate
        )

        let redRender = try HostedRender(
            List { StopSavedTimetableSection(departures: [withRoute]) }
                .defaultAppStorage(defaults),
            size: CGSize(width: 402, height: 220)
        )
        let brandRender = try HostedRender(
            List { StopSavedTimetableSection(departures: [withoutRoute]) }
                .defaultAppStorage(defaults),
            size: CGSize(width: 402, height: 220)
        )

        let redColor = UIColor(red: 0xCC / 255.0, green: 0, blue: 0, alpha: 1)
        #expect(try redRender.boundingBox(of: redColor) != nil)
        #expect(try brandRender.boundingBox(of: redColor) == nil)
    }

    // MARK: - Schedule Data Status & Countdown Formatting

    @Test func `Row renders a single upcoming scheduled departure`() throws {
        let now = Date()
        let departureDate = now.addingTimeInterval(15 * 60 + 20)
        let formatters = makeFormatters()

        let departure = makeScheduledDeparture(
            tripID: "t_15m",
            routeID: "1_49",
            tripHeadsign: "Broadway",
            route: try makeRoute(id: "1_49", shortName: "49"),
            date: departureDate
        )

        let hosted = try hostSection(departures: [departure], formatters: formatters)
        #expect(hosted.rowsPerSection == [1])
    }

    @Test func `Row renders when departure is zero minutes away`() throws {
        let now = Date()
        let departureDate = now.addingTimeInterval(15)
        let departure = makeScheduledDeparture(
            tripID: "t_now",
            routeID: "1_10",
            tripHeadsign: "Capitol Hill",
            route: try makeRoute(id: "1_10", shortName: "10"),
            date: departureDate
        )

        let hosted = try hostSection(departures: [departure])
        #expect(hosted.rowsPerSection == [1])
    }

    // MARK: - Accessibility Labels & Semantics

    @Test func `Row accessibility label combines route, headsign, future departure value, and schedule status`() throws {
        let now = Date()
        let departureDate = now.addingTimeInterval(10 * 60 + 20)
        let formatters = makeFormatters()
        let route = try makeRoute(id: "1_44", shortName: "44")
        let departure = makeScheduledDeparture(
            tripID: "t_a11y_future",
            routeID: "1_44",
            tripHeadsign: "Ballard",
            route: route,
            date: departureDate
        )

        let minutes = departure.minutes(from: now)
        let status = DepartureStatus(isRealTime: false, scheduleStatus: .unknown, deviationMinutes: 0)
        let expectedValue = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: departureDate,
            arrivalDepartureMinutes: minutes,
            arrivalDepartureStatus: .departing,
            temporalState: .future,
            scheduleStatus: .unknown
        )
        let expectedLabel = ["44", "Ballard", expectedValue, status.accessibilityStatusDescription]
            .joined(separator: ", ")

        let hosted = try hostSection(departures: [departure], formatters: formatters)
        let actualLabel = try #require(hosted.cellAccessibilityLabels.first)
        #expect(actualLabel == expectedLabel)
    }

    @Test func `Row accessibility label uses present temporal state when minutes is zero`() throws {
        let now = Date()
        let departureDate = now.addingTimeInterval(15)
        let formatters = makeFormatters()
        let departure = makeScheduledDeparture(
            tripID: "t_a11y_now",
            routeID: "1_8",
            tripHeadsign: "Seattle Center",
            route: nil,
            date: departureDate
        )

        let status = DepartureStatus(isRealTime: false, scheduleStatus: .unknown, deviationMinutes: 0)
        let expectedValue = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: departureDate,
            arrivalDepartureMinutes: 0,
            arrivalDepartureStatus: .departing,
            temporalState: .present,
            scheduleStatus: .unknown
        )
        let expectedLabel = ["1_8", "Seattle Center", expectedValue, status.accessibilityStatusDescription]
            .joined(separator: ", ")

        let hosted = try hostSection(departures: [departure], formatters: formatters)
        let actualLabel = try #require(hosted.cellAccessibilityLabels.first)
        #expect(actualLabel == expectedLabel)
    }

    // MARK: - Environment & UserDefaults Preferences

    @Test func `Row renders cleanly across reducedColors, compactMode, RTL, and accessibility text sizes`() throws {
        let now = Date()
        let route = try makeRoute(id: "1_40", shortName: "40", colorHex: "004488", textColorHex: "FFFFFF")
        let departure = makeScheduledDeparture(
            tripID: "t_env",
            routeID: "1_40",
            tripHeadsign: "Northgate Transit Center",
            route: route,
            date: now.addingTimeInterval(8 * 60)
        )

        let configs: [(Bool, Bool, LayoutDirection, DynamicTypeSize)] = [
            (false, false, .leftToRight, .large),
            (true, false, .leftToRight, .large),
            (false, true, .leftToRight, .large),
            (true, true, .rightToLeft, .accessibility3)
        ]

        for (reduced, compact, direction, typeSize) in configs {
            let hosted = try hostSection(
                departures: [departure],
                reducedColors: reduced,
                compactMode: compact,
                layoutDirection: direction,
                dynamicTypeSize: typeSize
            )
            #expect(hosted.rowsPerSection == [1])
        }
    }

    // MARK: - StopDeparturesSections Integration

    @Test func `StopDeparturesSections includes saved timetable section only when scheduledDepartures is non-empty`() throws {
        let now = Date()
        let emptyContent = makeStopPageContent(scheduledDepartures: [])
        let withoutTimetable = try hostDeparturesSections(emptyContent)

        let scheduled = [
            makeScheduledDeparture(
                tripID: "t_sec_1",
                routeID: "1_10",
                tripHeadsign: "Downtown",
                date: now.addingTimeInterval(600)
            ),
            makeScheduledDeparture(
                tripID: "t_sec_2",
                routeID: "1_10",
                tripHeadsign: "Downtown",
                date: now.addingTimeInterval(1200)
            )
        ]
        let populatedContent = makeStopPageContent(scheduledDepartures: scheduled)
        let withTimetable = try hostDeparturesSections(populatedContent)
        #expect(withTimetable.count == withoutTimetable.count + 1)
        #expect(withTimetable.last == 2)
    }

    @Test func `Section boundary keeps departures within 59 seconds past and drops 61 seconds past`() throws {
        let justUnderOneMinPast = makeScheduledDeparture(
            tripID: "t_59s_past",
            routeID: "1_10",
            tripHeadsign: "Still Boarding",
            date: referenceDate.addingTimeInterval(-59)
        )
        let justOverOneMinPast = makeScheduledDeparture(
            tripID: "t_61s_past",
            routeID: "1_10",
            tripHeadsign: "Already Gone",
            date: referenceDate.addingTimeInterval(-61)
        )
        #expect(justUnderOneMinPast.minutes(from: referenceDate) == 0)
        #expect(justOverOneMinPast.minutes(from: referenceDate) == -1)

        let now = Date()
        let safelyPresent = makeScheduledDeparture(
            tripID: "t_30s_past",
            routeID: "1_10",
            tripHeadsign: "Still Boarding",
            date: now.addingTimeInterval(-30)
        )
        let safelyPast = makeScheduledDeparture(
            tripID: "t_90s_past",
            routeID: "1_10",
            tripHeadsign: "Already Gone",
            date: now.addingTimeInterval(-90)
        )

        let hosted = try hostSection(departures: [safelyPresent, safelyPast])
        #expect(hosted.rowsPerSection == [1])
    }

    @Test func `Row formats different timezones consistently via obaFormatters environment`() throws {
        let now = Date()
        let departureDate = now.addingTimeInterval(25 * 60)
        let gmtFormatters = makeFormatters(timeZone: TimeZone(secondsFromGMT: 0)!)
        let pstFormatters = makeFormatters(timeZone: TimeZone(identifier: "America/Los_Angeles")!)

        let departure = makeScheduledDeparture(
            tripID: "t_tz",
            routeID: "1_550",
            tripHeadsign: "Bellevue",
            route: try makeRoute(id: "1_550", shortName: "550"),
            date: departureDate
        )

        let gmtHosted = try hostSection(departures: [departure], formatters: gmtFormatters)
        let pstHosted = try hostSection(departures: [departure], formatters: pstFormatters)

        let gmtLabel = try #require(gmtHosted.cellAccessibilityLabels.first)
        let pstLabel = try #require(pstHosted.cellAccessibilityLabels.first)

        #expect(gmtHosted.rowsPerSection == [1])
        #expect(pstHosted.rowsPerSection == [1])
        #expect(gmtLabel != pstLabel)
    }
}

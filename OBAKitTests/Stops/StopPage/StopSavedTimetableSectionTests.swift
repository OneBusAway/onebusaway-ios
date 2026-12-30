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

/// Tests for `StopSavedTimetableSection`: filtering out past departures, hosted
/// rendering, the route color with its brand color fallback, and
/// `StopDeparturesSections` integration when offline timetable data is displayed.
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

    private func makeFormatters() -> Formatters {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors()
        )
        formatters.timeFormatter.timeZone = .gmt
        return formatters
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
    }

    private struct HostedTimetable {
        var rowsPerSection: [Int] = []
    }

    private func hostSection(departures: [ScheduledDeparture]) throws -> HostedTimetable {
        let suiteName = "StopSavedTimetableSectionTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let rootView = List {
            StopSavedTimetableSection(departures: departures)
        }
        .environment(\.obaFormatters, makeFormatters())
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
            expandedGroupID: nil,
            highlightedDepartureID: nil,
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
            onToggleGroup: { _ in },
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

    @Test func `upcomingDepartures filters out past departures and keeps present and future departures`() {
        let pastTwoMin = makeScheduledDeparture(
            tripID: "past_2m",
            routeID: "1_10",
            tripHeadsign: "Past Trip",
            date: referenceDate.addingTimeInterval(-120)
        )
        let pastSixtyOneSec = makeScheduledDeparture(
            tripID: "past_61s",
            routeID: "1_11",
            tripHeadsign: "Just Missed",
            date: referenceDate.addingTimeInterval(-61)
        )
        let pastFiftyNineSec = makeScheduledDeparture(
            tripID: "past_59s",
            routeID: "1_12",
            tripHeadsign: "Just Departed",
            date: referenceDate.addingTimeInterval(-59)
        )
        let pastOneSec = makeScheduledDeparture(
            tripID: "past_1s",
            routeID: "1_15",
            tripHeadsign: "Departed 1s Ago",
            date: referenceDate.addingTimeInterval(-1)
        )
        let presentNow = makeScheduledDeparture(
            tripID: "present",
            routeID: "1_13",
            tripHeadsign: "Departing Now",
            date: referenceDate
        )
        let futureTenMin = makeScheduledDeparture(
            tripID: "future_10m",
            routeID: "1_14",
            tripHeadsign: "Future Trip",
            date: referenceDate.addingTimeInterval(600)
        )

        let filtered = StopSavedTimetableSection.upcomingDepartures(
            [pastTwoMin, pastSixtyOneSec, pastFiftyNineSec, pastOneSec, presentNow, futureTenMin],
            asOf: referenceDate
        )
        #expect(filtered.map(\.tripID) == ["present", "future_10m"])
    }

    @Test func `upcomingDepartures returns empty when all scheduled departures are in the past`() {
        let departures = [
            makeScheduledDeparture(tripID: "p1", tripHeadsign: "Old 1", date: referenceDate.addingTimeInterval(-300)),
            makeScheduledDeparture(tripID: "p2", tripHeadsign: "Old 2", date: referenceDate.addingTimeInterval(-120)),
            makeScheduledDeparture(tripID: "p3", tripHeadsign: "Old 3", date: referenceDate.addingTimeInterval(-65))
        ]

        let filtered = StopSavedTimetableSection.upcomingDepartures(departures, asOf: referenceDate)
        #expect(filtered.isEmpty)
    }

    @Test func `upcomingDepartures returns empty when departures array is empty`() {
        let filtered = StopSavedTimetableSection.upcomingDepartures([], asOf: referenceDate)
        #expect(filtered.isEmpty)
    }

    @Test func `upcomingDepartures preserves chronological order of upcoming departures`() {
        let first = makeScheduledDeparture(tripID: "t1", routeID: "1_1", tripHeadsign: "First Stop", date: referenceDate.addingTimeInterval(180))
        let second = makeScheduledDeparture(tripID: "t2", routeID: "1_2", tripHeadsign: "Second Stop", date: referenceDate.addingTimeInterval(420))
        let third = makeScheduledDeparture(tripID: "t3", routeID: "1_3", tripHeadsign: "Third Stop", date: referenceDate.addingTimeInterval(900))

        let filtered = StopSavedTimetableSection.upcomingDepartures([first, second, third], asOf: referenceDate)
        #expect(filtered.map(\.tripID) == ["t1", "t2", "t3"])
    }

    // MARK: - Hosted Rendering & Route Badge Color

    @Test func `Section renders inside a hosted List`() throws {
        let now = Date()
        let departure = makeScheduledDeparture(
            tripID: "t_smoke",
            routeID: "1_44",
            tripHeadsign: "Ballard",
            route: try makeRoute(id: "1_44", shortName: "44"),
            date: now.addingTimeInterval(300)
        )

        let hosted = try hostSection(departures: [departure])
        #expect(hosted.rowsPerSection == [1])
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
    }

    @Test func `routeName uses Route displayName when shortName is blank`() throws {
        let longNameRoute = try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "id": "95_73",
            "agencyId": "95",
            "shortName": "",
            "longName": "Seattle - Bainbridge Island",
            "type": 4
        ])
        let descriptionRoute = try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "id": "95_74",
            "agencyId": "95",
            "shortName": "",
            "description": "Waterfront Shuttle",
            "type": 3
        ])
        let now = Date()
        let longNameDep = makeScheduledDeparture(
            tripID: "t_ferry",
            routeID: "95_73",
            tripHeadsign: "Bainbridge",
            route: longNameRoute,
            date: now.addingTimeInterval(300)
        )
        let descriptionDep = makeScheduledDeparture(
            tripID: "t_desc",
            routeID: "95_74",
            tripHeadsign: "Waterfront",
            route: descriptionRoute,
            date: now.addingTimeInterval(600)
        )
        let unresolvedDep = makeScheduledDeparture(
            tripID: "t_unresolved",
            routeID: "95_75",
            tripHeadsign: "Downtown",
            route: nil,
            date: now.addingTimeInterval(900)
        )

        #expect(StopSavedTimetableSection.routeName(for: longNameDep) == "Seattle - Bainbridge Island")
        #expect(StopSavedTimetableSection.routeName(for: descriptionDep) == "Waterfront Shuttle")
        #expect(StopSavedTimetableSection.routeName(for: unresolvedDep) == "95_75")
        #expect(try hostSection(departures: [longNameDep]).rowsPerSection == [1])
    }
}

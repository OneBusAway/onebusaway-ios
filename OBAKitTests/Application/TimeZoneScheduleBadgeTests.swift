//
//  TimeZoneScheduleBadgeTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Pins #332: clock times follow the transit region's zone, and the badge
/// never uses `TimeZone.NameStyle.shortGeneric` — that was PR #1102's
/// failure mode (`Poland Time` / `United Kingdom Time` on every row).
@Suite(.serialized)
struct TimeZoneScheduleBadgeTests {

    /// 2024-01-15 20:00 UTC. Winter: PST, CET, IST. Not Date() — DST would
    /// make the expected abbreviation a function of the CI calendar.
    private let winterAfternoonUTC = Date(timeIntervalSince1970: 1_705_348_800)

    private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    private let warsaw = TimeZone(identifier: "Europe/Warsaw")!
    private let kolkata = TimeZone(identifier: "Asia/Kolkata")!
    private let taipei = TimeZone(identifier: "Asia/Taipei")!
    private let gmt = TimeZone(secondsFromGMT: 0)!

    /// What Los Angeles in winter may render as. `TimeZone.abbreviation(for:)`
    /// follows the host locale: `en_US` gives `PST`, but locales such as
    /// `en_IN` give `GMT-8`, which `scheduleBadge` keeps via its GMT fallback.
    /// Both are short; a long name like "Pacific Time" is the #1102 failure.
    private let pacificWinterBadges = ["PST", "GMT-8"]

    @Test func `Same offset produces no badge`() {
        #expect(losAngeles.scheduleBadge(at: winterAfternoonUTC, versus: losAngeles) == nil)
        #expect(gmt.scheduleBadge(at: winterAfternoonUTC, versus: TimeZone(identifier: "UTC")!) == nil)
    }

    @Test func `Puget Sound from Taipei shows a short Pacific badge`() throws {
        let badge = try #require(losAngeles.scheduleBadge(at: winterAfternoonUTC, versus: taipei))
        #expect(pacificWinterBadges.contains(badge))
        #expect(!badge.contains("Time"))
        #expect(!badge.contains("Pacific"))
    }

    /// The #1102 blocker: `.shortGeneric` + `en_US` yields "Poland Time"
    /// for Europe/Warsaw. A letter-only 2–5 char abbreviation (CET) or a
    /// GMT offset is acceptable; a long localized name is not.
    @Test func `Warsaw never renders as Poland Time`() throws {
        let badge = try #require(warsaw.scheduleBadge(at: winterAfternoonUTC, versus: taipei))
        // Foundation on this SDK reports `GMT+1` for Warsaw in winter, not `CET`.
        // Either is a short offset/abbr; "Poland Time" is the #1102 failure.
        #expect(badge == "CET" || badge == "GMT+1")
        #expect(!badge.localizedCaseInsensitiveContains("poland"))
        #expect(!badge.localizedCaseInsensitiveContains("time"))
    }

    @Test func `Half-hour offset falls back to a GMT label when abbreviation is not letters`() throws {
        let badge = try #require(kolkata.scheduleBadge(at: winterAfternoonUTC, versus: gmt))
        // IST is a valid 3-letter abbr; if Foundation ever stops issuing it,
        // the GMT fallback must still be a short offset, never a long name.
        #expect(badge == "IST" || badge == "GMT+5:30")
        #expect(!badge.localizedCaseInsensitiveContains("india"))
        #expect(!badge.contains("Time"))
    }

    @Test func `An even split picks the same identifier every time`() {
        let forward = TimeZone.preferredScheduleTimeZone(identifiers: [
            "America/New_York",
            "Europe/Warsaw"
        ])
        let reverse = TimeZone.preferredScheduleTimeZone(identifiers: [
            "Europe/Warsaw",
            "America/New_York"
        ])

        #expect(forward?.identifier == "America/New_York")
        #expect(forward?.identifier == reverse?.identifier)
    }

    @Test func `Preferred zone is the most common identifier`() {
        let tz = TimeZone.preferredScheduleTimeZone(identifiers: [
            "America/Los_Angeles",
            "America/Los_Angeles",
            "America/New_York"
        ])
        #expect(tz?.identifier == "America/Los_Angeles")
    }

    @Test func `Preferred zone skips invalid identifiers`() {
        let tz = TimeZone.preferredScheduleTimeZone(identifiers: [
            "",
            "Not/AZone",
            "Europe/Warsaw"
        ])
        #expect(tz?.identifier == "Europe/Warsaw")
    }

    @Test func `Preferred zone is nil when nothing resolves`() {
        #expect(TimeZone.preferredScheduleTimeZone(identifiers: []) == nil)
        #expect(TimeZone.preferredScheduleTimeZone(identifiers: ["", "bogus"]) == nil)
    }

    @Test func `Agency resolvedTimeZone parses IANA identifiers`() throws {
        let agency = try Fixtures.dictionaryToModel(type: Agency.self, dictionary: [
            "id": "1",
            "name": "King County Metro",
            "url": "https://kingcounty.gov/metro",
            "timezone": "America/Los_Angeles",
            "lang": "en",
            "phone": "206-553-3000",
            "privateService": false
        ])
        #expect(agency.resolvedTimeZone?.identifier == "America/Los_Angeles")
    }

    @Test func `Agency resolvedTimeZone is nil for garbage identifiers`() throws {
        let agency = try Fixtures.dictionaryToModel(type: Agency.self, dictionary: [
            "id": "x",
            "name": "X",
            "url": "https://example.com",
            "timezone": "",
            "lang": "en",
            "phone": "",
            "privateService": false
        ])
        #expect(agency.resolvedTimeZone == nil)
    }

    @Test func `Clock time omits badge when the device is already in the region zone`() {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors()
        )
        formatters.timeZone = losAngeles
        let clock = formatters.formattedClockTime(winterAfternoonUTC, deviceTimeZone: losAngeles)
        #expect(!clock.contains("("))
        #expect(clock == formatters.timeFormatter.string(from: winterAfternoonUTC))
    }

    @Test func `Clock time appends a parenthetical badge when the device zone differs`() {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors()
        )
        formatters.timeZone = losAngeles
        let clock = formatters.formattedClockTime(winterAfternoonUTC, deviceTimeZone: taipei)
        #expect(pacificWinterBadges.contains { clock.hasSuffix(" (\($0))") })
        // The clock itself is Pacific noon, not Taipei 04:00 the next morning.
        #expect(clock.contains("12:00"))
        #expect(!clock.localizedCaseInsensitiveContains("time"))
    }

    @Test func `Assigning timeZone updates the shared time formatter`() {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors()
        )
        formatters.timeZone = gmt
        let gmtText = formatters.timeFormatter.string(from: winterAfternoonUTC)
        formatters.timeZone = losAngeles
        let pacificText = formatters.timeFormatter.string(from: winterAfternoonUTC)
        #expect(gmtText != pacificText)
        #expect(pacificText.contains("12:00"))
    }

    @Test func `Assigning timeZone posts a redraw notification`() async {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors()
        )
        formatters.timeZone = gmt

        await confirmation("formattersTimeZoneDidChange") { posted in
            let token = NotificationCenter.default.addObserver(
                forName: .formattersTimeZoneDidChange,
                object: formatters,
                queue: nil
            ) { _ in posted() }
            defer { NotificationCenter.default.removeObserver(token) }

            formatters.timeZone = losAngeles
        }
    }

    /// Device Taipei + region LA must not shift an 08:00 agency timetable cell.
    /// Building the `Date` with the device calendar while formatting in LA is
    /// the #1308 bug; pinning synthesis to the formatters zone keeps 08:00.
    @Test func `Route timetable clock stays agency-local when device zone differs`() throws {
        let stopTime = try Fixtures.dictionaryToModel(type: ScheduleForRoute.RouteScheduleStopTime.self, dictionary: [
            "stopId": "1_100",
            "tripId": "1_t",
            "arrivalTime": 8 * 3600,
            "departureTime": 8 * 3600,
            "arrivalEnabled": true,
            "departureEnabled": true,
            "serviceId": "1_s",
            "stopHeadsign": ""
        ])

        // Winter weekday so LA is PST. Date itself is an arbitrary instant on
        // that civil day; only the calendar zone for start-of-day matters.
        let scheduleDate = winterAfternoonUTC

        var deviceCalendar = Calendar(identifier: .gregorian)
        deviceCalendar.timeZone = taipei
        let buggyDate = deviceCalendar.startOfDay(for: scheduleDate)
            .addingTimeInterval(TimeInterval(8 * 3600))

        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors()
        )
        formatters.timeZone = losAngeles

        let buggyClock = formatters.timeFormatter.string(from: buggyDate)
        let fixedDate = stopTime.departureDate(for: scheduleDate, timeZone: losAngeles)
        let fixedClock = formatters.formattedClockTime(fixedDate, deviceTimeZone: taipei)

        #expect(fixedClock.hasPrefix("8:00") || fixedClock.hasPrefix("08:00"))
        #expect(pacificWinterBadges.contains { fixedClock.hasSuffix(" (\($0))") })
        // Proves the device-calendar path really diverges — this test fails if
        // someone reverts synthesis to Calendar.current while OBATestCase has
        // pinned GMT and both zones accidentally cancel out.
        #expect(buggyClock != formatters.timeFormatter.string(from: fixedDate))
    }
}

/// Pins Aaron's #1308 follow-up: a failed / empty agencies-with-coverage
/// lookup must reset `formatters.timeZone` to `.autoupdatingCurrent`, not leave
/// the previous region's zone stuck (and mis-badged) for the session.
@Suite(.serialized)
final class FormattersTimeZoneRefreshTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test @MainActor
    func `Opt-in refresh resets previous region zone when agencies do not resolve`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)

        // Empty list → preferredScheduleTimeZone returns nil (no resolvable IANA).
        let emptyCoverage = Data("""
        {"code":200,"currentTime":1,"data":{"limitExceeded":false,"list":[],"references":{"agencies":[],"routes":[],"situations":[],"stops":[],"trips":[]}},"text":"OK","version":2}
        """.utf8)
        let host = Fixtures.pugetSoundRegion.OBABaseURL.absoluteString
        dataLoader.mock(
            URLString: "\(host)api/where/agencies-with-coverage.json",
            with: emptyCoverage
        )

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )
        let app = Application(config: config)

        let previousRegion = try #require(TimeZone(identifier: "America/Los_Angeles"))
        app.formatters.timeZone = previousRegion
        #expect(app.formatters.timeZone.identifier == previousRegion.identifier)

        app.setShowRegionTimeZone(true)

        // Reset must happen up front — not only on successful resolution —
        // otherwise a nil/failed lookup leaves the previous zone stuck.
        // `.autoupdatingCurrent` (not `.current`) so a mid-session device zone
        // change cannot leave stale clocks when the feature is off / unresolved.
        #expect(app.formatters.timeZone == .autoupdatingCurrent)

        // Let the unstructured Task settle; empty coverage must not re-stick LA.
        try await Task.sleep(nanoseconds: 250_000_000)
        #expect(app.formatters.timeZone == .autoupdatingCurrent)
    }

    @Test @MainActor
    func `A late reply from an edited region's previous server cannot reset the clock`() async throws {
        let oldURL = try #require(URL(string: "https://old.example.com/"))
        let newURL = try #require(URL(string: "https://new.example.com/"))
        let fixture = Fixtures.loadData(file: "agencies_with_coverage.json")
        let newFixture = String(decoding: fixture, as: UTF8.self)
            .replacingOccurrences(of: "America/Los_Angeles", with: "America/New_York")
        let inner = MockDataLoader(testName: name)
        stubRegions(dataLoader: inner)
        inner.mock(URLString: "\(oldURL.absoluteString)api/where/agencies-with-coverage.json", with: fixture)
        inner.mock(URLString: "\(newURL.absoluteString)api/where/agencies-with-coverage.json", with: Data(newFixture.utf8))
        inner.mock(data: Data(), statusCode: 404) { _ in true }
        let loader = GatedDataLoader(inner, gating: { request in
            request.url?.host == oldURL.host && request.url?.path.contains("agencies-with-coverage") == true
        }, holdsAfterResponse: true)
        defer { loader.releaseRequest() }

        let bounds = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.61, longitude: -122.33),
            latitudinalMeters: 1_000, longitudinalMeters: 1_000
        )
        let old = Region(name: "Custom", OBABaseURL: oldURL, coordinateRegion: bounds, contactEmail: "test@example.com")
        let edited = Region(name: old.name, OBABaseURL: newURL, coordinateRegion: bounds,
                            contactEmail: "test@example.com", regionIdentifier: old.regionIdentifier)
        let config = makeAppConfig(
            userDefaults: userDefaults,
            queue: queue,
            locationService: LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock()),
            bundledRegionsFilePath: bundledRegionsPath,
            dataLoader: loader,
            stopCacheDatabase: makeStopCacheDatabase(),
            regionsFileStorage: MockRegionsFileStorage()
        )
        let app = Application(config: config)
        try app.regionsService.saveCustomRegion(old)
        app.regionsService.currentRegion = old
        app.setShowRegionTimeZone(true)
        let pending = try #require(app.regionTimeZoneTask)
        await loader.waitForRequest()

        try app.regionsService.saveCustomRegion(edited)
        let latest = try #require(app.regionTimeZoneTask)
        await latest.value
        #expect(app.formatters.timeZone.identifier == "America/New_York")

        loader.releaseRequest()
        await pending.value
        #expect(app.formatters.timeZone.identifier == "America/New_York")
    }
}

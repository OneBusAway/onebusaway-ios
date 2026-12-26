//
//  AgencyTimeZoneProviderTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class AgencyTimeZoneProviderTests: OBATestCase {

    // `nonisolated`: recorded from `MockDataLoaderMatcher` closures, which run
    // wherever the request is issued (not necessarily the main actor). The
    // test target defaults to main-actor isolation, which would be wrong here
    // — see the same rationale on `MockDataLoader` itself.
    private nonisolated final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var paths = [String]()

        func record(_ path: String) {
            lock.lock(); defer { lock.unlock() }
            paths.append(path)
        }

        var all: [String] {
            lock.lock(); defer { lock.unlock() }
            return paths
        }
    }

    /// Mocks agencies-with-coverage with the fixture (every reference agency
    /// carries America/Los_Angeles) and records each request served.
    private func agenciesLog(dataLoader: MockDataLoader, log: RequestLog) {
        dataLoader.mock(data: Fixtures.loadData(file: "agencies_with_coverage.json")) { request in
            guard let path = request.url?.path, path.contains("agencies-with-coverage") else { return false }
            log.record(path)
            return true
        }
    }

    /// A data loader that records every schedule-for-stop fetch it serves.
    private func scheduleFetchLog(dataLoader: MockDataLoader, body: Data) -> RequestLog {
        let log = RequestLog()
        dataLoader.mock(data: body) { request in
            guard let path = request.url?.path, path.contains("/api/where/schedule-for-stop") else { return false }
            log.record(path)
            return true
        }
        return log
    }

    /// Fixed "now" and saved instants, independent of when the tests run.
    /// 01:00 Los Angeles on 1 July 2026 is 08:00 GMT the same day, while
    /// "now" is 02:00 GMT on 2 July — so the saved timetable is yesterday
    /// in the device (GMT) day but today in the Los Angeles day.
    private var fixedSavedAt: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 1, minute: 0, second: 0))!
    }

    private var fixedNow: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: 2026, month: 7, day: 2, hour: 2, minute: 0, second: 0))!
    }

    @Test func `Resolves the agency zone and fetches once per region`() async {
        let dataLoader = MockDataLoader(testName: name)
        let log = RequestLog()
        agenciesLog(dataLoader: dataLoader, log: log)
        let service = buildRESTService(dataLoader: dataLoader)
        let provider = AgencyTimeZoneProvider()

        let first = await provider.zone(for: service)
        let second = await provider.zone(for: service)

        #expect(first?.identifier == "America/Los_Angeles")
        #expect(second == first)
        #expect(log.all.count == 1)
    }

    @Test func `A custom region keeps its identifier but resolves the edited server's zone`() async throws {
        let originalLoader = MockDataLoader(testName: name)
        let log = RequestLog()
        agenciesLog(dataLoader: originalLoader, log: log)
        let original = buildRESTService(dataLoader: originalLoader)

        let editedURL = try #require(URL(string: "https://edited.example.com/"))
        let config = APIServiceConfiguration(
            baseURL: editedURL, apiKey: apiKey, uuid: uuid, appVersion: appVersion,
            regionIdentifier: original.regionIdentifier
        )
        let editedLoader = MockDataLoader(testName: name)
        let fixture = String(decoding: Fixtures.loadData(file: "agencies_with_coverage.json"), as: UTF8.self)
        let editedFixture = fixture.replacingOccurrences(of: "America/Los_Angeles", with: "America/New_York")
        editedLoader.mock(data: Data(editedFixture.utf8)) { request in
            guard request.url?.path.contains("agencies-with-coverage") == true else { return false }
            log.record("edited")
            return true
        }
        let edited = RESTAPIService(config, dataLoader: editedLoader, retryPolicy: .disabled)
        let provider = AgencyTimeZoneProvider()

        let first = await provider.zone(for: original)
        #expect(first?.identifier == "America/Los_Angeles")
        #expect(provider.cachedZone(for: edited) == nil)

        let second = await provider.zone(for: edited)
        #expect(second?.identifier == "America/New_York")
        #expect(provider.cachedZone(for: edited) == second)
        #expect(log.all.filter { $0 == "edited" }.count == 1)
    }

    @Test func `Failed lookup yields no zone and is retried`() async {
        let dataLoader = MockDataLoader(testName: name)
        let log = RequestLog()
        dataLoader.mock(data: Data("{}".utf8), statusCode: 500) { request in
            guard let path = request.url?.path, path.contains("agencies-with-coverage") else { return false }
            log.record(path)
            return true
        }
        let service = buildRESTService(dataLoader: dataLoader)
        let provider = AgencyTimeZoneProvider()

        // A failed lookup yields no zone — the loader's configured zone is
        // the fallback, not the device zone — and the failure is not
        // cached, so a second call retries the lookup.
        let first = await provider.zone(for: service)
        let second = await provider.zone(for: service)

        #expect(first == nil)
        #expect(second == nil)
        #expect(log.all.count == 2)
    }

    @Test func `Save-today check uses the lazily resolved agency zone`() async throws {
        // Saved at 01:00 Los Angeles, "now" 19:00 Los Angeles the same day
        // (02:00 GMT the next day). With the resolved agency zone the
        // timetable is today's and must not refetch; with the device zone
        // it would look stale. Both instants are fixed, so this doesn't
        // depend on when the test runs.
        let savedAt = fixedSavedAt
        let now = fixedNow

        let directory = FileManager.default.temporaryDirectory.appending(path: "AgencyTimeZoneProviderTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedArrivalsStore(directory: directory)
        let body = Fixtures.loadData(file: "schedule-for-stop_1_75403-route-72.json")
        store.save(body, kind: .schedule, stopID: "1_75403", regionID: pugetSoundRegionIdentifier, savedAt: savedAt)

        let dataLoader = MockDataLoader(testName: name)
        let agencies = RequestLog()
        agenciesLog(dataLoader: dataLoader, log: agencies)
        let schedules = scheduleFetchLog(dataLoader: dataLoader, body: body)

        let provider = AgencyTimeZoneProvider()
        await BookmarkArrivalsLoader(savedArrivals: store, agencyTimeZoneProvider: provider, now: { now })
            .saveTodaysScheduleIfNeeded(stopID: "1_75403", using: buildRESTService(dataLoader: dataLoader))

        #expect(agencies.all.count == 1)
        #expect(schedules.all.isEmpty)
    }

    @Test func `Save-today check without a provider still uses the device zone`() async throws {
        // Same fixed instants as above: yesterday in the GMT day, so without
        // a provider the timetable looks stale and is refetched — the
        // previous behaviour. The zone is passed explicitly as GMT: the
        // loader's default is the system zone, which would make this test
        // pass or fail depending on the machine's time zone. Both instants
        // are fixed, so this doesn't depend on when the test runs.
        let savedAt = fixedSavedAt
        let now = fixedNow

        let directory = FileManager.default.temporaryDirectory.appending(path: "AgencyTimeZoneProviderTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedArrivalsStore(directory: directory)
        let body = Fixtures.loadData(file: "schedule-for-stop_1_75403-route-72.json")
        store.save(body, kind: .schedule, stopID: "1_75403", regionID: pugetSoundRegionIdentifier, savedAt: savedAt)

        let dataLoader = MockDataLoader(testName: name)
        let schedules = scheduleFetchLog(dataLoader: dataLoader, body: body)

        await BookmarkArrivalsLoader(savedArrivals: store, timeZone: TimeZone(secondsFromGMT: 0)!, now: { now })
            .saveTodaysScheduleIfNeeded(stopID: "1_75403", using: buildRESTService(dataLoader: dataLoader))

        #expect(schedules.all.count == 1)
    }

    @Test func `Failed agency lookup falls back to the loader's configured zone`() async throws {
        // The provider's lookup fails, so it yields no zone; the day check
        // must then use the loader's configured `timeZone` (Los Angeles),
        // not the device zone — so the timetable saved at 01:00 LA is
        // today's and must not refetch. The agencies request must still
        // fire once: the fallback is the loader's, not a skipped lookup.
        let savedAt = fixedSavedAt
        let now = fixedNow

        let directory = FileManager.default.temporaryDirectory.appending(path: "AgencyTimeZoneProviderTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedArrivalsStore(directory: directory)
        let body = Fixtures.loadData(file: "schedule-for-stop_1_75403-route-72.json")
        store.save(body, kind: .schedule, stopID: "1_75403", regionID: pugetSoundRegionIdentifier, savedAt: savedAt)

        let dataLoader = MockDataLoader(testName: name)
        let agencies = RequestLog()
        dataLoader.mock(data: Data("{}".utf8), statusCode: 500) { request in
            guard let path = request.url?.path, path.contains("agencies-with-coverage") else { return false }
            agencies.record(path)
            return true
        }
        let schedules = scheduleFetchLog(dataLoader: dataLoader, body: body)

        let provider = AgencyTimeZoneProvider()
        await BookmarkArrivalsLoader(
            savedArrivals: store,
            timeZone: TimeZone(identifier: "America/Los_Angeles")!,
            agencyTimeZoneProvider: provider,
            now: { now }
        ).saveTodaysScheduleIfNeeded(stopID: "1_75403", using: buildRESTService(dataLoader: dataLoader))

        #expect(agencies.all.count == 1)
        #expect(schedules.all.isEmpty)
    }
}

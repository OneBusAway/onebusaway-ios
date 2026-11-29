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

    /// The start of the agency day containing now, in America/Los_Angeles.
    private var laMidnight: Date {
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar.startOfDay(for: Date())
    }

    @Test func `Resolves the agency zone and fetches once per region`() async {
        let dataLoader = MockDataLoader(testName: name)
        let log = RequestLog()
        agenciesLog(dataLoader: dataLoader, log: log)
        let service = buildRESTService(dataLoader: dataLoader)
        let provider = AgencyTimeZoneProvider()

        let first = await provider.zone(for: service)
        let second = await provider.zone(for: service)

        #expect(first.identifier == "America/Los_Angeles")
        #expect(second == first)
        #expect(log.all.count == 1)
    }

    @Test func `Failed lookup falls back to the device zone`() async {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Data("{}".utf8), statusCode: 500) { request in
            request.url?.path.contains("agencies-with-coverage") ?? false
        }
        let service = buildRESTService(dataLoader: dataLoader)
        let provider = AgencyTimeZoneProvider()

        let zone = await provider.zone(for: service)

        #expect(zone == .autoupdatingCurrent)
    }

    @Test func `Save-today check uses the lazily resolved agency zone`() async throws {
        // Saved at 01:00 Los Angeles today — yesterday in the device (GMT)
        // day. With the resolved agency zone the timetable is today's and
        // must not refetch; with the device zone it would look stale.
        let savedAt = laMidnight.addingTimeInterval(3600)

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
        await BookmarkArrivalsLoader(savedArrivals: store, agencyTimeZoneProvider: provider)
            .saveTodaysScheduleIfNeeded(stopID: "1_75403", using: buildRESTService(dataLoader: dataLoader))

        #expect(agencies.all.count == 1)
        #expect(schedules.all.isEmpty)
    }

    @Test func `Save-today check without a provider still uses the device zone`() async throws {
        // Same saved instant as above: yesterday in the device (GMT) day, so
        // without a provider the timetable looks stale and is refetched —
        // the previous behaviour.
        let savedAt = laMidnight.addingTimeInterval(3600)

        let directory = FileManager.default.temporaryDirectory.appending(path: "AgencyTimeZoneProviderTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedArrivalsStore(directory: directory)
        let body = Fixtures.loadData(file: "schedule-for-stop_1_75403-route-72.json")
        store.save(body, kind: .schedule, stopID: "1_75403", regionID: pugetSoundRegionIdentifier, savedAt: savedAt)

        let dataLoader = MockDataLoader(testName: name)
        let schedules = scheduleFetchLog(dataLoader: dataLoader, body: body)

        await BookmarkArrivalsLoader(savedArrivals: store)
            .saveTodaysScheduleIfNeeded(stopID: "1_75403", using: buildRESTService(dataLoader: dataLoader))

        #expect(schedules.all.count == 1)
    }
}

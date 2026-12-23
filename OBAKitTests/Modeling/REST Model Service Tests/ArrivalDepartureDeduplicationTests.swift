//
//  ArrivalDepartureDeduplicationTests.swift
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

// swiftlint:disable force_cast

/// Tests for `[ArrivalDeparture].filteringTerminalDuplicates()`.
///
/// Validates the deduplication logic that removes visually identical
/// arrival/departure rows caused by terminal stops returning both an arrival
/// and a departure entry for the same trip at the same stop.
@Suite(.serialized)
final class ArrivalDepartureDeduplicationTests: OBATestCase {

    // MARK: - Fixture Setup

    private let galerStopID = "1_11370"
    private let campusParkwayStopID = "1_10914"

    private func makeUrlString(stopID: StopID) -> String {
        "https://www.example.com/api/where/arrivals-and-departures-for-stop/\(stopID).json"
    }

    override init() async throws {
        try await super.init()

        let dataLoader = (restService.dataLoader as! MockDataLoader)

        dataLoader.mock(
            URLString: makeUrlString(stopID: galerStopID),
            with: Fixtures.loadData(file: "arrivals_and_departures_for_stop_15th-galer.json")
        )

        dataLoader.mock(
            URLString: makeUrlString(stopID: campusParkwayStopID),
            with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        )
    }

    // MARK: - Basic Behavior

    /// An empty array returns an empty array without crashing.
    @Test func `Filtering terminal duplicates handles empty array`() {
        let empty: [ArrivalDeparture] = []
        let filtered = empty.filteringTerminalDuplicates()
        #expect(filtered.isEmpty)
    }

    /// A single-element array passes through unchanged.
    @Test func `Filtering terminal duplicates handles single element`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(
            id: campusParkwayStopID, minutesBefore: 5, minutesAfter: 30
        ).entry

        #expect(arrivals.arrivalsAndDepartures.count == 1)

        let filtered = arrivals.arrivalsAndDepartures.filteringTerminalDuplicates()
        #expect(filtered.count == 1)
        #expect(filtered[0].tripID == arrivals.arrivalsAndDepartures[0].tripID)
        #expect(filtered[0].stopID == arrivals.arrivalsAndDepartures[0].stopID)
    }

    // MARK: - No False Positives

    /// The Galer fixture has entries that share a vehicleID but have different tripIDs.
    /// These are different trips on the same vehicle block — NOT terminal duplicates.
    /// The filter must preserve all of them.
    @Test func `Filtering terminal duplicates preserves different trips on same vehicle`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(
            id: galerStopID, minutesBefore: 5, minutesAfter: 30
        ).entry

        let arrDeps = arrivals.arrivalsAndDepartures
        #expect(arrDeps.count == 5)

        // Pre-condition: entries [0] and [1] share a vehicleID but have different tripIDs.
        // They are different trips on the same block, not terminal duplicates.
        #expect(arrDeps[0].vehicleID == "1_4361")
        #expect(arrDeps[1].vehicleID == "1_4361")
        #expect(arrDeps[0].tripID != arrDeps[1].tripID)

        let filtered = arrDeps.filteringTerminalDuplicates()

        // All 5 entries should be preserved because they all have unique (tripID, stopID, routeID).
        #expect(filtered.count == arrDeps.count)
    }

    /// A fixture with no terminal duplicates should pass through completely unchanged.
    @Test func `Filtering terminal duplicates no false positives on clean data`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(
            id: campusParkwayStopID, minutesBefore: 5, minutesAfter: 30
        ).entry

        let arrDeps = arrivals.arrivalsAndDepartures
        #expect(arrDeps.count == 1)

        let filtered = arrDeps.filteringTerminalDuplicates()
        #expect(filtered.count == 1)
        #expect(filtered[0].id == arrDeps[0].id)
    }

    // MARK: - Duplicate Detection (Synthetic)

    /// When two entries share the exact same (tripID, stopID, routeID),
    /// only one should survive. This simulates the terminal duplicate scenario
    /// by appending the same ArrivalDeparture entry to the array.
    @Test func `Filtering terminal duplicates removes duplicate visits`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(
            id: campusParkwayStopID, minutesBefore: 5, minutesAfter: 30
        ).entry

        let arrDeps = arrivals.arrivalsAndDepartures
        #expect(arrDeps.count == 1)

        // Simulate a terminal duplicate: same object appended twice.
        var duplicated = arrDeps
        duplicated.append(arrDeps[0])
        #expect(duplicated.count == 2)

        let filtered = duplicated.filteringTerminalDuplicates()

        // The duplicate should be merged, leaving only one entry.
        #expect(filtered.count == 1)
        #expect(filtered[0].tripID == arrDeps[0].tripID)
    }

    /// When multiple distinct entries exist alongside a duplicate pair,
    /// only the duplicate pair is merged. All other entries are preserved.
    @Test func `Filtering terminal duplicates merges only duplicates among distinct entries`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(
            id: galerStopID, minutesBefore: 5, minutesAfter: 30
        ).entry

        let arrDeps = arrivals.arrivalsAndDepartures
        #expect(arrDeps.count == 5)

        // Append a duplicate of entry [0] to create exactly one duplicate pair.
        var withDuplicate = arrDeps
        withDuplicate.append(arrDeps[0])
        #expect(withDuplicate.count == 6)

        let filtered = withDuplicate.filteringTerminalDuplicates()

        // Only the appended duplicate should be removed; original 5 entries preserved.
        #expect(filtered.count == 5)
    }

    // MARK: - Ordering

    /// The relative order of entries is preserved after filtering.
    @Test func `Filtering terminal duplicates preserves original order`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(
            id: galerStopID, minutesBefore: 5, minutesAfter: 30
        ).entry

        let arrDeps = arrivals.arrivalsAndDepartures
        let filtered = arrDeps.filteringTerminalDuplicates()

        let filteredIDs = filtered.map { $0.id }
        var lastInputIndex = -1
        for filteredID in filteredIDs {
            guard let inputIndex = arrDeps.firstIndex(where: { $0.id == filteredID }) else {
                Issue.record("Filtered entry with id \(filteredID) not found in original array")
                continue
            }
            #expect(inputIndex > lastInputIndex, "Original ordering must be preserved")
            lastInputIndex = inputIndex
        }
    }

    // MARK: - Idempotency

    /// Applying the filter twice produces the same result as applying it once.
    @Test func `Filtering terminal duplicates is idempotent`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(
            id: galerStopID, minutesBefore: 5, minutesAfter: 30
        ).entry

        let once = arrivals.arrivalsAndDepartures.filteringTerminalDuplicates()
        let twice = once.filteringTerminalDuplicates()

        #expect(twice.count == once.count)
        for (a, b) in zip(once, twice) {
            #expect(a.id == b.id)
        }
    }

    // MARK: - Identical Duplicate Merging

    /// When two identical entries exist for the same visit, they merge to one.
    /// The real-time vs scheduled preference path isn't exercised here because
    /// ArrivalDeparture properties are immutable — testing that would require
    /// a fixture with both predicted and non-predicted entries for the same trip.
    @Test func `Filtering terminal duplicates merges identical duplicates`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(
            id: campusParkwayStopID, minutesBefore: 5, minutesAfter: 30
        ).entry

        let arrDeps = arrivals.arrivalsAndDepartures
        guard let entry = arrDeps.first else {
            Issue.record("Fixture must contain at least one ArrivalDeparture")
            return
        }

        // This entry has predicted == true.
        #expect(entry.predicted)

        // Create a pair with the same identity. Both are the same object
        // (both predicted), so the first-in should win.
        let pair = [entry, entry]
        let filtered = pair.filteringTerminalDuplicates()

        #expect(filtered.count == 1)
        #expect(filtered[0].predicted)
        #expect(filtered[0].tripID == entry.tripID)
    }

    // MARK: - Loop Routes

    /// A loop trip visiting the same stop twice produces two entries with the
    /// same (tripID, stopID, routeID) at different stop sequences. Both are
    /// real, distinct visits and must survive the filter.
    @Test func `Filtering terminal duplicates preserves loop-route double visits`() throws {
        let firstVisit = try Fixtures.arrivalDeparture(predictedArrival: 1_700_000_600, stopSequence: 5, serviceDate: 1_700_000_000)
        let secondVisit = try Fixtures.arrivalDeparture(scheduledArrival: 1_700_002_400, predictedArrival: 1_700_003_000, stopSequence: 20, serviceDate: 1_700_000_000)

        let filtered = [firstVisit, secondVisit].filteringTerminalDuplicates()

        #expect(filtered.count == 2)
        #expect(filtered.map(\.stopSequence) == [5, 20])
    }

    /// The terminal arrival/departure pair the filter exists for — an arriving
    /// entry plus the departing entry (stopSequence == 0) — still merges into
    /// the single departing row.
    @Test func `Filtering terminal duplicates still merges terminal arrival and departure pair`() throws {
        let arriving = try Fixtures.arrivalDeparture(predictedArrival: 1_700_000_600, stopSequence: 12)
        let departing = try Fixtures.arrivalDeparture(predictedDeparture: 1_700_000_900, stopSequence: 0)

        let filtered = [arriving, departing].filteringTerminalDuplicates()

        #expect(filtered.count == 1)
        #expect(filtered.first?.arrivalDepartureStatus == .departing)
    }

    /// Duplicate reports at the same stop sequence still merge, and the
    /// predicted report wins over the scheduled-only one.
    @Test func `Filtering terminal duplicates merges same-sequence duplicates preferring predicted`() throws {
        let scheduled = try Fixtures.arrivalDeparture(predicted: false, stopSequence: 7)
        let predicted = try Fixtures.arrivalDeparture(predictedArrival: 1_700_000_600, stopSequence: 7)

        let filtered = [scheduled, predicted].filteringTerminalDuplicates()

        #expect(filtered.count == 1)
        #expect(filtered.first?.predicted == true)
    }

    /// With a sequence-0 terminal entry merged into an earlier slot, a later
    /// predicted report for a nonzero-sequence visit must still replace that
    /// visit's scheduled row. Matching targets the slot with the exact
    /// non-zero sequence, not the first slot waiting for a terminal partner.
    @Test func `Filtering terminal duplicates prefers exact sequence over terminal fallback`() throws {
        let scheduledFirstVisit = try Fixtures.arrivalDeparture(predicted: false, stopSequence: 5)
        let scheduledSecondVisit = try Fixtures.arrivalDeparture(predicted: false, scheduledArrival: 1_700_002_400, stopSequence: 20, serviceDate: 1_700_000_000)
        let predictedDeparture = try Fixtures.arrivalDeparture(predictedDeparture: 1_700_000_900, stopSequence: 0)
        let predictedSecondVisit = try Fixtures.arrivalDeparture(predictedArrival: 1_700_003_000, stopSequence: 20, serviceDate: 1_700_000_000)

        let filtered = [scheduledFirstVisit, scheduledSecondVisit, predictedDeparture, predictedSecondVisit].filteringTerminalDuplicates()

        #expect(filtered.count == 2)
        #expect(filtered.last?.stopSequence == 20)
        #expect(filtered.last?.predicted == true)
    }

    /// A slot that merged a terminal departure keeps the sequence it started
    /// with. A later loop visit at another sequence is a separate visit and
    /// must survive, instead of matching the terminal row that replaced the
    /// slot's display.
    @Test func `Filtering terminal duplicates does not absorb a later sequence after a terminal merge`() throws {
        let firstVisit = try Fixtures.arrivalDeparture(predictedArrival: 1_700_000_600, stopSequence: 5)
        let terminalDeparture = try Fixtures.arrivalDeparture(predictedDeparture: 1_700_000_900, stopSequence: 0)
        let secondVisit = try Fixtures.arrivalDeparture(predictedArrival: 1_700_003_000, stopSequence: 20)

        let filtered = [firstVisit, terminalDeparture, secondVisit].filteringTerminalDuplicates()

        #expect(filtered.count == 2)
        #expect(filtered.map(\.stopSequence) == [0, 20])
    }

    /// The same holds when the terminal departure comes first: the slot
    /// absorbs one non-zero partner, then stops matching other sequences.
    @Test func `Filtering terminal duplicates absorbs one partner after a terminal-first slot`() throws {
        let terminalDeparture = try Fixtures.arrivalDeparture(predictedDeparture: 1_700_000_900, stopSequence: 0)
        let firstVisit = try Fixtures.arrivalDeparture(predictedArrival: 1_700_000_600, stopSequence: 5)
        let secondVisit = try Fixtures.arrivalDeparture(predictedArrival: 1_700_003_000, stopSequence: 20)

        let filtered = [terminalDeparture, firstVisit, secondVisit].filteringTerminalDuplicates()

        #expect(filtered.count == 2)
        #expect(filtered.map(\.stopSequence) == [0, 20])
    }

    /// Later reports for a terminal visit still merge into the slot after it
    /// paired with a non-zero arrival, so an updated departure can replace a
    /// scheduled-only row.
    @Test func `Filtering terminal duplicates merges later terminal reports into a paired slot`() throws {
        let arriving = try Fixtures.arrivalDeparture(predictedArrival: 1_700_000_600, stopSequence: 5)
        let scheduledDeparture = try Fixtures.arrivalDeparture(predicted: false, scheduledDeparture: 1_700_000_900, stopSequence: 0)
        let predictedDeparture = try Fixtures.arrivalDeparture(predictedDeparture: 1_700_000_900, stopSequence: 0)

        let filtered = [arriving, scheduledDeparture, predictedDeparture].filteringTerminalDuplicates()

        #expect(filtered.count == 1)
        #expect(filtered.first?.arrivalDepartureStatus == .departing)
        #expect(filtered.first?.predicted == true)
    }

    /// When a terminal departure arrives after several non-zero visits, it
    /// pairs with the first slot still waiting for one. This documents the
    /// current choice: no visit is lost, but the departure can attach to an
    /// earlier loop pass rather than the final one.
    @Test func `Filtering terminal duplicates pairs a late terminal departure with the first waiting visit`() throws {
        let firstVisit = try Fixtures.arrivalDeparture(predictedArrival: 1_700_000_600, stopSequence: 5)
        let secondVisit = try Fixtures.arrivalDeparture(predictedArrival: 1_700_003_000, stopSequence: 20)
        let terminalDeparture = try Fixtures.arrivalDeparture(predictedDeparture: 1_700_005_000, stopSequence: 0)

        let filtered = [firstVisit, secondVisit, terminalDeparture].filteringTerminalDuplicates()

        #expect(filtered.count == 2)
        #expect(filtered.map(\.stopSequence) == [0, 20])
        #expect(filtered[0].predictedDeparture == Date(timeIntervalSinceReferenceDate: 1_700_005_000))
    }

    @Test func `Filtering terminal duplicates preserves separate service dates for the same trip and sequence`() throws {
        let day1ServiceDate = 1_700_000_000
        let day2ServiceDate = day1ServiceDate + 86_400

        let delayedPreviousRun = try Fixtures.arrivalDeparture(
            predicted: true,
            scheduledArrival: day1ServiceDate,
            predictedArrival: day2ServiceDate + 120,
            scheduledDeparture: day1ServiceDate,
            predictedDeparture: day2ServiceDate + 120,
            stopSequence: 5,
            stopID: "stop_1",
            routeID: "route_1",
            tripID: "trip_1"
        )
        let currentRun = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: day2ServiceDate,
            scheduledDeparture: day2ServiceDate,
            stopSequence: 5,
            stopID: "stop_1",
            routeID: "route_1",
            tripID: "trip_1"
        )

        let filtered = [delayedPreviousRun, currentRun].filteringTerminalDuplicates()

        #expect(filtered.count == 2)
        #expect(filtered.map(\.serviceDate) == [
            Date(timeIntervalSinceReferenceDate: TimeInterval(day1ServiceDate)),
            Date(timeIntervalSinceReferenceDate: TimeInterval(day2ServiceDate))
        ])
    }

    @Test func `Filtering terminal duplicates merges same-date terminal reports across separate service dates`() throws {
        let day1ServiceDate = 1_700_000_000
        let day2ServiceDate = day1ServiceDate + 86_400

        let day1Arrival = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: day1ServiceDate,
            scheduledDeparture: day1ServiceDate,
            stopSequence: 5,
            stopID: "stop_1",
            routeID: "route_1",
            tripID: "trip_1"
        )
        let day1TerminalDeparture = try Fixtures.arrivalDeparture(
            predicted: true,
            scheduledArrival: day1ServiceDate,
            scheduledDeparture: day1ServiceDate,
            predictedDeparture: day1ServiceDate + 300,
            stopSequence: 0,
            stopID: "stop_1",
            routeID: "route_1",
            tripID: "trip_1"
        )
        let day2Arrival = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: day2ServiceDate,
            scheduledDeparture: day2ServiceDate,
            stopSequence: 5,
            stopID: "stop_1",
            routeID: "route_1",
            tripID: "trip_1"
        )

        let filtered = [day1Arrival, day1TerminalDeparture, day2Arrival].filteringTerminalDuplicates()

        #expect(filtered.count == 2)
        #expect(filtered[0].serviceDate == Date(timeIntervalSinceReferenceDate: TimeInterval(day1ServiceDate)))
        #expect(filtered[0].stopSequence == 0)
        #expect(filtered[1].serviceDate == Date(timeIntervalSinceReferenceDate: TimeInterval(day2ServiceDate)))
        #expect(filtered[1].stopSequence == 5)
    }
}

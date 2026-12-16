//
//  StopArrivalsModelOperationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable function_body_length force_cast

@Suite(.serialized)
final class StopArrivalsModelOperationTests: OBATestCase {
    let campusParkwayStopID = "1_10914"
    let galerStopID = "1_11370"
    let rvtdStopID = "1739_d1e8e68e-83f8-487f-baf5-f465fe70fc84.json"
    let duplicatesStopID = "1_10914_duplicates"

    private func makeUrlString(stopID: StopID) -> String {
        "https://www.example.com/api/where/arrivals-and-departures-for-stop/\(stopID).json"
    }

    override init() async throws {
        try await super.init()

        let dataLoader = (restService.dataLoader as! MockDataLoader)

        dataLoader.mock(
            URLString: makeUrlString(stopID: campusParkwayStopID),
            with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        )

        dataLoader.mock(
            URLString: makeUrlString(stopID: galerStopID),
            with: Fixtures.loadData(file: "arrivals_and_departures_for_stop_15th-galer.json")
        )

        dataLoader.mock(
            URLString: makeUrlString(stopID: rvtdStopID),
            with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1739-rvtd.json")
        )

        dataLoader.mock(
            URLString: makeUrlString(stopID: duplicatesStopID),
            with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914-duplicates.json")
        )
    }

    @Test func `Arrival and departure status`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(id: galerStopID, minutesBefore: 5, minutesAfter: 30).entry

        #expect(arrivals.arrivalsAndDepartures.count == 5)

        #expect(arrivals.arrivalsAndDepartures[0].arrivalDepartureStatus == .arriving)
        #expect(arrivals.arrivalsAndDepartures[1].arrivalDepartureStatus == .departing)

        #expect(arrivals.arrivalsAndDepartures[0].vehicleID == "1_4361")
        #expect(arrivals.arrivalsAndDepartures[1].vehicleID == "1_4361")

        #expect(arrivals.arrivalsAndDepartures[2].arrivalDepartureStatus == .arriving)
        #expect(arrivals.arrivalsAndDepartures[3].arrivalDepartureStatus == .departing)
        #expect(arrivals.arrivalsAndDepartures[4].arrivalDepartureStatus == .arriving)
    }

    @Test func `Loading success`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(id: campusParkwayStopID, minutesBefore: 5, minutesAfter: 30).entry

        #expect(arrivals.nearbyStops.count == 4)
        #expect(arrivals.nearbyStops.count == 4)
        #expect(try #require(arrivals.nearbyStops.first).name == "15th Ave NE & NE Campus Pkwy")

        #expect(arrivals.serviceAlerts.count == 0)

        #expect(try #require(arrivals.stop).id == "1_10914")
        #expect(try #require(arrivals.stop).name == "15th Ave NE & NE Campus Pkwy")

        #expect(arrivals.arrivalsAndDepartures.count == 1)

        let arrDep = try #require(arrivals.arrivalsAndDepartures.first)
        #expect(arrDep.arrivalEnabled)
        #expect(arrDep.blockTripSequence == 9)
        #expect(arrDep.departureEnabled)
        expectClose(arrDep.distanceFromStop, 1232.648659247323)
        #expect(arrDep.frequency == nil)

        #expect(arrDep.lastUpdated == Date.fromComponents(year: 2018, month: 11, day: 02, hour: 06, minute: 55, second: 49))

        #expect(arrDep.numberOfStopsAway == 4)
        #expect(arrDep.predicted)

        #expect(arrDep.arrivalDepartureDate == Date.fromComponents(year: 2018, month: 11, day: 02, hour: 07, minute: 02, second: 36))

        #expect(try #require(arrDep.route).id == "1_100447")
        #expect(try #require(arrDep.route).shortName == "49")

        #expect(arrDep.routeLongName == nil)
        #expect(arrDep.routeShortName == "49")

        #expect(arrDep.arrivalDepartureDate == Date.fromComponents(year: 2018, month: 11, day: 02, hour: 07, minute: 02, second: 36))

        #expect(arrDep.serviceDate == Date.fromComponents(year: 2018, month: 11, day: 01, hour: 07, minute: 00, second: 00))

        #expect(arrDep.serviceAlerts.count == 0)

        #expect(arrDep.status == "default")

        #expect(try #require(arrDep.stop).id == "1_10914")
        #expect(try #require(arrDep.stop).name == "15th Ave NE & NE Campus Pkwy")

        #expect(arrDep.stopSequence == 3)

        #expect(arrDep.totalStopsInTrip == 22)

        #expect(arrDep.tripHeadsign == "Downtown Seattle Broadway")

        #expect(try #require(arrDep.trip).id == "1_40984902")
        #expect(try #require(arrDep.trip).shortName == "LOCAL")

        #expect(arrDep.tripStatus != nil)
        let tripStatus = try #require(arrDep.tripStatus)
        #expect(try #require(tripStatus.activeTrip).id == "1_40984840")

        #expect(arrDep.vehicleID == "1_4559")
    }

    /// Real-time feeds occasionally assign two vehicles to the same trip, which makes the
    /// server emit two `arrivalAndDeparture` entries for one trip visit (identical stop,
    /// trip, route, service date, and stop sequence — i.e. identical `ArrivalDeparture.id`).
    /// Ingestion must collapse these to a single entry, keeping the most recent report.
    @Test func `Loading duplicate trip visits collapsed to freshest report`() async throws {
        let arrivals = try await restService.getArrivalsAndDeparturesForStop(id: duplicatesStopID, minutesBefore: 5, minutesAfter: 30).entry

        // The fixture contains three entries: trip 1_40984902 reported twice
        // (stale vehicle 1_4559, then fresh vehicle 1_8109999) and trip 1_40984903 once.
        #expect(arrivals.arrivalsAndDepartures.count == 2)

        let ids = arrivals.arrivalsAndDepartures.map(\.id)
        #expect(Set(ids).count == ids.count)

        // The duplicated trip keeps its original (first-occurrence) position, but is
        // represented by the report with the newer lastUpdateTime.
        let deduped = try #require(arrivals.arrivalsAndDepartures.first)
        #expect(deduped.tripID == "1_40984902")
        #expect(deduped.vehicleID == "1_8109999")
        #expect(deduped.occupancyStatus == .empty)

        #expect(arrivals.arrivalsAndDepartures.last?.tripID == "1_40984903")
    }

    @Test func `Loading rogue valley`() async throws {
        // There are some indications that the data shape from RVTD is different from some other regions.
        // This test is meant to ensure that these different data sources work equally well.

        let arrivals = try await restService.getArrivalsAndDeparturesForStop(id: rvtdStopID, minutesBefore: 5, minutesAfter: 30).entry
        #expect(arrivals.nearbyStops.count == 3)
        #expect(arrivals.serviceAlerts.count == 0)

        #expect(try #require(arrivals.stop).id == "1739_d1e8e68e-83f8-487f-baf5-f465fe70fc84")
        #expect(try #require(arrivals.stop).name == "E Main St - West of Myrtle St")

        #expect(arrivals.arrivalsAndDepartures.count == 1)

        let arrDep = try #require(arrivals.arrivalsAndDepartures.first)
        #expect(arrDep.arrivalEnabled)
        #expect(arrDep.blockTripSequence == 2)
        #expect(arrDep.departureEnabled)
        expectClose(arrDep.distanceFromStop, 63293.0860)
        #expect(arrDep.frequency == nil)
    }
}

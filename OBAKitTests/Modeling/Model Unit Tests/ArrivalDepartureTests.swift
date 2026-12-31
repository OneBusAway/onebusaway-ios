//
//  ArrivalDepartureTests.swift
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

@Suite
final class ArrivalDepartureTests: OBATestCase {

    // MARK: - Decoding & Model Fidelity

    @Test func `Decode valid arrival departure`() throws {
        let arrivalData: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 2,
            "departureEnabled": true,
            "distanceFromStop": 1200.5,
            "lastUpdateTime": 1234567890,
            "numberOfStopsAway": 3,
            "predicted": true,
            "predictedArrivalTime": 1234567920,
            "predictedDepartureTime": 1234567950,
            "routeId": "route_44",
            "routeLongName": "Route 44 Custom Name",
            "routeShortName": "44",
            "scheduledArrivalTime": 1234567900,
            "scheduledDepartureTime": 1234567930,
            "serviceDate": 1234512000,
            "situationIds": ["alert1", "alert2"],
            "status": "SCHEDULED",
            "stopId": "stop_12345",
            "stopSequence": 15,
            "totalStopsInTrip": 25,
            "tripHeadsign": "Downtown",
            "tripId": "trip_789",
            "vehicleId": "vehicle_001"
        ]

        let arrival = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: arrivalData)

        #expect(arrival.arrivalEnabled == true)
        #expect(arrival.blockTripSequence == 2)
        #expect(arrival.departureEnabled == true)
        #expect(arrival.distanceFromStop == 1200.5)
        #expect(arrival.lastUpdated.timeIntervalSince1970 == 2212875090)
        #expect(arrival.numberOfStopsAway == 3)
        #expect(arrival.predicted == true)
        #expect(arrival.predictedArrival?.timeIntervalSince1970 == 2212875120)
        #expect(arrival.predictedDeparture?.timeIntervalSince1970 == 2212875150)
        #expect(arrival.routeID == "route_44")
        #expect(arrival.scheduledArrival.timeIntervalSince1970 == 2212875100)
        #expect(arrival.scheduledDeparture.timeIntervalSince1970 == 2212875130)
        #expect(arrival.serviceDate.timeIntervalSince1970 == 2212819200)
        #expect(arrival.situationIDs == ["alert1", "alert2"])
        #expect(arrival.status == "SCHEDULED")
        #expect(arrival.stopID == "stop_12345")
        #expect(arrival.stopSequence == 15)
        #expect(arrival.totalStopsInTrip == 25)
        #expect(arrival.tripID == "trip_789")
        #expect(arrival.vehicleID == "vehicle_001")
        #expect(arrival.frequency == nil)
        #expect(arrival.tripStatus == nil)
    }

    @Test func `Decode minimal arrival departure`() throws {
        let minimalData: [String: Any] = [
            "arrivalEnabled": false,
            "blockTripSequence": 1,
            "departureEnabled": false,
            "distanceFromStop": 0.0,
            "lastUpdateTime": 1000000000,
            "numberOfStopsAway": 0,
            "predicted": false,
            "routeId": "route_minimal",
            "scheduledArrivalTime": 1000000060,
            "scheduledDepartureTime": 1000000090,
            "serviceDate": 1000000000,
            "situationIds": [],
            "status": "UNKNOWN",
            "stopId": "stop_minimal",
            "stopSequence": 1,
            "tripId": "trip_minimal",
            "vehicleId": ""
        ]

        let arrival = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: minimalData)

        #expect(arrival.arrivalEnabled == false)
        #expect(arrival.blockTripSequence == 1)
        #expect(arrival.departureEnabled == false)
        #expect(arrival.distanceFromStop == 0.0)
        #expect(arrival.numberOfStopsAway == 0)
        #expect(arrival.predicted == false)
        #expect(arrival.predictedArrival == nil)
        #expect(arrival.predictedDeparture == nil)
        #expect(arrival.routeID == "route_minimal")
        #expect(arrival.situationIDs == [])
        #expect(arrival.status == "UNKNOWN")
        #expect(arrival.stopID == "stop_minimal")
        #expect(arrival.stopSequence == 1)
        #expect(arrival.totalStopsInTrip == nil)
        #expect(arrival.tripID == "trip_minimal")
        #expect(arrival.vehicleID == nil)
    }

    @Test func `Decode arrival departure with blank values`() throws {
        let dataWithBlanks: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": 1234567890,
            "numberOfStopsAway": 1,
            "predicted": true,
            "routeId": "route_blank",
            "routeLongName": "",
            "routeShortName": "",
            "scheduledArrivalTime": 1234567900,
            "scheduledDepartureTime": 1234567930,
            "serviceDate": 1234512000,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "stop_blank",
            "stopSequence": 1,
            "tripHeadsign": "",
            "tripId": "trip_blank",
            "vehicleId": ""
        ]

        let arrival = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: dataWithBlanks)

        // String.nilifyBlankValue should convert empty strings to nil
        #expect(arrival.vehicleID == nil)
    }

    private func makeSituationsFixture() -> [[String: Any]] {
        [
            [
                "id": "alert_ref_1", "creationTime": 1234567890, "reason": "CONSTRUCTION",
                "severity": "MODERATE", "activeWindows": [], "publicationWindows": [],
                "allAffects": [], "consequences": []
            ],
            [
                "id": "alert_ref_2", "creationTime": 1234567890, "reason": "MAINTENANCE",
                "severity": "INFO", "activeWindows": [], "publicationWindows": [],
                "allAffects": [], "consequences": []
            ]
        ]
    }

    private func makeReferenceFixture() throws -> References {
        let referencesData: [String: Any] = [
            "agencies": [[
                "id": "agency_ref", "name": "Test Agency", "url": "https://example.com",
                "timezone": "UTC", "lang": "en", "phone": "555-0123", "privateService": false
            ]],
            "routes": [[
                "id": "route_ref", "agencyId": "agency_ref", "shortName": "Test Route", "type": 3
            ]],
            "stops": [[
                "id": "stop_ref", "lat": 47.6097, "lon": -122.3331, "name": "Test Stop",
                "code": "12345", "direction": "N", "locationType": 0,
                "routeIds": ["route_ref"], "staticRouteIds": ["route_ref"], "wheelchairBoarding": "UNKNOWN"
            ]],
            "trips": [[
                "id": "trip_ref", "blockId": "block_ref", "routeId": "route_ref",
                "serviceId": "service_ref", "shapeId": "shape_ref",
                "routeShortName": "Test", "tripShortName": "Trip", "timeZone": "UTC"
            ]],
            "situations": makeSituationsFixture()
        ]

        return try Fixtures.dictionaryToModel(type: References.self, dictionary: referencesData)
    }

    @Test func `Has references load references`() throws {
        let arrivalData: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": 1234567890,
            "numberOfStopsAway": 1,
            "predicted": true,
            "routeId": "route_ref",
            "scheduledArrivalTime": 1234567900,
            "scheduledDepartureTime": 1234567930,
            "serviceDate": 1234512000,
            "situationIds": ["alert_ref_1", "alert_ref_2"],
            "status": "SCHEDULED",
            "stopId": "stop_ref",
            "stopSequence": 1,
            "tripId": "trip_ref",
            "vehicleId": "vehicle_ref"
        ]

        let arrival = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: arrivalData)
        let references = try makeReferenceFixture()

        arrival.loadReferences(references, regionIdentifier: 777)

        #expect(arrival.regionIdentifier == 777)
        #expect(arrival.route != nil)
        #expect(try #require(arrival.route).id == "route_ref")
        #expect(arrival.stop != nil)
        #expect(try #require(arrival.stop).id == "stop_ref")
        #expect(arrival.trip != nil)
        #expect(try #require(arrival.trip).id == "trip_ref")
        #expect(arrival.serviceAlerts.count == 2)
        #expect(arrival.serviceAlerts.map { $0.id }.sorted() == ["alert_ref_1", "alert_ref_2"])
    }

    @Test func `Occupancy status decoding`() throws {
        let occupancyData: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": 1234567890,
            "numberOfStopsAway": 1,
            "predicted": true,
            "routeId": "route_occupancy",
            "scheduledArrivalTime": 1234567900,
            "scheduledDepartureTime": 1234567930,
            "serviceDate": 1234512000,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "stop_occupancy",
            "stopSequence": 1,
            "tripId": "trip_occupancy",
            "vehicleId": "vehicle_occupancy",
            "occupancyStatus": "FULL",
            "historicalOccupancy": "MANY_SEATS_AVAILABLE"
        ]

        let arrival = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: occupancyData)

        #expect(arrival.occupancyStatus?.rawValue == "FULL")
        #expect(arrival.historicalOccupancyStatus?.rawValue == "MANY_SEATS_AVAILABLE")
    }

    @Test func `Arrival departure equality`() throws {
        let arrivalData: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": 1234567890,
            "numberOfStopsAway": 1,
            "predicted": true,
            "routeId": "route_equality",
            "scheduledArrivalTime": 1234567900,
            "scheduledDepartureTime": 1234567930,
            "serviceDate": 1234512000,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "stop_equality",
            "stopSequence": 1,
            "tripId": "trip_equality",
            "vehicleId": "vehicle_equality"
        ]

        let arrival1 = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: arrivalData)
        let arrival2 = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: arrivalData)

        var differentData = arrivalData
        differentData["tripId"] = "different_trip"
        let arrival3 = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: differentData)

        #expect(arrival1.isEqual(arrival2) == true)
        #expect(arrival1.isEqual(arrival3) == false)
        #expect(arrival1.hash == arrival2.hash)
        #expect(arrival1.hash != arrival3.hash)
    }

    // MARK: - Parameterized Date Plausibility Matrix

    nonisolated struct PlausibleDateCase: Sendable, CustomTestStringConvertible {
        let label: String
        let predicted: Bool
        let scheduledTime: Int
        let predictedTime: Int?
        let stopSequence: Int
        let expectNilPredicted: Bool
        let expectPlausible: Bool

        var testDescription: String { label }

        static let allCases: [PlausibleDateCase] = [
            PlausibleDateCase(
                label: "epoch scheduled arriving is implausible",
                predicted: false,
                scheduledTime: 0,
                predictedTime: nil,
                stopSequence: 5,
                expectNilPredicted: true,
                expectPlausible: false
            ),
            PlausibleDateCase(
                label: "epoch scheduled departing is implausible",
                predicted: false,
                scheduledTime: 0,
                predictedTime: nil,
                stopSequence: 0,
                expectNilPredicted: true,
                expectPlausible: false
            ),
            PlausibleDateCase(
                label: "valid scheduled arriving is plausible",
                predicted: false,
                scheduledTime: 1_700_000_000,
                predictedTime: nil,
                stopSequence: 5,
                expectNilPredicted: true,
                expectPlausible: true
            ),
            PlausibleDateCase(
                label: "nilified epoch predicted with valid scheduled remains plausible",
                predicted: true,
                scheduledTime: 1_234_567_900,
                predictedTime: 0,
                stopSequence: 5,
                expectNilPredicted: true,
                expectPlausible: true
            )
        ]
    }

    @Test(arguments: PlausibleDateCase.allCases)
    func `Plausibility and nilification of predicted and scheduled dates`(testCase: PlausibleDateCase) throws {
        let arrival = try Fixtures.arrivalDeparture(
            predicted: testCase.predicted,
            scheduledArrival: testCase.scheduledTime,
            predictedArrival: testCase.predictedTime,
            scheduledDeparture: testCase.scheduledTime,
            predictedDeparture: testCase.predictedTime,
            stopSequence: testCase.stopSequence
        )

        if testCase.expectNilPredicted {
            #expect(arrival.predictedArrival == nil)
            #expect(arrival.predictedDeparture == nil)
        }
        #expect(arrival.hasPlausibleArrivalDepartureDate == testCase.expectPlausible)
    }

    // MARK: - Parameterized Missing Required Field Decoding Failures

    @Test(arguments: ["arrivalEnabled", "routeId", "stopId", "tripId"])
    func `Decode fails when required field is missing`(missingKey: String) {
        var payload: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": 1234567890,
            "numberOfStopsAway": 1,
            "predicted": true,
            "routeId": "route_incomplete",
            "scheduledArrivalTime": 1234567900,
            "scheduledDepartureTime": 1234567930,
            "serviceDate": 1234512000,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "stop_incomplete",
            "stopSequence": 1,
            "tripId": "trip_incomplete",
            "vehicleId": "vehicle_incomplete"
        ]
        payload.removeValue(forKey: missingKey)

        #expect(throws: (any Error).self) {
            try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: payload)
        }
    }

    // MARK: - Parameterized Schedule Deviation & Status Matrix

    /// Builds a trip that sits at the stop for a ten-minute layover (600 s between
    /// scheduled arrival and scheduled departure), so measuring deviation against
    /// the wrong scheduled field produces a visibly different answer.
    nonisolated struct ScheduleDeviationCase: @unchecked Sendable, CustomTestStringConvertible {
        let label: String
        let stopSequence: Int
        let predicted: Bool
        let deltaMinutes: Int?
        let expectedArrivalDepartureStatus: ArrivalDepartureStatus
        let expectedScheduleStatus: ScheduleStatus
        let expectedDeviationMinutes: Int

        var testDescription: String { label }

        static let allCases: [ScheduleDeviationCase] = {
            var cases: [ScheduleDeviationCase] = [
                ScheduleDeviationCase(
                    label: "scheduled arriving (predicted=false, nil predictions)",
                    stopSequence: 5,
                    predicted: false,
                    deltaMinutes: nil,
                    expectedArrivalDepartureStatus: .arriving,
                    expectedScheduleStatus: .unknown,
                    expectedDeviationMinutes: 0
                ),
                ScheduleDeviationCase(
                    label: "scheduled departing (predicted=false, nil predictions)",
                    stopSequence: 0,
                    predicted: false,
                    deltaMinutes: nil,
                    expectedArrivalDepartureStatus: .departing,
                    expectedScheduleStatus: .unknown,
                    expectedDeviationMinutes: 0
                ),
                ScheduleDeviationCase(
                    label: "unpredicted flag overrides non-nil +15m prediction timestamps",
                    stopSequence: 5,
                    predicted: false,
                    deltaMinutes: 15,
                    expectedArrivalDepartureStatus: .arriving,
                    expectedScheduleStatus: .unknown,
                    expectedDeviationMinutes: 15
                )
            ]

            let arrivingDeltas: [(Int, ScheduleStatus)] = [
                (-60, .early),
                (-10, .early),
                (-2, .early),
                (-1, .onTime),
                (0, .onTime),
                (1, .onTime),
                (2, .delayed),
                (15, .delayed),
                (60, .delayed),
                (120, .delayed)
            ]
            for (delta, status) in arrivingDeltas {
                cases.append(ScheduleDeviationCase(
                    label: "predicted arriving delta \(delta)m -> \(status)",
                    stopSequence: 5,
                    predicted: true,
                    deltaMinutes: delta,
                    expectedArrivalDepartureStatus: .arriving,
                    expectedScheduleStatus: status,
                    expectedDeviationMinutes: delta
                ))
            }

            let departingDeltas: [(Int, ScheduleStatus)] = [
                (-60, .early),
                (-10, .early),
                (-1, .onTime),
                (0, .onTime),
                (1, .onTime),
                (15, .delayed),
                (60, .delayed),
                (120, .delayed)
            ]
            for (delta, status) in departingDeltas {
                cases.append(ScheduleDeviationCase(
                    label: "predicted departing delta \(delta)m -> \(status)",
                    stopSequence: 0,
                    predicted: true,
                    deltaMinutes: delta,
                    expectedArrivalDepartureStatus: .departing,
                    expectedScheduleStatus: status,
                    expectedDeviationMinutes: delta
                ))
            }

            return cases
        }()
    }

    @Test(arguments: ScheduleDeviationCase.allCases)
    func `Schedule status and deviation isolate arrival vs departure across extreme deltas`(testCase: ScheduleDeviationCase) throws {
        let scheduledArrival = 1_700_000_000
        let scheduledDeparture = scheduledArrival + 600 // 10 min layover
        let predictedArrival = testCase.deltaMinutes.map { scheduledArrival + $0 * 60 }
        let predictedDeparture = testCase.deltaMinutes.map { scheduledDeparture + $0 * 60 }

        let arrivalDeparture = try Fixtures.arrivalDeparture(
            predicted: testCase.predicted,
            scheduledArrival: scheduledArrival,
            predictedArrival: predictedArrival,
            scheduledDeparture: scheduledDeparture,
            predictedDeparture: predictedDeparture,
            stopSequence: testCase.stopSequence
        )

        #expect(arrivalDeparture.arrivalDepartureStatus == testCase.expectedArrivalDepartureStatus)
        #expect(arrivalDeparture.scheduleStatus == testCase.expectedScheduleStatus)
        #expect(arrivalDeparture.deviationFromScheduleInMinutes == testCase.expectedDeviationMinutes)
    }

    @Test(arguments: [0, 5])
    func `Prediction times the feed does not vouch for leave the countdown on the timetable`(stopSequence: Int) throws {
        let arrivalDeparture = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: 1_700_000_000,
            predictedArrival: 1_700_000_900,
            scheduledDeparture: 1_700_000_600,
            predictedDeparture: 1_700_001_500,
            stopSequence: stopSequence
        )
        let scheduled = stopSequence == 0 ? arrivalDeparture.scheduledDeparture : arrivalDeparture.scheduledArrival

        #expect(arrivalDeparture.arrivalDepartureDate == scheduled)
        #expect(arrivalDeparture.departureDate == arrivalDeparture.scheduledDeparture)
        #expect(arrivalDeparture.arrivalDepartureMinutes(from: scheduled.addingTimeInterval(-120)) == 2)
        #expect(arrivalDeparture.temporalState(at: scheduled.addingTimeInterval(60)) == .past)
    }

    // MARK: - Parameterized Temporal State Matrix

    nonisolated struct TemporalStateCase: @unchecked Sendable, CustomTestStringConvertible {
        let label: String
        let stopSequence: Int
        let predicted: Bool
        let offsetSecondsFromReference: TimeInterval
        let expectedMinutes: Int
        let expectedTemporalState: TemporalState

        var testDescription: String { label }

        static let allCases: [TemporalStateCase] = [
            TemporalStateCase(
                label: "arriving scheduled -60m past",
                stopSequence: 5,
                predicted: false,
                offsetSecondsFromReference: -60 * 60,
                expectedMinutes: -60,
                expectedTemporalState: .past
            ),
            TemporalStateCase(
                label: "departing predicted -10m past",
                stopSequence: 0,
                predicted: true,
                offsetSecondsFromReference: -10 * 60,
                expectedMinutes: -10,
                expectedTemporalState: .past
            ),
            TemporalStateCase(
                label: "arriving predicted -1m past",
                stopSequence: 5,
                predicted: true,
                offsetSecondsFromReference: -60,
                expectedMinutes: -1,
                expectedTemporalState: .past
            ),
            TemporalStateCase(
                label: "arriving scheduled -30s floors to -1m past",
                stopSequence: 5,
                predicted: false,
                offsetSecondsFromReference: -30,
                expectedMinutes: -1,
                expectedTemporalState: .past
            ),
            TemporalStateCase(
                label: "departing scheduled -30s floors to -1m past",
                stopSequence: 0,
                predicted: false,
                offsetSecondsFromReference: -30,
                expectedMinutes: -1,
                expectedTemporalState: .past
            ),
            TemporalStateCase(
                label: "arriving scheduled 0s present",
                stopSequence: 5,
                predicted: false,
                offsetSecondsFromReference: 0,
                expectedMinutes: 0,
                expectedTemporalState: .present
            ),
            TemporalStateCase(
                label: "departing predicted 0s present",
                stopSequence: 0,
                predicted: true,
                offsetSecondsFromReference: 0,
                expectedMinutes: 0,
                expectedTemporalState: .present
            ),
            TemporalStateCase(
                label: "arriving scheduled +30s floors to 0m present",
                stopSequence: 5,
                predicted: false,
                offsetSecondsFromReference: 30,
                expectedMinutes: 0,
                expectedTemporalState: .present
            ),
            TemporalStateCase(
                label: "departing scheduled +30s floors to 0m present",
                stopSequence: 0,
                predicted: false,
                offsetSecondsFromReference: 30,
                expectedMinutes: 0,
                expectedTemporalState: .present
            ),
            TemporalStateCase(
                label: "arriving predicted +1m future",
                stopSequence: 5,
                predicted: true,
                offsetSecondsFromReference: 60,
                expectedMinutes: 1,
                expectedTemporalState: .future
            ),
            TemporalStateCase(
                label: "departing scheduled +15m future",
                stopSequence: 0,
                predicted: false,
                offsetSecondsFromReference: 15 * 60,
                expectedMinutes: 15,
                expectedTemporalState: .future
            ),
            TemporalStateCase(
                label: "arriving predicted +60m future",
                stopSequence: 5,
                predicted: true,
                offsetSecondsFromReference: 60 * 60,
                expectedMinutes: 60,
                expectedTemporalState: .future
            ),
            TemporalStateCase(
                label: "departing predicted +120m future",
                stopSequence: 0,
                predicted: true,
                offsetSecondsFromReference: 120 * 60,
                expectedMinutes: 120,
                expectedTemporalState: .future
            ),
            TemporalStateCase(
                label: "arriving scheduled +120m future",
                stopSequence: 5,
                predicted: false,
                offsetSecondsFromReference: 120 * 60,
                expectedMinutes: 120,
                expectedTemporalState: .future
            )
        ]
    }

    @Test(arguments: TemporalStateCase.allCases)
    func `Temporal state and countdown minutes evaluate cleanly against reference clock`(testCase: TemporalStateCase) throws {
        let reference = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let targetDate = reference.addingTimeInterval(testCase.offsetSecondsFromReference)
        // Layover separates arrival and departure timestamps by 10 hours so reading the wrong field fails immediately.
        let wrongSideDate = targetDate.addingTimeInterval(10 * 3600)

        let isArriving = testCase.stopSequence != 0
        let scheduledArrival = isArriving ? targetDate : wrongSideDate
        let scheduledDeparture = isArriving ? wrongSideDate : targetDate

        let arrivalDeparture = ArrivalDeparture(
            predicted: testCase.predicted,
            predictedArrival: testCase.predicted ? scheduledArrival : nil,
            predictedDeparture: testCase.predicted ? scheduledDeparture : nil,
            routeID: "route_temporal",
            scheduledArrival: scheduledArrival,
            scheduledDeparture: scheduledDeparture,
            serviceDate: reference,
            stopID: "stop_temporal",
            stopSequence: testCase.stopSequence,
            tripID: "trip_temporal"
        )

        #expect(arrivalDeparture.arrivalDepartureMinutes(from: reference) == testCase.expectedMinutes)
        #expect(arrivalDeparture.temporalState(at: reference) == testCase.expectedTemporalState)
    }

    // MARK: - Parameterized Raw & Canceled Status Matrix

    nonisolated struct StatusDecodingCase: @unchecked Sendable, CustomTestStringConvertible {
        let label: String
        let status: String
        let arrivalEnabled: Bool
        let departureEnabled: Bool
        let predicted: Bool
        let predictedDeltaSeconds: Int?
        let tripStatusString: String?
        let expectedScheduleStatus: ScheduleStatus
        let expectedDeviationMinutes: Int
        let expectedTripStatusModifier: TripStatus.StatusModifier?

        var testDescription: String { label }

        static let allCases: [StatusDecodingCase] = [
            StatusDecodingCase(
                label: "SCHEDULED unpredicted",
                status: "SCHEDULED",
                arrivalEnabled: true,
                departureEnabled: true,
                predicted: false,
                predictedDeltaSeconds: nil,
                tripStatusString: nil,
                expectedScheduleStatus: .unknown,
                expectedDeviationMinutes: 0,
                expectedTripStatusModifier: nil
            ),
            StatusDecodingCase(
                label: "UNKNOWN unpredicted",
                status: "UNKNOWN",
                arrivalEnabled: true,
                departureEnabled: true,
                predicted: false,
                predictedDeltaSeconds: nil,
                tripStatusString: nil,
                expectedScheduleStatus: .unknown,
                expectedDeviationMinutes: 0,
                expectedTripStatusModifier: nil
            ),
            StatusDecodingCase(
                label: "default predicted onTime",
                status: "default",
                arrivalEnabled: true,
                departureEnabled: true,
                predicted: true,
                predictedDeltaSeconds: 0,
                tripStatusString: "default",
                expectedScheduleStatus: .onTime,
                expectedDeviationMinutes: 0,
                expectedTripStatusModifier: .default
            ),
            StatusDecodingCase(
                label: "canceled lowercase decodes with unknown schedule status and canceled modifier",
                status: "canceled",
                arrivalEnabled: false,
                departureEnabled: false,
                predicted: false,
                predictedDeltaSeconds: nil,
                tripStatusString: "canceled",
                expectedScheduleStatus: .unknown,
                expectedDeviationMinutes: 0,
                expectedTripStatusModifier: .canceled
            ),
            StatusDecodingCase(
                label: "CANCELED uppercase preserves status string with unknown scheduleStatus",
                status: "CANCELED",
                arrivalEnabled: false,
                departureEnabled: false,
                predicted: false,
                predictedDeltaSeconds: nil,
                tripStatusString: "CANCELED",
                expectedScheduleStatus: .unknown,
                expectedDeviationMinutes: 0,
                expectedTripStatusModifier: .canceled
            ),
            StatusDecodingCase(
                label: "CANCELED with predicted=true still computes scheduleStatus from predicted flag",
                status: "CANCELED",
                arrivalEnabled: false,
                departureEnabled: false,
                predicted: true,
                predictedDeltaSeconds: 5 * 60,
                tripStatusString: "CANCELED",
                expectedScheduleStatus: .delayed,
                expectedDeviationMinutes: 5,
                expectedTripStatusModifier: .canceled
            ),
            StatusDecodingCase(
                label: "skipped unpredicted with boarding disabled",
                status: "skipped",
                arrivalEnabled: false,
                departureEnabled: false,
                predicted: false,
                predictedDeltaSeconds: nil,
                tripStatusString: nil,
                expectedScheduleStatus: .unknown,
                expectedDeviationMinutes: 0,
                expectedTripStatusModifier: nil
            ),
            StatusDecodingCase(
                label: "SCHEDULED with predicted=true and tripStatus SCHEDULED",
                status: "SCHEDULED",
                arrivalEnabled: true,
                departureEnabled: true,
                predicted: true,
                predictedDeltaSeconds: -10 * 60,
                tripStatusString: "SCHEDULED",
                expectedScheduleStatus: .early,
                expectedDeviationMinutes: -10,
                expectedTripStatusModifier: .scheduled
            )
        ]
    }

    private func makeTripStatusPayload(status: String, predicted: Bool, scheduleDeviation: Int, serviceDate: Int) -> [String: Any] {
        [
            "activeTripId": "trip_status",
            "blockTripSequence": 1,
            "closestStop": "stop_status",
            "closestStopTimeOffset": 0,
            "distanceAlongTrip": 0.0,
            "lastLocationUpdateTime": 0,
            "lastUpdateTime": 0,
            "nextStopTimeOffset": 0,
            "orientation": 0.0,
            "phase": "IN_PROGRESS",
            "predicted": predicted,
            "scheduleDeviation": scheduleDeviation,
            "scheduledDistanceAlongTrip": 0.0,
            "serviceDate": serviceDate,
            "situationIds": [],
            "status": status,
            "totalDistanceAlongTrip": 0.0,
            "vehicleId": "vehicle_status"
        ]
    }

    @Test(arguments: StatusDecodingCase.allCases)
    func `Status decoding preserves canceled and schedule states accurately`(testCase: StatusDecodingCase) throws {
        let scheduled = 1_700_000_000
        var payload: [String: Any] = [
            "arrivalEnabled": testCase.arrivalEnabled,
            "blockTripSequence": 1,
            "departureEnabled": testCase.departureEnabled,
            "distanceFromStop": 100.0,
            "lastUpdateTime": scheduled,
            "numberOfStopsAway": 1,
            "predicted": testCase.predicted,
            "routeId": "route_status",
            "scheduledArrivalTime": scheduled,
            "scheduledDepartureTime": scheduled + 60,
            "serviceDate": scheduled,
            "situationIds": [],
            "status": testCase.status,
            "stopId": "stop_status",
            "stopSequence": 5,
            "tripId": "trip_status",
            "vehicleId": "vehicle_status"
        ]

        if let delta = testCase.predictedDeltaSeconds {
            payload["predictedArrivalTime"] = scheduled + delta
            payload["predictedDepartureTime"] = scheduled + 60 + delta
        }

        if let tripStatusString = testCase.tripStatusString {
            payload["tripStatus"] = makeTripStatusPayload(
                status: tripStatusString,
                predicted: testCase.predicted,
                scheduleDeviation: testCase.predictedDeltaSeconds ?? 0,
                serviceDate: scheduled
            )
        }

        let arrival = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: payload)

        #expect(arrival.status == testCase.status)
        #expect(arrival.arrivalEnabled == testCase.arrivalEnabled)
        #expect(arrival.departureEnabled == testCase.departureEnabled)
        #expect(arrival.predicted == testCase.predicted)
        #expect(arrival.scheduleStatus == testCase.expectedScheduleStatus)
        #expect(arrival.deviationFromScheduleInMinutes == testCase.expectedDeviationMinutes)
        #expect(arrival.tripStatus?.statusModifier == testCase.expectedTripStatusModifier)
    }

    // MARK: - Unresolved References

    /// Loading references that omit the route, stop, and trip must leave them nil
    /// instead of trapping, and the name/headsign helpers must not trap either.
    @Test func `Loading references without route, stop, or trip leaves them unresolved`() throws {
        let arrival = try Fixtures.arrivalDeparture()

        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [:])
        arrival.loadReferences(references, regionIdentifier: nil)

        #expect(arrival.route == nil)
        #expect(arrival.stop == nil)
        #expect(arrival.trip == nil)

        // The computed names read through the same references; they degrade
        // instead of trapping.
        #expect(arrival.routeShortName == "")
        #expect(arrival.routeLongName == nil)
        #expect(arrival.tripHeadsign == nil)
    }

    /// The rider-facing route name never renders blank: short name, then long
    /// name, then the route ID as a last resort.
    @Test func `routeDisplayName falls back through long name to route ID`() throws {
        let withShortName = try arrival(routeShortName: "44", routeLongName: "Route 44 Custom Name")
        #expect(withShortName.routeDisplayName == "44")

        let withLongNameOnly = try arrival(routeShortName: nil, routeLongName: "Route 44 Custom Name")
        #expect(withLongNameOnly.routeDisplayName == "Route 44 Custom Name")

        let withNeither = try arrival(routeShortName: nil, routeLongName: nil)
        #expect(withNeither.routeDisplayName == "route_1")
    }

    @Test func `Decode arrival departure succeeds when vehicleId is omitted or null`() throws {
        let baseData: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": 1_700_000_000,
            "numberOfStopsAway": 1,
            "predicted": false,
            "routeId": "route_scheduled",
            "scheduledArrivalTime": 1_700_000_060,
            "scheduledDepartureTime": 1_700_000_090,
            "serviceDate": 1_700_000_000,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "stop_scheduled",
            "stopSequence": 1,
            "tripId": "trip_scheduled"
        ]

        let withoutVehicleID = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: baseData)
        #expect(withoutVehicleID.vehicleID == nil)

        var nullVehicleData = baseData
        nullVehicleData["vehicleId"] = NSNull()
        let withNullVehicleID = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: nullVehicleData)
        #expect(withNullVehicleID.vehicleID == nil)
    }

    private func arrival(routeShortName: String?, routeLongName: String?) throws -> ArrivalDeparture {
        var dictionary: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": 1_700_000_000,
            "numberOfStopsAway": 1,
            "predicted": true,
            "routeId": "route_1",
            "scheduledArrivalTime": 1_700_000_000,
            "scheduledDepartureTime": 1_700_000_000,
            "serviceDate": 1_700_000_000,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "stop_1",
            "stopSequence": 5,
            "tripId": "trip_1",
            "vehicleId": "vehicle_1"
        ]
        if let routeShortName { dictionary["routeShortName"] = routeShortName }
        if let routeLongName { dictionary["routeLongName"] = routeLongName }
        let arrival = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: dictionary)
        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [:])
        arrival.loadReferences(references, regionIdentifier: nil)
        return arrival
    }

}

//
//  TripTests.swift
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

// swiftlint:disable force_try

@Suite(.serialized)
final class TripTests: OBATestCase {
    
    @Test func `Decode valid trip`() {
        let tripData: [String: Any] = [
            "id": "1_18196913",
            "blockId": "7001_1001",
            "routeId": "1_100002",
            "serviceId": "1_20200101",
            "shapeId": "1_20010002",
            "tripHeadsign": "Bellevue TC",
            "tripShortName": "Express 001",
            "directionId": "0",
            "routeShortName": "ST Express",
            "timeZone": "America/Los_Angeles"
        ]
        
        let trip = try! Fixtures.dictionaryToModel(type: Trip.self, dictionary: tripData)
        
        #expect(trip.id == "1_18196913")
        #expect(trip.blockID == "7001_1001")
        #expect(trip.routeID == "1_100002")
        #expect(trip.serviceID == "1_20200101")
        #expect(trip.shapeID == "1_20010002")
        #expect(trip.headsign == "Bellevue TC")
        #expect(trip.shortName == "Express 001")
        #expect(trip.direction == "0")
        #expect(trip.routeShortName == "ST Express")
        #expect(trip.timeZone == "America/Los_Angeles")
        #expect(trip.route == nil)
        #expect(trip.regionIdentifier == nil)
    }
    
    @Test func `Decode minimal trip`() {
        let minimalData: [String: Any] = [
            "id": "minimal_trip",
            "blockId": "block_123",
            "routeId": "route_456",
            "serviceId": "service_789",
            "shapeId": "shape_abc",
            "routeShortName": "99",
            "tripShortName": "Short",
            "timeZone": "UTC"
        ]
        
        let trip = try! Fixtures.dictionaryToModel(type: Trip.self, dictionary: minimalData)
        
        #expect(trip.id == "minimal_trip")
        #expect(trip.blockID == "block_123")
        #expect(trip.routeID == "route_456")
        #expect(trip.serviceID == "service_789")
        #expect(trip.shapeID == "shape_abc")
        #expect(trip.routeShortName == "99")
        #expect(trip.shortName == "Short")
        #expect(trip.timeZone == "UTC")
    }
    
    @Test func `Decode with blank values`() {
        let dataWithBlanks: [String: Any] = [
            "id": "blank_trip",
            "blockId": "block_blank",
            "routeId": "route_blank",
            "serviceId": "service_blank",
            "shapeId": "shape_blank",
            "routeShortName": "",
            "tripShortName": "",
            "timeZone": ""
        ]
        
        let trip = try! Fixtures.dictionaryToModel(type: Trip.self, dictionary: dataWithBlanks)
        
        // String.nilifyBlankValue should convert empty strings to nil
        #expect(trip.routeShortName == nil)
        #expect(trip.shortName == nil)
        #expect(trip.timeZone == nil)
    }
    
    @Test func `Has references load references`() throws {
        let tripData: [String: Any] = [
            "id": "test_trip",
            "blockId": "test_block",
            "routeId": "1_100002",
            "serviceId": "test_service",
            "shapeId": "test_shape",
            "routeShortName": "Test",
            "tripShortName": "Test",
            "timeZone": "UTC"
        ]
        
        let trip = try! Fixtures.dictionaryToModel(type: Trip.self, dictionary: tripData)
        
        
        // Create References from JSON data since it only has Decodable initializer
        let referencesData: [String: Any] = [
            "agencies": [[
                "id": "1",
                "name": "Test Agency",
                "url": "https://example.com",
                "timezone": "UTC",
                "lang": "en",
                "phone": "555-0123",
                "privateService": false
            ]],
            "routes": [[
                "id": "1_100002",
                "agencyId": "1",
                "shortName": "ST Express",
                "type": 3
            ]]
        ]
        
        let references = try! Fixtures.dictionaryToModel(type: References.self, dictionary: referencesData)
        
        trip.loadReferences(references, regionIdentifier: 456)
        
        #expect(trip.route != nil)
        #expect(try #require(trip.route).id == "1_100002")
        #expect(trip.regionIdentifier == 456)
    }
    
    @Test func `Route headsign`() {
        let tripData: [String: Any] = [
            "id": "headsign_trip",
            "blockId": "test_block",
            "routeId": "1_100002",
            "serviceId": "test_service",
            "shapeId": "test_shape",
            "tripHeadsign": "Bellevue TC",
            "routeShortName": "ST Express",
            "tripShortName": "Test",
            "timeZone": "UTC"
        ]
        
        let trip = try! Fixtures.dictionaryToModel(type: Trip.self, dictionary: tripData)
        
        let routeData: [String: Any] = [
            "id": "1_100002",
            "agencyId": "1",
            "shortName": "ST Express",
            "type": 3
        ]
        
        let route = try! Fixtures.dictionaryToModel(type: Route.self, dictionary: routeData)
        trip.route = route
        
        #expect(trip.routeHeadsign == "ST Express - Bellevue TC")
    }
    
    @Test func `Route headsign without trip headsign`() {
        let tripData: [String: Any] = [
            "id": "no_headsign_trip",
            "blockId": "test_block",
            "routeId": "1_100002",
            "serviceId": "test_service",
            "shapeId": "test_shape",
            "routeShortName": "ST Express",
            "tripShortName": "Test",
            "timeZone": "UTC"
        ]
        
        let trip = try! Fixtures.dictionaryToModel(type: Trip.self, dictionary: tripData)
        
        let routeData: [String: Any] = [
            "id": "1_100002",
            "agencyId": "1",
            "shortName": "ST Express",
            "type": 3
        ]
        
        let route = try! Fixtures.dictionaryToModel(type: Route.self, dictionary: routeData)
        trip.route = route
        
        #expect(trip.routeHeadsign == "ST Express")
    }
    
    @Test func `Equality and hash`() {
        let tripData: [String: Any] = [
            "id": "equality_test",
            "blockId": "test_block",
            "routeId": "test_route",
            "serviceId": "test_service",
            "shapeId": "test_shape",
            "routeShortName": "Test",
            "tripShortName": "Test",
            "timeZone": "UTC"
        ]
        
        let trip1 = try! Fixtures.dictionaryToModel(type: Trip.self, dictionary: tripData)
        let trip2 = try! Fixtures.dictionaryToModel(type: Trip.self, dictionary: tripData)
        
        let differentData = tripData.merging(["id": "different_trip"]) { _, new in new }
        let trip3 = try! Fixtures.dictionaryToModel(type: Trip.self, dictionary: differentData)
        
        #expect(trip1.isEqual(trip2) == true)
        #expect(trip1.isEqual(trip3) == false)
        #expect(trip1.isEqual("not a trip") == false)
        
        #expect(trip1.hash == trip2.hash)
        #expect(trip1.hash != trip3.hash)
    }

    @Test func `Decode trip when optional routeShortName, tripShortName, and timeZone are omitted or null`() throws {
        let omittedData: [String: Any] = [
            "id": "omitted_optionals",
            "blockId": "block_1",
            "routeId": "route_1",
            "serviceId": "service_1"
        ]

        let tripOmitted = try Fixtures.dictionaryToModel(type: Trip.self, dictionary: omittedData)
        #expect(tripOmitted.routeShortName == nil)
        #expect(tripOmitted.shapeID == nil)
        #expect(tripOmitted.shortName == nil)
        #expect(tripOmitted.timeZone == nil)

        var nullData = omittedData
        nullData["routeShortName"] = NSNull()
        nullData["shapeId"] = NSNull()
        nullData["tripShortName"] = NSNull()
        nullData["timeZone"] = NSNull()

        let tripNull = try Fixtures.dictionaryToModel(type: Trip.self, dictionary: nullData)
        #expect(tripNull.routeShortName == nil)
        #expect(tripNull.shapeID == nil)
        #expect(tripNull.shortName == nil)
        #expect(tripNull.timeZone == nil)
    }

    @Test func `Blank or whitespace tripHeadsign decodes to nil and routeHeadsign falls back cleanly`() throws {
        let tripData: [String: Any] = [
            "id": "blank_headsign_trip",
            "blockId": "test_block",
            "routeId": "95_73",
            "serviceId": "test_service",
            "tripHeadsign": "   ",
            "routeShortName": ""
        ]
        let trip = try Fixtures.dictionaryToModel(type: Trip.self, dictionary: tripData)
        #expect(trip.headsign == nil)
        #expect(trip.routeShortName == nil)
        #expect(trip.routeHeadsign == "")

        let ferryRoute = try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "id": "95_73",
            "agencyId": "95",
            "shortName": "",
            "longName": "Seattle - Bainbridge Island",
            "type": 4
        ])
        trip.route = ferryRoute
        #expect(trip.routeHeadsign == "Seattle - Bainbridge Island")

        let namedHeadsignTrip = try Fixtures.dictionaryToModel(type: Trip.self, dictionary: [
            "id": "ferry_trip_with_headsign",
            "blockId": "test_block",
            "routeId": "95_73",
            "serviceId": "test_service",
            "tripHeadsign": "Bainbridge Terminal",
            "routeShortName": ""
        ])
        namedHeadsignTrip.route = ferryRoute
        #expect(namedHeadsignTrip.routeHeadsign == "Seattle - Bainbridge Island - Bainbridge Terminal")

        let shortRouteBlankHeadsign = try Fixtures.dictionaryToModel(type: Trip.self, dictionary: [
            "id": "short_route_blank_headsign",
            "blockId": "test_block",
            "routeId": "1_10",
            "serviceId": "test_service",
            "tripHeadsign": "",
            "routeShortName": "10"
        ])
        #expect(shortRouteBlankHeadsign.headsign == nil)
        #expect(shortRouteBlankHeadsign.routeHeadsign == "10")

        let shortRouteWhitespaceHeadsign = try Fixtures.dictionaryToModel(type: Trip.self, dictionary: [
            "id": "short_route_whitespace_headsign",
            "blockId": "test_block",
            "routeId": "1_10",
            "serviceId": "test_service",
            "tripHeadsign": "  \n ",
            "routeShortName": " 10 "
        ])
        #expect(shortRouteWhitespaceHeadsign.headsign == nil)
        #expect(shortRouteWhitespaceHeadsign.routeHeadsign == "10")
    }
}

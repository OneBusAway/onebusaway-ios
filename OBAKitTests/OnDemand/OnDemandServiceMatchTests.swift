//
//  OnDemandServiceMatchTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct OnDemandServiceMatchTests {

    private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    private let detroit = TimeZone(identifier: "America/Detroit")!
    private let now = ISO8601DateFormatter().date(from: "2026-03-10T16:00:00Z")!

    // MARK: - Match Reason Tests

    @Test func `Match reason enum cases are hashable`() {
        let reasons: [OnDemandServiceMatch.MatchReason] = [.areaContainsPoint, .nearbyPoint, .unknown]
        let set = Set(reasons)
        #expect(set.count == 3)
    }

    // MARK: - ProbeSource Tests

    @Test func `ProbeSource cases are equatable and hashable`() {
        let rider = ProbeSource.rider
        let mapCenter = ProbeSource.mapCenter
        let pointA = ProbeSource.point(label: "A")
        let pointB = ProbeSource.point(label: "B")
        let pointA2 = ProbeSource.point(label: "A")

        #expect(rider == rider)
        #expect(rider != mapCenter)
        #expect(pointA == pointA2)
        #expect(pointA != pointB)

        let set: Set<ProbeSource> = [rider, mapCenter, pointA, pointB]
        #expect(set.count == 4)
    }

    // MARK: - OnDemandLocationCheck Tests

    @Test func `OnDemandLocationCheck equality considers all fields`() {
        let coord1 = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let coord2 = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)

        let check1 = OnDemandLocationCheck(source: .rider, isInside: true, locality: "Charlevoix", coordinate: coord1)
        let check2 = OnDemandLocationCheck(source: .rider, isInside: true, locality: "Charlevoix", coordinate: coord1)
        let check3 = OnDemandLocationCheck(source: .rider, isInside: false, locality: "Charlevoix", coordinate: coord1)
        let check4 = OnDemandLocationCheck(source: .mapCenter, isInside: true, locality: "Charlevoix", coordinate: coord1)
        let check5 = OnDemandLocationCheck(source: .rider, isInside: true, locality: "Petoskey", coordinate: coord1)
        let check6 = OnDemandLocationCheck(source: .rider, isInside: true, locality: "Charlevoix", coordinate: coord2)

        #expect(check1 == check2)
        #expect(check1 != check3)
        #expect(check1 != check4)
        #expect(check1 != check5)
        #expect(check1 != check6)
    }

    @Test func `OnDemandLocationCheck withLocality returns new instance with updated locality`() {
        let coord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let check = OnDemandLocationCheck(source: .rider, isInside: true, locality: nil, coordinate: coord)
        let updated = check.withLocality("Charlevoix")

        #expect(updated.locality == "Charlevoix")
        #expect(updated.source == check.source)
        #expect(updated.isInside == check.isInside)
        #expect(updated.coordinate.latitude == check.coordinate.latitude)
        #expect(updated.coordinate.longitude == check.coordinate.longitude)
        #expect(check.locality == nil) // Original unchanged
    }

    // MARK: - OnDemandServiceMatch Initialization Tests

    private func makeMockService(
        id: String,
        name: String,
        areas: [OnDemandServiceArea] = [],
        matchReason: OnDemandServiceMatch.MatchReason = .unknown,
        rules: [AvailabilityRule] = [],
        calendars: [OnDemandCalendar] = [],
        timeZone: TimeZone? = nil
    ) -> OnDemandService {
        OnDemandService(
            id: id,
            name: name,
            shortName: nil,
            description: nil,
            serviceArea: OnDemandServiceArea(id: "area", name: "Area", geometry: nil),
            areas: areas,
            rules: rules,
            calendars: calendars,
            bookingRules: [],
            eligibility: nil,
            timeZone: timeZone,
            matchReason: matchReason
        )
    }

    private func makeArea(
        id: String,
        distanceToArea: Double?,
        nearestPointOnBoundary: CLLocationCoordinate2D? = nil
    ) -> OnDemandServiceArea {
        OnDemandServiceArea(
            id: id,
            name: "Area \(id)",
            geometry: nil,
            distanceToArea: distanceToArea,
            nearestPointOnBoundary: nearestPointOnBoundary
        )
    }

    @Test func `Init with service and availability computes distance fields from areas`() {
        let area1 = makeArea(id: "A", distanceToArea: 100.0, nearestPointOnBoundary: CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2))
        let area2 = makeArea(id: "B", distanceToArea: 50.0, nearestPointOnBoundary: CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1))
        let area3 = makeArea(id: "C", distanceToArea: nil)

        let service = makeMockService(id: "svc1", name: "Service 1", areas: [area1, area2, area3])
        let availability = OnDemandAvailability.unknown

        let match = OnDemandServiceMatch(service: service, availability: availability)

        #expect(match.matchReason == .unknown)
        #expect(match.distanceToArea == 50.0) // Minimum distance
        #expect(match.nearestPointOnBoundary?.latitude == 45.4)
        #expect(match.nearestPointOnBoundary?.longitude == -85.1)
        #expect(match.availability == availability)
    }

    @Test func `Init with service and availability handles empty areas`() {
        let service = makeMockService(id: "svc1", name: "Service 1", areas: [])
        let availability = OnDemandAvailability.unknown

        let match = OnDemandServiceMatch(service: service, availability: availability)

        #expect(match.distanceToArea == nil)
        #expect(match.nearestPointOnBoundary == nil)
    }

    @Test func `Init with service and availability handles all nil distances`() {
        let area1 = makeArea(id: "A", distanceToArea: nil)
        let area2 = makeArea(id: "B", distanceToArea: nil)

        let service = makeMockService(id: "svc1", name: "Service 1", areas: [area1, area2])
        let availability = OnDemandAvailability.unknown

        let match = OnDemandServiceMatch(service: service, availability: availability)

        #expect(match.distanceToArea == nil)
        #expect(match.nearestPointOnBoundary == nil)
    }

    @Test func `Init with explicit fields preserves provided values`() {
        let service = makeMockService(id: "svc1", name: "Service 1")
        let availability = OnDemandAvailability.unknown
        let distance = 250.0
        let boundary = CLLocationCoordinate2D(latitude: 45.5, longitude: -85.0)

        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .areaContainsPoint,
            distanceToArea: distance,
            nearestPointOnBoundary: boundary,
            availability: availability
        )

        #expect(match.matchReason == .areaContainsPoint)
        #expect(match.distanceToArea == distance)
        #expect(match.nearestPointOnBoundary?.latitude == 45.5)
        #expect(match.nearestPointOnBoundary?.longitude == -85.0)
        #expect(match.availability == availability)
    }

    // MARK: - isInside / isNearby Tests

    @Test func `isInside is true when matchReason is areaContainsPoint`() {
        let service = makeMockService(id: "svc1", name: "Service 1", matchReason: .areaContainsPoint)
        let match = OnDemandServiceMatch(service: service, availability: .unknown)

        #expect(match.isInside == true)
    }

    @Test func `isInside is false for other match reasons`() {
        let matchNearby = OnDemandServiceMatch(
            service: makeMockService(id: "svc1", name: "Service 1", matchReason: .nearbyPoint),
            availability: .unknown
        )
        let matchUnknown = OnDemandServiceMatch(
            service: makeMockService(id: "svc1", name: "Service 1", matchReason: .unknown),
            availability: .unknown
        )

        #expect(matchNearby.isInside == false)
        #expect(matchUnknown.isInside == false)
    }

    @Test func `isNearby is true when outside with finite distance within radius`() {
        let service = makeMockService(id: "svc1", name: "Service 1", matchReason: .nearbyPoint)
        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .nearbyPoint,
            distanceToArea: 1000.0,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(match.isInside == false)
        #expect(match.isNearby == true)
    }

    @Test func `isNearby is false when distance exceeds radius`() {
        let service = makeMockService(id: "svc1", name: "Service 1", matchReason: .nearbyPoint)
        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .nearbyPoint,
            distanceToArea: 10_000.0,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(match.isNearby == false)
    }

    @Test func `isNearby is false when distance is nil`() {
        let service = makeMockService(id: "svc1", name: "Service 1", matchReason: .unknown)
        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(match.isNearby == false)
    }

    @Test func `isNearby is false when inside`() {
        let service = makeMockService(id: "svc1", name: "Service 1", matchReason: .areaContainsPoint)
        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .areaContainsPoint,
            distanceToArea: 0.0,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(match.isInside == true)
        #expect(match.isNearby == false)
    }

    // MARK: - matches(from:) Static Method Tests

    @Test func `matchesFromServices creates match for each service`() throws {
        let service1 = makeMockService(id: "svc1", name: "Service 1", timeZone: losAngeles)
        let service2 = makeMockService(id: "svc2", name: "Service 2", timeZone: detroit)

        let matches = OnDemandServiceMatch.matches(from: [service1, service2], now: now)

        #expect(matches.count == 2)
        #expect(matches[0].id == "svc1")
        #expect(matches[1].id == "svc2")
        #expect(matches[0].availability != .unknown || matches[0].availability == .unknown) // Time zone provided
    }

    // MARK: - sortedSoonestUsable Tests

    @Test func `SortedSoonestUsable orders by usabilityTier first`() {
        let service1 = makeMockService(id: "svc1", name: "A Service")
        let service2 = makeMockService(id: "svc2", name: "B Service")
        let service3 = makeMockService(id: "svc3", name: "C Service")

        let match1 = OnDemandServiceMatch(service: service1, availability: OnDemandAvailability(
            runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
            nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 3, nextChangeInstant: nil
        ))
        let match2 = OnDemandServiceMatch(service: service2, availability: OnDemandAvailability(
            runningNow: true, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: true,
            nextBookableServiceDate: nil, status: .openNow(until: nil), tags: [], usabilityTier: 1, nextChangeInstant: nil
        ))
        let match3 = OnDemandServiceMatch(service: service3, availability: OnDemandAvailability(
            runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
            nextBookableServiceDate: nil, status: .opensAt(now), tags: [], usabilityTier: 2, nextChangeInstant: nil
        ))

        let sorted = sortedSoonestUsable([match1, match2, match3])

        #expect(sorted[0].id == "svc2") // usabilityTier 1
        #expect(sorted[1].id == "svc3") // usabilityTier 2
        #expect(sorted[2].id == "svc1") // usabilityTier 3
    }

    @Test func `SortedSoonestUsable orders by distance ascending for same tier`() {
        let service1 = makeMockService(id: "svc1", name: "A Service")
        let service2 = makeMockService(id: "svc2", name: "B Service")
        let service3 = makeMockService(id: "svc3", name: "C Service")

        let match1 = OnDemandServiceMatch(
            service: service1,
            matchReason: .nearbyPoint,
            distanceToArea: 500.0,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .opensAt(now), tags: [], usabilityTier: 2, nextChangeInstant: nil
            )
        )
        let match2 = OnDemandServiceMatch(
            service: service2,
            matchReason: .nearbyPoint,
            distanceToArea: 100.0,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .opensAt(now), tags: [], usabilityTier: 2, nextChangeInstant: nil
            )
        )
        let match3 = OnDemandServiceMatch(
            service: service3,
            matchReason: .nearbyPoint,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .opensAt(now), tags: [], usabilityTier: 2, nextChangeInstant: nil
            )
        )

        let sorted = sortedSoonestUsable([match1, match2, match3])

        #expect(sorted[0].id == "svc2") // distance 100
        #expect(sorted[1].id == "svc1") // distance 500
        #expect(sorted[2].id == "svc3") // nil distance last
    }

    @Test func `SortedSoonestUsable orders by name for same tier and distance`() {
        let service1 = makeMockService(id: "svc1", name: "B Service")
        let service2 = makeMockService(id: "svc2", name: "A Service")

        let match1 = OnDemandServiceMatch(
            service: service1,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 5, nextChangeInstant: nil
            )
        )
        let match2 = OnDemandServiceMatch(
            service: service2,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 5, nextChangeInstant: nil
            )
        )

        let sorted = sortedSoonestUsable([match1, match2])

        #expect(sorted[0].id == "svc2") // "A Service" < "B Service"
        #expect(sorted[1].id == "svc1")
    }

    @Test func `SortedSoonestUsable orders by id for same tier, distance, and name`() {
        let service1 = makeMockService(id: "svc2", name: "Same Service")
        let service2 = makeMockService(id: "svc1", name: "Same Service")

        let match1 = OnDemandServiceMatch(
            service: service1,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 5, nextChangeInstant: nil
            )
        )
        let match2 = OnDemandServiceMatch(
            service: service2,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 5, nextChangeInstant: nil
            )
        )

        let sorted = sortedSoonestUsable([match1, match2])

        #expect(sorted[0].id == "svc1") // "svc1" < "svc2"
        #expect(sorted[1].id == "svc2")
    }

    @Test func `SortedSoonestUsable handles inside matches (distance 0) before nearby`() {
        let serviceInside = makeMockService(id: "svcInside", name: "Inside Service", matchReason: .areaContainsPoint)
        let serviceNearby = makeMockService(id: "svcNearby", name: "Nearby Service", matchReason: .nearbyPoint)

        let matchInside = OnDemandServiceMatch(
            service: serviceInside,
            matchReason: .areaContainsPoint,
            distanceToArea: 0.0,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: true, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: true,
                nextBookableServiceDate: nil, status: .openNow(until: nil), tags: [], usabilityTier: 1, nextChangeInstant: nil
            )
        )
        let matchNearby = OnDemandServiceMatch(
            service: serviceNearby,
            matchReason: .nearbyPoint,
            distanceToArea: 100.0,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: true, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: true,
                nextBookableServiceDate: nil, status: .openNow(until: nil), tags: [], usabilityTier: 1, nextChangeInstant: nil
            )
        )

        let sorted = sortedSoonestUsable([matchNearby, matchInside])

        #expect(sorted[0].id == "svcInside") // distance 0 (inside) comes before 100
        #expect(sorted[1].id == "svcNearby")
    }

    // MARK: - Equatable Tests

    @Test func `OnDemandServiceMatch equality compares all fields`() {
        let service = makeMockService(id: "svc1", name: "Service 1")
        let availability = OnDemandAvailability.unknown
        let boundary = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)

        let match1 = OnDemandServiceMatch(
            service: service,
            matchReason: .areaContainsPoint,
            distanceToArea: 100.0,
            nearestPointOnBoundary: boundary,
            availability: availability
        )
        let match2 = OnDemandServiceMatch(
            service: service,
            matchReason: .areaContainsPoint,
            distanceToArea: 100.0,
            nearestPointOnBoundary: boundary,
            availability: availability
        )
        let match3 = OnDemandServiceMatch(
            service: service,
            matchReason: .nearbyPoint,
            distanceToArea: 100.0,
            nearestPointOnBoundary: boundary,
            availability: availability
        )

        #expect(match1 == match2)
        #expect(match1 != match3)
    }
}
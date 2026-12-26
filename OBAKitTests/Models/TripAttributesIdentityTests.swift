//
//  TripAttributesIdentityTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// Covers the identity rule behind the duplicate-Live-Activity guard.
///
/// The guard itself (`Activity.running(matching:)`) can't be unit-tested —
/// ActivityKit's static `activities` isn't injectable — so these tests pin the
/// comparison it delegates to, which is where the actual decision lives.
@MainActor
@Suite(.serialized)
final class TripAttributesIdentityTests {

    private func staticData(
        routeShortName: String = "49",
        routeHeadsign: String = "Downtown",
        stopID: String = "1_75403",
        routeColorHex: String? = nil,
        regionID: Int? = 1,
        tripID: String = "trip_1"
    ) -> TripAttributes.StaticData {
        TripAttributes.StaticData(
            routeShortName: routeShortName,
            routeHeadsign: routeHeadsign,
            stopID: stopID,
            routeColorHex: routeColorHex,
            regionID: regionID,
            tripID: tripID
        )
    }

    @Test func `Matches when stop route and headsign are equal`() {
        #expect(staticData().tracksSameTrip(as: staticData()))
    }

    @Test func `Does not match on different stop`() {
        #expect(!staticData().tracksSameTrip(as: staticData(stopID: "1_99999")))
    }

    @Test func `Does not match on different route`() {
        #expect(!staticData().tracksSameTrip(as: staticData(routeShortName: "8")))
    }

    /// Two directions of the same route at one stop are different trips, so
    /// tracking one must not suppress starting the other.
    @Test func `Does not match on different headsign`() {
        #expect(!staticData().tracksSameTrip(as: staticData(routeHeadsign: "University District")))
    }

    /// Two vehicles on the same route and headsign at one stop are different
    /// trips, so tracking one must not suppress or promote the other (#1334).
    @Test func `Does not match on different trip ID`() {
        #expect(!staticData(tripID: "trip_a").tracksSameTrip(as: staticData(tripID: "trip_b")))
    }

    /// Legacy / bookmark activities without a stored trip ID still compare equal
    /// when both sides are empty.
    @Test func `Matches when both trip IDs are empty`() {
        #expect(staticData(tripID: "").tracksSameTrip(as: staticData(tripID: "")))
    }

    /// Empty tripID is a wildcard so bookmark Track (`""`) reconciles with a
    /// stop-page activity that carries a concrete trip — restoring the
    /// cross-path duplicate guard without pinning bookmark identity.
    @Test func `Matches when only one trip ID is empty`() {
        #expect(staticData(tripID: "").tracksSameTrip(as: staticData(tripID: "trip_a")))
        #expect(staticData(tripID: "trip_a").tracksSameTrip(as: staticData(tripID: "")))
    }

    /// The route colour arrives with the first arrivals payload and is nil until
    /// then. If it were part of identity, a second tap before data loaded would
    /// be treated as a different trip and would start a duplicate — the exact
    /// case the guard exists to prevent.
    @Test func `Matches when only route color differs`() {
        #expect(staticData(routeColorHex: nil).tracksSameTrip(as: staticData(routeColorHex: "FF0000")))
    }

    @Test func `Does not match trips from different regions`() {
        let first = staticData(regionID: 1)
        let other = staticData(regionID: 5)
        #expect(!first.tracksSameTrip(as: other))
        #expect(!other.tracksSameTrip(as: first))
    }

    @Test func `Matches legacy attributes without a region`() {
        let current = staticData(regionID: 1)
        let legacy = staticData(regionID: nil)
        #expect(current.tracksSameTrip(as: legacy))
        #expect(legacy.tracksSameTrip(as: current))
    }

    @Test func `Region zero remains a known region through coding`() throws {
        let tampa = staticData(regionID: 0)
        let current = staticData(regionID: 1)
        let decoded = try JSONDecoder().decode(TripAttributes.StaticData.self, from: JSONEncoder().encode(tampa))
        #expect(decoded.tracksRegion(0))
        #expect(!decoded.tracksRegion(1))
        #expect(!decoded.tracksSameTrip(as: current))
        #expect(!current.tracksSameTrip(as: decoded))
    }

    /// Symmetry is pinned with concrete values in both directions — asserting
    /// the two calls equal each other would also pass if both directions were
    /// wrong in the same way.
    @Test func `Is symmetric`() {
        let a = staticData()
        let b = staticData(routeShortName: "8")
        #expect(!a.tracksSameTrip(as: b))
        #expect(!b.tracksSameTrip(as: a))

        let plain = staticData(routeColorHex: nil)
        let colored = staticData(routeColorHex: "FF0000")
        #expect(plain.tracksSameTrip(as: colored))
        #expect(colored.tracksSameTrip(as: plain))

        let empty = staticData(tripID: "")
        let pinned = staticData(tripID: "trip_a")
        #expect(empty.tracksSameTrip(as: pinned))
        #expect(pinned.tracksSameTrip(as: empty))
    }

    /// Empty headsign is the fallback both start paths use when a bookmark or
    /// departure has none, so it has to compare cleanly rather than being
    /// treated as "unknown, therefore different".
    @Test func `Matches when both headsigns are empty`() {
        #expect(staticData(routeHeadsign: "").tracksSameTrip(as: staticData(routeHeadsign: "")))
    }

    /// A record with no stored headsign ("" after the `tripHeadsign ?? ""`
    /// fallback) is deliberately not treated as the same trip as one with a
    /// specific headsign — that's the boundary of the guard's cross-screen
    /// dedupe, pinned here so it can't change silently.
    @Test func `Does not match when one headsign is empty`() {
        #expect(!staticData(routeHeadsign: "").tracksSameTrip(as: staticData(routeHeadsign: "Downtown")))
    }

    // MARK: - Display name (#2094)

    /// The display name is only what the card shows. A stop-page start fills
    /// it from `routeDisplayName`, a bookmark start can't, so folding it into
    /// identity would let the two paths start duplicate cards for one trip.
    @Test func `Matches when only display name differs`() {
        let fromStopPage = TripAttributes.StaticData(
            routeShortName: "",
            routeDisplayName: "1_100",
            routeHeadsign: "Downtown",
            stopID: "1_75403"
        )
        let fromBookmark = TripAttributes.StaticData(routeShortName: "", routeHeadsign: "Downtown", stopID: "1_75403")
        #expect(fromStopPage.tracksSameTrip(as: fromBookmark))
        #expect(fromBookmark.tracksSameTrip(as: fromStopPage))
    }

    @Test func `Display name defaults to the short name`() {
        #expect(staticData().routeDisplayName == "49")
    }

    /// Activities already running were encoded before the field existed and
    /// must still decode, showing the short name as before.
    @Test func `Decodes static data without a display name`() throws {
        let json = Data(#"{"routeShortName":"49","routeHeadsign":"Downtown","stopID":"1_75403","regionID":1,"tripID":"trip_1"}"#.utf8)
        let decoded = try JSONDecoder().decode(TripAttributes.StaticData.self, from: json)
        #expect(decoded.routeShortName == "49")
        #expect(decoded.routeDisplayName == "49")
    }

    @Test func `Display name survives an encode and decode round trip`() throws {
        let original = TripAttributes.StaticData(
            routeShortName: "",
            routeDisplayName: "Link Light Rail",
            routeHeadsign: "Downtown",
            stopID: "1_75403"
        )
        let decoded = try JSONDecoder().decode(TripAttributes.StaticData.self, from: JSONEncoder().encode(original))
        #expect(decoded.routeShortName == "")
        #expect(decoded.routeDisplayName == "Link Light Rail")
    }
}

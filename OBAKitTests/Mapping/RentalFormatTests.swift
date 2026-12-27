//
//  RentalFormatTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
import OTPKit
@testable import OBAKit

/// The text that sits under a rental pin: battery percent when the feed provides
/// it, remaining range otherwise. On the launch feed `percent` is null fleet-wide
/// while `range` is populated, so the fallback is the common path, not the edge.
@MainActor
@Suite(.serialized)
final class RentalFormatTests {

    @Test func percentIsPreferredOverRange() throws {
        let rental = try RentalFixtures.vehicle(rangeMeters: 5470, batteryPercent: 0.62)
        #expect(RentalFormat.fuelLabelText(for: rental) == "62%")
    }

    @Test func percentRoundsToWholeNumber() throws {
        let rental = try RentalFixtures.vehicle(batteryPercent: 0.626)
        #expect(RentalFormat.fuelLabelText(for: rental) == "63%")
    }

    /// Feeds do send out-of-range values; clamp rather than render "120%".
    @Test func percentAboveOneClampsToHundred() throws {
        let rental = try RentalFixtures.vehicle(batteryPercent: 1.2)
        #expect(RentalFormat.fuelLabelText(for: rental) == "100%")
    }

    /// The detail sheet and the cluster list call `batteryText` directly, not
    /// `fuelLabelText`. A feed value of 1.2 must not render "120%" there either.
    @Test func batteryTextClampsOutOfRangePercent() {
        #expect(RentalFormat.batteryText(1.2) == "100%")
        #expect(RentalFormat.batteryText(-0.1) == "0%")
        #expect(RentalFormat.batteryText(0.62) == "62%")
    }

    @Test func negativePercentClampsToZero() throws {
        let rental = try RentalFixtures.vehicle(batteryPercent: -0.1)
        #expect(RentalFormat.fuelLabelText(for: rental) == "0%")
    }

    @Test func fallsBackToRangeWhenPercentMissing() throws {
        let rental = try RentalFixtures.vehicle(rangeMeters: 5470, batteryPercent: nil)
        let text = RentalFormat.fuelLabelText(for: rental)
        #expect(text != nil)
        #expect(text?.contains("%") == false)
    }

    /// The default `MKDistanceFormatter` style spells the unit out ("3.4 miles"),
    /// which is far too long to sit under a map pin. The abbreviated style is the
    /// whole reason this formatter is separate from the detail sheet's.
    ///
    /// Comparing string contents against hardcoded English words ("miles") passes
    /// vacuously under a non-English host locale, where the spelled-out and
    /// abbreviated forms both differ from those words. Instead, build both styles
    /// from the same (ambient) locale and require the pin label to match the
    /// abbreviated one and differ from the spelled-out one — the second assertion
    /// is the one that actually catches a regression to the shared formatter.
    ///
    /// Metric locales (`en_IN`, `en_GB`, …) render both styles as "5.5 km", so
    /// there the output can't tell them apart and the pin formatter's
    /// configuration is checked instead.
    @Test func rangeFallbackUsesAbbreviatedUnits() throws {
        let rental = try RentalFixtures.vehicle(rangeMeters: 5470, batteryPercent: nil)
        let text = try #require(RentalFormat.fuelLabelText(for: rental))

        let abbreviated = MKDistanceFormatter()
        abbreviated.unitStyle = .abbreviated
        let spelledOut = MKDistanceFormatter()

        let abbreviatedText = abbreviated.string(fromDistance: 5470)
        let spelledOutText = spelledOut.string(fromDistance: 5470)

        #expect(text == abbreviatedText)
        if abbreviatedText != spelledOutText {
            #expect(text != spelledOutText)
        } else {
            #expect(RentalFormat.abbreviatedDistanceFormatter.unitStyle == .abbreviated)
        }
    }

    @Test func noFuelDataYieldsNoLabel() throws {
        let rental = try RentalFixtures.vehicle(rangeMeters: nil, batteryPercent: nil)
        #expect(RentalFormat.fuelLabelText(for: rental) == nil)
    }

    @Test func pedalBikeYieldsNoLabel() throws {
        #expect(RentalFormat.fuelLabelText(for: try RentalFixtures.pedalBike()) == nil)
    }

    /// Stations have no fuel of their own; the docked vehicles do.
    @Test func stationYieldsNoLabel() throws {
        #expect(RentalFormat.fuelLabelText(for: try RentalFixtures.station()) == nil)
    }

    /// The detail sheet's formatter must keep its spelled-out style — this task
    /// adds a formatter rather than mutating the shared one.
    @Test func detailSheetFormatterIsUnchanged() {
        #expect(RentalFormat.distanceFormatter.unitStyle == .default)
        #expect(RentalFormat.abbreviatedDistanceFormatter.unitStyle == .abbreviated)
    }

    // MARK: - Station stock

    /// A scooter-only station was labeled "Bikes"; only a unanimous typed
    /// breakdown earns a specific label.
    @Test func stationStockFollowsTheTypedBreakdown() throws {
        func stock(_ formFactors: [String]?) throws -> RentalFormat.StationStock {
            guard case .station(let station) = try RentalFixtures.station(formFactors: formFactors) else {
                throw CancellationError()
            }
            return RentalFormat.stock(of: station)
        }

        #expect(try stock(["BICYCLE", "CARGO_BICYCLE"]) == .bikes)
        #expect(try stock(["SCOOTER_STANDING", "SCOOTER"]) == .scooters)
        #expect(try stock(["BICYCLE", "SCOOTER"]) == .unknown)
        #expect(try stock(nil) == .unknown)
    }

    @Test func scooterOnlyStationIsNotLabeledBikes() throws {
        guard case .station(let station) = try RentalFixtures.station(formFactors: ["SCOOTER"]) else {
            Issue.record("Expected a station")
            return
        }
        #expect(RentalFormat.stationVehiclesLabel(for: station) == "Scooters")
    }

    // MARK: - Plurals

    /// Both strings go through Localizable.stringsdict, so English gets its singular.
    @Test func countsUseTheirSingularForms() {
        #expect(RentalFormat.stationAvailableText(1) == "1 available")
        #expect(RentalFormat.stationAvailableText(3) == "3 available")

        let user = CLLocation(latitude: 47.6, longitude: -122.3)
        let walk = RentalFormat.walkTimeText(from: user, to: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3001))
        #expect(walk == "1 min walk")
    }

    @Test func `Rental walking estimates follow the selected walking speed`() {
        let user = CLLocation(latitude: 47.6, longitude: -122.3)
        let rental = CLLocationCoordinate2D(latitude: 47.6045, longitude: -122.3)

        #expect(RentalFormat.walkTimeText(from: user, to: rental, walkingSpeed: 0.9) == Strings.minutesWalk(9))
        #expect(RentalFormat.walkTimeText(from: user, to: rental) == Strings.minutesWalk(6))
        #expect(RentalFormat.walkTimeText(from: user, to: rental, walkingSpeed: 1.8) == Strings.minutesWalk(5))
        #expect(RentalFormat.walkTimeText(from: user, to: rental, walkingSpeed: 0) == nil)
    }

    @Test func walkTimeReturnsNilWhenLocationMissingOrBeyondTenKilometers() {
        let coord = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)
        #expect(RentalFormat.walkTimeText(from: nil, to: coord) == nil)

        // Point far beyond 10,000 meters (approx 40 km away)
        let userFar = CLLocation(latitude: 47.25, longitude: -122.44) // Tacoma
        #expect(RentalFormat.walkTimeText(from: userFar, to: coord) == nil)
    }

    @Test func stationStockFallsBackToUnknownWhenVehicleTypesEmpty() throws {
        guard case .station(let station) = try RentalFixtures.station(formFactors: []) else {
            Issue.record("Expected a station")
            return
        }
        #expect(RentalFormat.stock(of: station) == .unknown)
        #expect(RentalFormat.stationVehiclesLabel(for: station) == "Available")
    }

    // MARK: - VoiceOver

    /// "Range 3.4 miles", not "3.4 mi": an abbreviation reads badly aloud.
    @Test func spokenRangeSpellsTheUnitOut() {
        let spoken = RentalFormat.spokenRangeText(5470)
        #expect(spoken == MKDistanceFormatter.fullStyleForTests.string(fromDistance: 5470))
        #expect(spoken != RentalFormat.abbreviatedDistanceFormatter.string(fromDistance: 5470))
    }

    @Test func markerLabelNamesTheFuelFigure() throws {
        let battery = RentalFormat.markerAccessibilityLabel(for: try RentalFixtures.vehicle(rangeMeters: 5470, batteryPercent: 0.62))
        #expect(battery.contains("Battery 62%"))

        let range = RentalFormat.markerAccessibilityLabel(for: try RentalFixtures.vehicle(rangeMeters: 5470))
        #expect(range.contains("Range "))
    }

    @Test func markerLabelSaysNotInService() throws {
        let label = RentalFormat.markerAccessibilityLabel(for: try RentalFixtures.vehicle(operative: false))
        #expect(label.contains("Not in service"))
        #expect(RentalFormat.markerAccessibilityLabel(for: try RentalFixtures.vehicle()).contains("Not in service") == false)
    }

    /// The panel marker used to drop the station count it draws.
    @Test func markerLabelCarriesStationCount() throws {
        let label = RentalFormat.markerAccessibilityLabel(for: try RentalFixtures.station(vehiclesAvailable: 4))
        #expect(label.contains("4 available"))
    }

    @Test func clusterLabelIsPluralized() {
        #expect(RentalFormat.clusterAccessibilityLabel(count: 1) == "1 vehicle here")
        #expect(RentalFormat.clusterAccessibilityLabel(count: 5) == "5 vehicles here")
    }

    // MARK: - Open button

    @Test func knownOperatorPromisesTheAppStoreInItsHint() throws {
        let target = try #require(RentalDeepLink.target(for: try RentalFixtures.vehicle(id: "lime_seattle:abc")))
        let copy = RentalFormat.openButtonCopy(for: target)

        #expect(copy.title == "Open in Lime")
        #expect(copy.hint == "Opens Lime, or its App Store page if it isn't installed.")
    }

    /// No URL host and no bare "app": an unknown operator gets a localized title.
    /// And no App Store promise, because there is no App Store id to keep it.
    @Test func unknownOperatorGetsAGenericTitleAndNoStorePromise() throws {
        let target = try #require(RentalDeepLink.target(for: try RentalFixtures.vehicle(
            id: "x:1",
            networkId: nil,
            rentalUris: ["ios": "https://ride.example/x/1"]
        )))
        let copy = RentalFormat.openButtonCopy(for: target)

        #expect(copy.title == "Open rental app")
        #expect(copy.hint == nil)
    }
}

private extension MKDistanceFormatter {
    static let fullStyleForTests: MKDistanceFormatter = {
        let formatter = MKDistanceFormatter()
        formatter.unitStyle = .full
        return formatter
    }()
}

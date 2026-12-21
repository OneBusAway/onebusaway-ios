//
//  TripFocusMapDisplayModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import SwiftUI
import Testing
@testable import OBAKitCore
@testable import OBAKit

/// What the panel's map draws for an open trip sheet, where its camera goes, and
/// how long the drawing lasts.
@MainActor
@Suite(.serialized)
final class TripFocusMapDisplayModelTests {

    private func owner(tripID: String = "trip_1") throws -> AppSheetRoute {
        .tripDetails(try Fixtures.tripConvertible(tripID: tripID))
    }

    /// Waits for the model to redraw the trip, which builds new lines: it
    /// observes the focus on a later main actor turn, not inside the change.
    /// `drawn` keeps the old line alive, so a new one can't reuse its address.
    private func waitForRedraw(
        of model: TripFocusMapDisplayModel,
        replacing drawn: MKPolyline?,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await poll(
            until: { model.display?.ahead?.core !== drawn },
            "the panel never redrew the trip",
            sourceLocation: sourceLocation
        )
    }

    /// Where the panel's travelled line ends, as a longitude along the fixture's shape.
    private func spentEnd(_ model: TripFocusMapDisplayModel) -> Double? {
        model.display?.spent.map { $0.core.points()[$0.core.pointCount - 1].coordinate.longitude }
    }

    /// A model showing a fresh focus, and the focus, so a test can push values
    /// through it the way the trip page does.
    private func show(
        _ content: TripMapFocus.Content?,
        userLocation: CLLocationCoordinate2D? = nil
    ) throws -> (TripFocusMapDisplayModel, TripMapFocus) {
        let model = TripFocusMapDisplayModel(userLocation: { userLocation })
        let focus = TripMapFocus()
        focus.apply(content)
        model.show(focus: focus, owner: try owner())
        return (model, focus)
    }

    // MARK: - What's drawn

    @Test(arguments: [
        (60, ScheduleStatus.onTime, 1), (89, .onTime, 1), (90, .delayed, 2),
        (116, .delayed, 2), (178, .delayed, 3), (-90, .onTime, -2), (-116, .early, -2)
    ])
    func `Trip delay matches the card at schedule boundaries`(seconds: Int, expected: ScheduleStatus, minutes: Int) throws {
        let scheduled = 1_700_000_000
        let arrival = try Fixtures.arrivalDeparture(scheduledArrival: scheduled, predictedArrival: scheduled + seconds)
        let status = TripStatus(activeTripID: arrival.tripID, isRealTime: true, scheduleDeviation: TimeInterval(seconds))
        let delay = try #require(TripDelay(status: status, thresholds: TripDelayThresholds()))

        #expect(arrival.scheduleStatus == expected)
        #expect(arrival.deviationFromScheduleInMinutes == minutes)
        #expect(delay.label == DepartureStatus(arrivalDeparture: arrival).label)
        #expect(delay.color == (minutes >= 2 ? .systemYellow : .systemGreen))
    }

    @Test func `Custom delay cutoffs change the line but preserve the route identity`() async throws {
        let status = try TripMapFocusFixture.vehicle().updating(isRealTime: true, scheduleDeviation: 240)
        var content = TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.5, vehicle: status)
        content.delay = TripDelay(status: status, thresholds: TripDelayThresholds(yellow: 4, red: 8))
        let (model, focus) = try show(content)
        #expect(model.display?.aheadColor == Color(uiColor: .systemYellow))
        #expect(model.display?.routeColor == Color(uiColor: .systemBlue))

        content.delay = TripDelay(status: status, thresholds: TripDelayThresholds(yellow: 2, red: 4))
        focus.apply(content)
        await poll(until: { model.display?.aheadColor == Color(uiColor: .systemRed) })
    }

    /// The page publishes its focus as soon as it loads, before the trip has: no
    /// shape, no stops, no vehicle. Until there is something to draw, the ambient
    /// stops stay.
    @Test func `A focus with nothing to draw yet keeps the ambient stops until the trip loads`() async throws {
        let (model, focus) = try show(TripMapFocusFixture.content(shape: [], progress: nil))

        #expect(model.display == nil)
        #expect(model.isShowingTrip == false)

        focus.apply(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: nil))

        await poll(until: { model.isShowingTrip })
    }

    @Test func `A trip in progress draws both halves, its stops and its vehicle, and hides the ambient stops`() throws {
        let coordinate = CLLocationCoordinate2D(latitude: 47, longitude: -122)
        let (model, _) = try show(TripMapFocusFixture.content(
            shape: TripMapFocusFixture.shape(),
            progress: 0.5,
            stops: [
                TripMapFocusFixture.row(0, stopID: "A", coordinate: coordinate, isPassed: true),
                TripMapFocusFixture.row(1, stopID: "B", coordinate: coordinate, isPassed: true, isVehicleHere: true),
                TripMapFocusFixture.row(2, stopID: "C", coordinate: coordinate, isUserStop: true)
            ],
            vehicle: try TripMapFocusFixture.vehicle()
        ))

        let display = try #require(model.display)
        #expect(model.isShowingTrip)
        #expect(display.spent != nil)
        #expect(display.ahead != nil)
        #expect(model.vehicle != nil)
        #expect(display.stops.map(\.id) == ["0-A", "1-B", "2-C"])
        // The stop the bus is at isn't behind it yet, as on the map tab.
        #expect(display.stops.map(\.isPassed) == [true, false, false])
        #expect(display.stops.map(\.isUserStop) == [false, false, true])
    }

    /// No reported progress is not zero progress: nothing is known to have been
    /// travelled, so none of the line is drawn as travelled.
    @Test func `A trip with no reported progress draws its whole shape as ahead`() throws {
        let (model, _) = try show(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: nil))

        let display = try #require(model.display)
        #expect(display.spent == nil)
        #expect(display.ahead?.core.pointCount == 5)
    }

    @Test func `Direction arrows run only along the part still ahead`() throws {
        let line = TripMapFocusFixture.shape()
        let (model, _) = try show(TripMapFocusFixture.content(shape: line, progress: 0.5))

        let arrows = try #require(model.display).arrows
        #expect(!arrows.isEmpty)
        #expect(arrows.allSatisfy { $0.coordinate.longitude > line[2].longitude })
    }

    @Test func `A stop with no location is skipped rather than faked`() throws {
        let (model, _) = try show(TripMapFocusFixture.content(
            shape: TripMapFocusFixture.shape(),
            progress: 0.5,
            stops: [
                TripMapFocusFixture.row(0, stopID: "A", coordinate: CLLocationCoordinate2D(latitude: 47, longitude: -122)),
                TripMapFocusFixture.row(1, stopID: "B", coordinate: nil)
            ]
        ))

        #expect(try #require(model.display).stops.map(\.id) == ["0-A"])
    }

    // MARK: - Camera

    @Test func `The first draw frames the bus and the rider together`() throws {
        let status = try TripMapFocusFixture.vehicle()
        let rider = CLLocationCoordinate2D(
            latitude: status.coordinate.latitude + 0.01,
            longitude: status.coordinate.longitude
        )

        let (model, _) = try show(
            TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.5, vehicle: status),
            userLocation: rider
        )

        let rect = try #require(model.cameraTarget).rect
        #expect(rect.contains(MKMapPoint(status.coordinate)))
        #expect(rect.contains(MKMapPoint(rider)))
    }

    /// Framing is once per trip. The position refreshes every 30s, and a camera
    /// that re-framed on each tick would snatch the map back from a rider who had
    /// panned away.
    @Test func `A refresh doesn't frame the camera again`() async throws {
        let vehicle = try TripMapFocusFixture.vehicle()
        let (model, focus) = try show(
            TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.5, vehicle: vehicle)
        )
        #expect(model.cameraTarget != nil)
        model.consumeCameraTarget()
        let drawn = model.display?.ahead?.core

        focus.apply(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.6, vehicle: vehicle))
        await waitForRedraw(of: model, replacing: drawn)

        #expect(model.cameraTarget == nil)
        #expect(model.isShowingTrip)
    }

    /// The page hands its focus over every time it appears, including on the way
    /// back from a schedule or alarm sheet it presented. That mustn't start over.
    @Test func `The page reappearing doesn't frame the camera again`() throws {
        let (model, focus) = try show(TripMapFocusFixture.content(
            shape: TripMapFocusFixture.shape(),
            progress: 0.5,
            vehicle: try TripMapFocusFixture.vehicle()
        ))
        model.consumeCameraTarget()

        model.show(focus: focus, owner: try owner())

        #expect(model.cameraTarget == nil)
        #expect(model.isShowingTrip)
    }

    // MARK: - Lifetime

    /// A drag-down, Back and `popToRoot` all take the route off the stack, which
    /// is the signal the panel relies on to end the drawing.
    @Test func `The drawing ends when its trip sheet leaves the stack`() throws {
        let (model, _) = try show(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.5))
        #expect(model.isShowingTrip)

        model.clearIfOwnerAbsent(from: [.home])

        #expect(model.display == nil)
        #expect(model.isShowingTrip == false)
    }

    /// A stop opened from the trip stacks above it. The trip is still open
    /// underneath, so it stays drawn.
    @Test func `The drawing stays while its trip sheet is anywhere on the stack`() throws {
        let (model, focus) = try show(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.5))
        let trip = try owner()

        // Kept alive as the open page would keep it, so the stack alone decides.
        withExtendedLifetime(focus) {
            model.clearIfOwnerAbsent(from: [.home, trip, .stopDetails(stopID: "1_75403")])

            #expect(model.isShowingTrip)
        }
    }

    /// A Stop sheet's trip goes on top of what's open, so a second trip can open
    /// over the first through one of its stops. Closing the second goes back to
    /// drawing the first, whose sheet is uncovered but never appears again to say so.
    @Test func `Closing a trip opened over another goes back to drawing the first`() throws {
        let coordinate = CLLocationCoordinate2D(latitude: 47, longitude: -122)
        let (model, firstFocus) = try show(TripMapFocusFixture.content(
            shape: TripMapFocusFixture.shape(),
            progress: 0.5,
            stops: [TripMapFocusFixture.row(0, stopID: "A", coordinate: coordinate)]
        ))
        model.consumeCameraTarget()
        let first = try owner()
        let second = try owner(tripID: "trip_2")
        let secondFocus = TripMapFocus()
        secondFocus.apply(TripMapFocusFixture.content(tripID: "trip_2", shape: TripMapFocusFixture.shape(), progress: 0.5))

        // The first page is still open under the second, so its focus is alive.
        withExtendedLifetime(firstFocus) {
            model.show(focus: secondFocus, owner: second)
            #expect(model.owner == second)
            #expect(model.display?.stops.isEmpty == true)
            // A different trip frames the camera for itself.
            #expect(model.cameraTarget != nil)

            model.clearIfOwnerAbsent(from: [.home, first, .stopDetails(stopID: "1_75403")])

            #expect(model.owner == first)
            #expect(model.display?.stops.map(\.id) == ["0-A"])
        }
    }

    /// A trip whose page is gone can't send another update, so its entry goes even
    /// while its route is still on the stack, and nothing is left drawn from it.
    @Test func `A trip whose page has gone stops being drawn`() throws {
        let (model, _) = try show(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.5))
        let trip = try owner()
        #expect(model.isShowingTrip)

        model.clearIfOwnerAbsent(from: [.home, trip])

        #expect(model.owner == nil)
        #expect(model.isShowingTrip == false)
    }

    @Test func `A cleared drawing stops listening to the page`() async throws {
        let (model, focus) = try show(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.5))

        model.clear()
        focus.apply(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.6))
        // Nothing should arrive, so there is nothing to wait for. A few turns give
        // a change that does arrive the time to show; too few could only let one
        // through, never fail this test when it holds.
        for _ in 0..<5 { await Task { @MainActor in }.value }

        #expect(model.display == nil)
    }

    // MARK: - Estimated position

    private let alongShape = CLLocationCoordinate2D(latitude: 47, longitude: -121.975)

    @Test func `An estimate moves the vehicle`() async throws {
        let (model, focus) = try show(TripMapFocusFixture.content(
            shape: TripMapFocusFixture.shape(), progress: 0.2, vehicle: try TripMapFocusFixture.vehicle()
        ))

        focus.applyVehicleEstimate(TripMapFocusFixture.estimate(at: alongShape, progress: 0.21, shouldSnap: false))

        await poll(until: { model.vehicle?.coordinate.longitude == alongShape.longitude })
        expectClose(model.vehicle?.orientation, 0, within: 0.001)
    }

    @Test func `Without an estimate the vehicle is where the feed says`() async throws {
        let status = try TripMapFocusFixture.vehicle()
        let (model, focus) = try show(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.2, vehicle: status))
        focus.applyVehicleEstimate(TripMapFocusFixture.estimate(at: alongShape))
        await poll(until: { model.vehicle?.coordinate.longitude == alongShape.longitude })

        focus.applyVehicleEstimate(nil)
        await poll(until: { model.vehicle?.coordinate.longitude == status.coordinate.longitude })

        #expect(model.vehicle?.coordinate.latitude == status.coordinate.latitude)
        #expect(model.vehicle?.staleness == .live)
    }

    @Test func `A poll does not move an estimated vehicle back`() async throws {
        let status = try TripMapFocusFixture.vehicle()
        let (model, focus) = try show(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.2, vehicle: status))
        focus.applyVehicleEstimate(TripMapFocusFixture.estimate(at: alongShape))
        await poll(until: { model.vehicle?.coordinate.longitude == alongShape.longitude })
        let drawn = model.display?.ahead?.core

        focus.apply(TripMapFocusFixture.content(shape: TripMapFocusFixture.shape(), progress: 0.25, vehicle: status))
        await waitForRedraw(of: model, replacing: drawn)

        #expect(model.vehicle?.coordinate.longitude == alongShape.longitude)
    }

    /// The colored line never trails behind the marker.
    @Test func `Every tick re-splits the panel's line at the marker`() async throws {
        let (model, focus) = try show(TripMapFocusFixture.content(
            shape: TripMapFocusFixture.shape(), progress: 0.2, vehicle: try TripMapFocusFixture.vehicle()
        ))

        focus.applyVehicleEstimate(TripMapFocusFixture.estimate(at: alongShape, progress: 0.6))
        await poll(until: { spentEnd(model).map { abs($0 - (-121.976)) < 0.0005 } ?? false })

        focus.applyVehicleEstimate(TripMapFocusFixture.estimate(at: alongShape, progress: 0.7, shouldSnap: false))
        await poll(until: { spentEnd(model).map { abs($0 - (-121.972)) < 0.0005 } ?? false })
    }

    @Test func `The debug overlay marks the reported fix and the server's position beside an estimate`() async throws {
        let status = try TripMapFocusFixture.vehicle()
        let (model, focus) = try show(TripMapFocusFixture.content(
            shape: TripMapFocusFixture.shape(), progress: 0.2, vehicle: status, showsReportedPositions: true
        ))
        #expect(model.reportedPositions.isEmpty)

        focus.applyVehicleEstimate(TripMapFocusFixture.estimate(at: alongShape))

        await poll(until: { model.reportedPositions.map(\.kind) == [.lastKnownLocation, .serverPosition] })

        focus.applyVehicleEstimate(nil)
        await poll(until: { model.reportedPositions.isEmpty })
    }

    @Test func `Showing a focus that is already estimating places the vehicle and reported positions from its estimate`() throws {
        let status = try TripMapFocusFixture.vehicle()
        let rider = CLLocationCoordinate2D(
            latitude: alongShape.latitude + 0.005,
            longitude: alongShape.longitude
        )
        let focus = TripMapFocus()
        focus.apply(TripMapFocusFixture.content(
            shape: TripMapFocusFixture.shape(),
            progress: 0.2,
            vehicle: status,
            showsReportedPositions: true
        ))
        focus.applyVehicleEstimate(TripMapFocusFixture.estimate(at: alongShape, progress: 0.6, mode: .frozen))

        let model = TripFocusMapDisplayModel(userLocation: { rider })
        model.show(focus: focus, owner: try owner())

        #expect(model.vehicle?.coordinate.latitude == alongShape.latitude)
        #expect(model.vehicle?.coordinate.longitude == alongShape.longitude)
        #expect(model.vehicle?.staleness == .frozen)
        #expect(model.reportedPositions.map(\.kind) == [.lastKnownLocation, .serverPosition])

        let rect = try #require(model.cameraTarget).rect
        #expect(rect.contains(MKMapPoint(alongShape)))
        #expect(rect.contains(MKMapPoint(rider)))
        #expect(!rect.contains(MKMapPoint(status.coordinate)))
    }

    @Test func `Returning to an estimating trip after popping a second trip restores its estimated vehicle position`() throws {
        let status = try TripMapFocusFixture.vehicle()
        let (model, firstFocus) = try show(TripMapFocusFixture.content(
            tripID: "trip_1",
            shape: TripMapFocusFixture.shape(),
            progress: 0.2,
            vehicle: status,
            showsReportedPositions: true
        ))
        firstFocus.applyVehicleEstimate(TripMapFocusFixture.estimate(at: alongShape, progress: 0.6, mode: .frozen))

        let first = try owner(tripID: "trip_1")
        let second = try owner(tripID: "trip_2")
        let secondFocus = TripMapFocus()
        secondFocus.apply(TripMapFocusFixture.content(tripID: "trip_2", shape: TripMapFocusFixture.shape(), progress: 0.5))

        withExtendedLifetime(firstFocus) {
            model.show(focus: secondFocus, owner: second)
            model.clearIfOwnerAbsent(from: [.home, first])

            #expect(model.owner == first)
            #expect(model.vehicle?.coordinate.latitude == alongShape.latitude)
            #expect(model.vehicle?.coordinate.longitude == alongShape.longitude)
            #expect(model.vehicle?.staleness == .frozen)
            #expect(model.reportedPositions.map(\.kind) == [.lastKnownLocation, .serverPosition])
        }
    }
}


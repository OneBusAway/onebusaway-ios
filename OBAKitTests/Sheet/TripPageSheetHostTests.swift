//
//  TripPageSheetHostTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore
@testable import OBAKit

/// The wiring of the map panel's trip sheet, driven through the representable's
/// `makeTripPage` seam, as `MoreSheetHostTests` does for its host.
@Suite(.serialized)
final class TripPageSheetHostTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test @MainActor
    func `Make trip page builds the page for the route's trip`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let convertible = try Fixtures.tripConvertible(tripID: "trip_42")

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: convertible,
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { _ in },
            onClose: {}
        )

        #expect(page.viewModel.tripConvertible === convertible)
        #expect(page.application === application)
    }

    @Test @MainActor
    func `Make trip page hands the page the host's map focus handler`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var reported: [TripMapFocus?] = []

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(),
            onMapFocusChanged: { reported.append($0) },
            onSelectStop: { _, _ in },
            onSelectTrip: { _ in },
            onClose: {}
        )
        page.onMapFocusChanged?(page.mapFocus)

        #expect(reported.count == 1)
        #expect(reported.first.flatMap { $0 } === page.mapFocus)
    }

    @Test @MainActor
    func `Make trip page hands the page the host's close`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var closeCount = 0

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(),
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { _ in },
            onClose: { closeCount += 1 }
        )
        page.onClose?()

        #expect(closeCount == 1)
    }

    /// Driven through the page's own stop action, so it also covers the page
    /// consulting the hook. If the page stopped, the tap would reach
    /// `ViewRouter.navigate(to:from:)`, which asserts a navigation stack this sheet
    /// doesn't have: that regression crashes the run rather than failing a test,
    /// which is why this is kept apart from the others.
    @Test @MainActor
    func `A tapped stop goes to the host`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var selectedStopIDs: [StopID] = []

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(),
            onMapFocusChanged: { _ in },
            onSelectStop: { stopID, _ in selectedStopIDs.append(stopID) },
            onSelectTrip: { _ in },
            onClose: {}
        )
        page.rootView.actions.onSelectStop(TripStopListModel.Row(
            id: "4-1_75403",
            stopID: "1_75403",
            name: "Stop 4",
            coordinate: nil,
            date: nil,
            isPassed: false,
            isVehicleHere: false,
            isUserStop: false,
            isTerminal: false
        ))

        #expect(selectedStopIDs == ["1_75403"])
    }

    /// What the trip starts or continues as. Driven through the page's
    /// `openTrip`, so it also covers the page consulting the hook. Without it the
    /// page would look for a navigation stack this sheet doesn't have and assert,
    /// which, like the stop test above, crashes the run rather than failing a test.
    @Test @MainActor
    func `A trip the page opens goes to the host`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var opened: [TripConvertible] = []

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(tripID: "trip_42"),
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { opened.append($0) },
            onClose: {}
        )
        page.openTrip(try Fixtures.tripConvertible(tripID: "trip_43"))

        // By ID: a failing expectation describes its operands, and describing this
        // fixture's departure, which has no references loaded, traps.
        #expect(opened.map(\.tripID) == ["trip_43"])
    }

    /// The host gets the transfer context the pushed stop would, built from the
    /// row the rider tapped. The rows make the trip a loop that calls at 1_75403
    /// twice, so each visit has to carry its own arrival time rather than the
    /// stop's first. The departure is loaded with its references because the
    /// context reads its route's short name.
    @Test @MainActor
    func `A tapped stop hands the host the transfer context for that visit`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var contexts: [TransferContext?] = []
        let firstVisit = Date(timeIntervalSince1970: 1_700_000_600)
        let secondVisit = Date(timeIntervalSince1970: 1_700_003_000)

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: TripConvertible(arrivalDeparture: try Fixtures.loadRESTAPIPayload(
                type: ArrivalDeparture.self,
                fileName: "arrival-and-departure-for-stop-1_11420.json"
            )),
            onMapFocusChanged: { _ in },
            onSelectStop: { _, context in contexts.append(context) },
            onSelectTrip: { _ in },
            onClose: {}
        )
        page.rootView.actions.onSelectStop(Self.row(sequence: 8, stopID: "1_75403", date: secondVisit))
        page.rootView.actions.onSelectStop(Self.row(sequence: 4, stopID: "1_75403", date: firstVisit))

        #expect(contexts.map { $0?.arrivalTime } == [secondVisit, firstVisit])
        #expect(contexts.map { $0?.fromTripID } == ["1_40989208", "1_40989208"])
    }

    private static func row(sequence: Int, stopID: StopID, date: Date) -> TripStopListModel.Row {
        TripStopListModel.Row(
            id: "\(sequence)-\(stopID)",
            stopID: stopID,
            name: "Stop \(sequence)",
            coordinate: nil,
            date: date,
            isPassed: false,
            isVehicleHere: false,
            isUserStop: false,
            isTerminal: false
        )
    }

    /// A shared trip link names where the sharer steps off (#449), and the sheet
    /// has to hand it to the page as `TripViewController` gets it in classic.
    @Test @MainActor
    func `Make trip page hands the page a shared destination`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(),
            destinationStopID: "1_999",
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { _ in },
            onClose: {}
        )

        #expect(page.viewModel.destinationStopID == "1_999")
    }

    /// A sheet over a sheet sends the page under it no `viewWillDisappear`, so
    /// its refresh used to run on unseen, under every stop and trip above it.
    @Test @MainActor
    func `A covered trip page stops refreshing`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(),
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { _ in },
            onClose: {}
        )

        page.setCoveredBySheet(true)
        #expect(page.isCoveredBySheet)
        #expect(!page.viewModel.isLoading)

        page.setCoveredBySheet(false)
        #expect(!page.isCoveredBySheet)
    }

    @Test @MainActor
    func `Repeated back action calls host close repeatedly`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var closeCount = 0

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(),
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { _ in },
            onClose: { closeCount += 1 }
        )

        page.rootView.actions.onBack()
        page.rootView.actions.onBack()
        page.rootView.actions.onBack()

        #expect(closeCount == 3)
    }

    @Test @MainActor
    func `Back action after nested stop selection continues to route to host close`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var selectedStops: [StopID] = []
        var closeCount = 0

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: TripConvertible(arrivalDeparture: try Fixtures.loadRESTAPIPayload(
                type: ArrivalDeparture.self,
                fileName: "arrival-and-departure-for-stop-1_11420.json"
            )),
            onMapFocusChanged: { _ in },
            onSelectStop: { stopID, _ in selectedStops.append(stopID) },
            onSelectTrip: { _ in },
            onClose: { closeCount += 1 }
        )

        page.rootView.actions.onSelectStop(Self.row(sequence: 1, stopID: "1_75403", date: Date()))
        #expect(selectedStops == ["1_75403"])

        page.rootView.actions.onBack()
        #expect(closeCount == 1)
    }

    @Test @MainActor
    func `Back action after adjacent trip selection continues to route to host close`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var selectedTrips: [TripConvertible] = []
        var closeCount = 0

        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(tripID: "trip_1"),
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { selectedTrips.append($0) },
            onClose: { closeCount += 1 }
        )

        page.openTrip(try Fixtures.tripConvertible(tripID: "trip_2"))
        #expect(selectedTrips.map(\.tripID) == ["trip_2"])

        page.rootView.actions.onBack()
        #expect(closeCount == 1)
    }

    @Test @MainActor
    func `Sheet host trip page back behavior is dismiss with xmark glyph`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let page = TripPageSheetHost.makeTripPage(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(),
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { _ in },
            onClose: {}
        )

        #expect(page.backBehavior == .dismiss)
        #expect(page.backBehavior.systemImage == "xmark")
        #expect(page.backBehavior.accessibilityLabel(originTitle: "Downtown") == Strings.close)
    }
}

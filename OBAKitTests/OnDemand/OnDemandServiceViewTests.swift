//
//  OnDemandServiceViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_cast

@MainActor
@Suite(.serialized)
final class OnDemandServiceViewTests: OBATestCase {

    private func alexandria() throws -> OnDemandService {
        try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: Fixtures.loadData(file: "ondemand_service_alexandria.json")).entry
    }

    /// The Alexandria service with each `references[referenceKey]` element
    /// rewritten by `transform`.
    private func alexandria(rewriting referenceKey: String, _ transform: @escaping (inout [String: Any]) -> Void) throws -> OnDemandService {
        let data = Fixtures.loadData(file: "ondemand_service_alexandria.json")
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var body = try #require(json["data"] as? [String: Any])
        var references = try #require(body["references"] as? [String: Any])
        let elements = try #require(references[referenceKey] as? [[String: Any]])
        references[referenceKey] = elements.map { element in
            var rewritten = element
            transform(&rewritten)
            return rewritten
        }
        body["references"] = references
        json["data"] = body
        return try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: JSONSerialization.data(withJSONObject: json)).entry
    }

    /// Alexandria with an agency zone identifier Foundation can't resolve.
    private func alexandriaWithUnknownTimeZone() throws -> OnDemandService {
        let service = try alexandria(rewriting: "agencies") { $0["timezone"] = "Nowhere/Unknown" }
        #expect(service.timeZone == nil)
        return service
    }

    private func charlevoixFerry() throws -> OnDemandService {
        let list = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[OnDemandService]>.self, from: Fixtures.loadData(file: "ondemand_services_for_agency_charlevoix.json")).list
        return list.first { $0.id == "CC_CC3" }!
    }

    private var now: Date { ISO8601DateFormatter().date(from: "2026-03-10T23:00:00Z")! }

    private func instant(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func charlevoix(_ id: String, rewriting transform: ((inout [String: Any]) -> Void)? = nil) throws -> OnDemandService {
        let data = Fixtures.loadData(file: "ondemand_services_for_agency_charlevoix.json")
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        transform?(&json)
        let list = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[OnDemandService]>.self, from: JSONSerialization.data(withJSONObject: json)).list
        return try #require(list.first { $0.id == id })
    }

    private func makeView(_ service: OnDemandService, timeZone: TimeZone?? = nil, now: Date? = nil, locationCheck: OnDemandLocationCheck? = nil) -> OnDemandServiceView {
        let zone: TimeZone? = timeZone ?? service.timeZone
        let clock = now ?? self.now
        let summary = OnDemandServiceSummary(service: service, timeZone: zone, now: clock, locale: Locale(identifier: "en_US"))
        let availability = OnDemandAvailability.evaluate(service: service, timeZone: zone, now: clock)
        return OnDemandServiceView(service: service, summary: summary, availability: availability, locationCheck: locationCheck, now: clock, onOpenURL: { _ in })
    }

    private let charlevoixPoint = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)

    /// `DateFormatter` inserts a narrow no-break space (U+202F) before AM/PM
    /// on this OS; normalise it as `OnDemandZoneCardTests` does.
    private func normalizeSpaces(_ string: String?) -> String? {
        string?.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// The `.short` time style and the `j` date template follow the device's
    /// 12/24-hour preference even when the formatter's locale is pinned to
    /// `en_US` (a simulator or phone set to "24-Hour Time", for one). So the
    /// same instant renders as "4:40 PM" on one machine and "16:40" on another;
    /// a test that hard-codes either only passes on the machine that matches.
    /// Pass both renderings of the expected text.
    private func matches(_ text: String?, twelveHour: String, twentyFourHour: String) -> Bool {
        guard let text = normalizeSpaces(text) else { return false }
        return text == twelveHour || text == twentyFourHour
    }

    /// Whether `text` mentions 5 PM — "5:00 PM" or "17:00" depending on the
    /// device's 12/24-hour preference (see `matches`).
    private func mentionsFivePM(_ text: String?) -> Bool {
        guard let text = normalizeSpaces(text) else { return false }
        return text.contains("5:00 PM") || text.contains("17:00")
    }

    @Test func `MKPolygon carries interior rings`() throws {
        let json = """
        {"id":"x","name":null,"description":null,"bbox":[0,0,10,10],
         "geometry":{"type":"Polygon","coordinates":[[[0,0],[10,0],[10,10],[0,10],[0,0]],[[4,4],[6,4],[6,6],[4,6],[4,4]]]}}
        """
        let area = try JSONDecoder().decode(ServiceArea.self, from: Data(json.utf8))
        let polygons = area.mkPolygons
        #expect(polygons.count == 1)
        #expect(polygons[0].pointCount == 5)
        #expect(polygons[0].interiorPolygons?.count == 1)
        #expect(polygons[0].interiorPolygons?.first?.pointCount == 5)
    }

    @Test func `Area without geometry yields no polygons`() throws {
        let area = try JSONDecoder().decode(ServiceArea.self, from: Data("{\"id\":\"x\",\"bbox\":[0,0,1,1]}".utf8))
        #expect(area.mkPolygons.isEmpty)
    }

    @Test func `Service with polygons shows the map section`() throws {
        let view = makeView(try alexandria())
        #expect(view.showsMap)
        #expect(view.bookingLineText?.contains("Mar 11") == true)
    }

    @Test func `Service with no polygons renders no map section`() throws {
        let view = makeView(try charlevoixFerry(), timeZone: .some(nil))
        #expect(!view.showsMap)
        #expect(view.bookingLineText == nil, "no zone → unknown line → no deadline line")
        #expect(view.summary.phoneNumber == "(231) 547-7244")
        #expect(view.infoURL == URL(string: "https://ccttransit.routematch.com/customer/"))
    }

    @Test func `Area whose only ring is degenerate renders no map section`() throws {
        let service = try alexandria(rewriting: "serviceAreas") {
            $0["geometry"] = ["type": "Polygon", "coordinates": [[[-77.05, 38.8], [-77.04, 38.81]]]]
        }
        #expect(service.areas.first?.hasGeometry == true, "the ring decodes; only MapKit can't draw it")
        let view = makeView(service)
        #expect(!view.showsMap)
    }

    @Test func `Booking line templates cover every case`() {
        #expect(OnDemandServiceView.bookingLineText(for: .bookBy(deadline: "D", travelDate: "T")) == String(format: Strings.onDemandBookByFormat, "D", "T"))
        #expect(OnDemandServiceView.bookingLineText(for: .opensAt("O")) == String(format: Strings.onDemandBookingOpensFormat, "O"))
        #expect(OnDemandServiceView.bookingLineText(for: .noNoticeRequired) == Strings.onDemandNoNoticeRequired)
        #expect(OnDemandServiceView.bookingLineText(for: .closed) == Strings.onDemandBookingClosed)
        #expect(OnDemandServiceView.bookingLineText(for: .unknown) == nil)
    }

    @Test func `Hosting controller titles itself with the service name`() throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let controller = OnDemandServiceViewController(application: application, service: try alexandria())
        #expect(controller.title == "DOT Paratransit")
    }

    @Test func `Hosting controller keeps contact details when the agency time zone is unknown`() throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let controller = OnDemandServiceViewController(application: application, service: try alexandriaWithUnknownTimeZone())
        let summary = controller.rootView.summary
        #expect(summary.bookingLine == .unknown)
        #expect(summary.phoneNumber == "703-746-5222")
        #expect(summary.bookingURL?.host() == "spare-rider-alexandriadot-production.vercel.app")
        #expect(controller.rootView.primaryContact == .call(phone: "703-746-5222", url: try #require(summary.phoneURL)))
    }

    // MARK: - Geometry from the probe (dock, bar, picker)

    /// The point probe asks for `geometryDetail=none`, so its services carry
    /// areas without rings.
    private func alexandriaFromProbe() throws -> OnDemandService {
        let service = try alexandria(rewriting: "serviceAreas") { $0.removeValue(forKey: "geometry") }
        #expect(service.areas.allSatisfy { $0.mkPolygons.isEmpty })
        return service
    }

    private func makeApplication() -> Application {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        return buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
    }

    @Test func `A page opened from the dock draws the geometry the probe cached`() throws {
        let full = try alexandria().areas
        let geometry = OnDemandDetailGeometry(cached: full) {
            Issue.record("cached geometry must not be fetched again")
            return []
        }
        let controller = OnDemandServiceViewController(application: makeApplication(), service: try alexandriaFromProbe(), geometry: geometry)

        #expect(controller.rootView.showsMap)
        #expect(controller.geometryTask == nil)
    }

    @Test func `With nothing cached the page fetches the full geometry itself`() async throws {
        let full = try alexandria().areas
        var fetches = 0
        let geometry = OnDemandDetailGeometry(cached: nil) {
            fetches += 1
            return full
        }
        let controller = OnDemandServiceViewController(application: makeApplication(), service: try alexandriaFromProbe(), geometry: geometry)
        #expect(!controller.rootView.showsMap)

        await controller.geometryTask?.value

        #expect(fetches == 1)
        #expect(controller.rootView.showsMap)
        #expect(controller.rootView.bookingLineText != nil, "the rebuilt page keeps its summary")
    }

    @Test func `A service with its own geometry never fetches`() throws {
        let geometry = OnDemandDetailGeometry(cached: nil) {
            Issue.record("a pin's service already has its polygons")
            return []
        }
        let controller = OnDemandServiceViewController(application: makeApplication(), service: try alexandria(), geometry: geometry)

        #expect(controller.rootView.showsMap)
        #expect(controller.geometryTask == nil)
    }

    // MARK: - Refreshing the booking line

    /// Alexandria's calendars cut to end on Wed 2026-03-11, so once Tuesday's
    /// 17:00 cutoff passes no service day is left to book.
    private func alexandriaEndingWednesday() throws -> OnDemandService {
        try alexandria(rewriting: "calendars") { $0["endDate"] = "2026-03-11" }
    }

    private func makeController(service: OnDemandService, clock: SendableBox<Date>) -> OnDemandServiceViewController {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        return OnDemandServiceViewController(application: application, service: service, now: { clock.value })
    }

    /// A rider who calls and comes back after the cutoff must not still see
    /// "Book by today at 5:00 PM".
    @Test func `Refreshing past the cutoff replaces the book-by line`() async throws {
        let clock = SendableBox(now)
        let controller = makeController(service: try alexandriaEndingWednesday(), clock: clock)
        #expect(mentionsFivePM(controller.rootView.bookingLineText), "\(String(describing: controller.rootView.bookingLineText))")

        // 2026-03-10 17:30 in Los Angeles.
        clock.value = ISO8601DateFormatter().date(from: "2026-03-11T00:30:00Z")!
        controller.refreshSummary()
        await controller.summaryBuildTask?.value

        #expect(controller.rootView.bookingLineText == Strings.onDemandBookingClosed)
    }

    @Test func `Returning to the foreground refreshes the booking line`() async throws {
        let clock = SendableBox(now)
        let controller = makeController(service: try alexandriaEndingWednesday(), clock: clock)
        let window = UIWindow()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }

        clock.value = ISO8601DateFormatter().date(from: "2026-03-11T00:30:00Z")!
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await controller.summaryBuildTask?.value

        #expect(controller.rootView.bookingLineText == Strings.onDemandBookingClosed)
    }

    /// A page that isn't on screen catches up in `viewWillAppear` instead.
    @Test func `Returning to the foreground leaves an off-screen page alone`() throws {
        let clock = SendableBox(now)
        let controller = makeController(service: try alexandriaEndingWednesday(), clock: clock)
        let bookByLine = controller.rootView.bookingLineText

        clock.value = ISO8601DateFormatter().date(from: "2026-03-11T00:30:00Z")!
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)

        #expect(controller.summaryBuildTask == nil)
        #expect(controller.rootView.bookingLineText == bookByLine)
    }

    /// Only the newest rebuild lands, whichever finishes first.
    @Test func `A superseded rebuild never replaces a newer one`() async throws {
        let clock = SendableBox(ISO8601DateFormatter().date(from: "2026-03-11T00:30:00Z")!)
        let controller = makeController(service: try alexandriaEndingWednesday(), clock: clock)
        controller.refreshSummary()
        let staleBuild = try #require(controller.summaryBuildTask)

        clock.value = now
        controller.refreshSummary()
        await staleBuild.value
        await controller.summaryBuildTask?.value

        #expect(staleBuild.isCancelled)
        #expect(mentionsFivePM(controller.rootView.bookingLineText), "\(String(describing: controller.rootView.bookingLineText))")
    }

    /// The one-shot timer fires at the earliest instant the line can change.
    @Test func `The next change instant is the shown cutoff`() throws {
        let clock = SendableBox(now)
        let controller = makeController(service: try alexandriaEndingWednesday(), clock: clock)

        // Tuesday 17:00 in Los Angeles (PDT).
        #expect(controller.rootView.summary.nextChangeInstant == ISO8601DateFormatter().date(from: "2026-03-11T00:00:00Z"))
    }

    /// A page left open overnight must not keep saying "tomorrow" once
    /// tomorrow has become today.
    @Test func `Refreshing past agency midnight updates the relative day`() async throws {
        // Mon 2026-03-09 23:30 in Los Angeles; Wednesday's ride is booked by Tue 17:00.
        let clock = SendableBox(ISO8601DateFormatter().date(from: "2026-03-10T06:30:00Z")!)
        let controller = makeController(service: try alexandria(), clock: clock)
        let beforeMidnight = try #require(controller.rootView.bookingLineText)
        // Tue 00:00 PDT comes before the 17:00 cutoff, so midnight is the boundary.
        let midnight = try #require(ISO8601DateFormatter().date(from: "2026-03-10T07:00:00Z"))
        #expect(controller.rootView.summary.nextChangeInstant == midnight)

        clock.value = midnight.addingTimeInterval(30 * 60)
        controller.refreshSummary()
        await controller.summaryBuildTask?.value

        let afterMidnight = try #require(controller.rootView.bookingLineText)
        #expect(afterMidnight != beforeMidnight, "the deadline moved from tomorrow to today")
        #expect(mentionsFivePM(afterMidnight), "\(afterMidnight)")
    }

    // MARK: - Header card (spec 3.6 item 1)

    /// Tuesday 12:00 EDT: CC1 is open now → tier 1, status line, no promoted row.
    @Test func `Tier one shows the status line in the header and no promoted deadline`() throws {
        let view = makeView(try charlevoix("CC_CC1"), now: instant("2026-03-10T16:00:00Z"))
        #expect(view.tags == [.sameDayBooking])
        #expect(
            matches(view.statusLineText, twelveHour: "Open now · until 4:40 PM", twentyFourHour: "Open now · until 16:40"),
            "\(String(describing: view.statusLineText))"
        )
        #expect(view.promotedDeadlineText == nil)
        guard case .call(let phone, _) = view.primaryContact else {
            Issue.record("expected a call pill, got \(String(describing: view.primaryContact))")
            return
        }
        #expect(phone == "(231) 582-6900")
    }

    @Test func `Tier two shows the opens line`() throws {
        let view = makeView(try charlevoix("CC_CC1"), now: instant("2026-03-10T07:00:00Z")) // 03:00 EDT
        #expect(view.statusLineText?.hasPrefix("Opens ") == true, "\(view.statusLineText ?? "nil")")
        #expect(view.promotedDeadlineText == nil)
    }

    @Test func `Tier three promotes the booking deadline instead of a status line`() throws {
        let view = makeView(try alexandria())
        #expect(view.tags == [.advanceBooking])
        #expect(view.statusLineText == nil)
        #expect(view.promotedDeadlineText == view.bookingLineText)
        #expect(view.promotedDeadlineText?.contains("Mar 11") == true)
    }

    /// Alexandria as a 09:00–17:00 service with no pickup booking rule.
    private func alexandriaNoNotice() throws -> OnDemandService {
        let data = Fixtures.loadData(file: "ondemand_service_alexandria.json")
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var body = try #require(json["data"] as? [String: Any])
        var entry = try #require(body["entry"] as? [String: Any])
        let rules = try #require(entry["rules"] as? [[String: Any]])
        entry["rules"] = rules.map { rule in
            var rule = rule
            rule["pickupBookingRuleId"] = NSNull()
            rule["startPickupTime"] = "09:00:00"
            rule["endPickupTime"] = "17:00:00"
            return rule
        }
        body["entry"] = entry
        json["data"] = body
        return try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: JSONSerialization.data(withJSONObject: json)).entry
    }

    /// Tuesday 18:00 PDT, after the last pickup: tier 3 with no deadline, so
    /// the header keeps tomorrow's opening instead of promoting "no notice".
    @Test func `Tier three with no notice needed shows the next opening`() throws {
        let view = makeView(try alexandriaNoNotice(), now: instant("2026-03-11T01:00:00Z"))
        #expect(view.availability.usabilityTier == OnDemandAvailability.advanceTier)
        #expect(view.availability.nextBookableServiceDate == ServiceDate("2026-03-11")!)
        #expect(
            matches(view.statusLineText, twelveHour: "Opens tomorrow at 9:00 AM", twentyFourHour: "Opens tomorrow at 09:00"),
            "\(String(describing: view.statusLineText))"
        )
        #expect(view.promotedDeadlineText == nil)
        #expect(view.bookingLineText == Strings.onDemandNoNoticeRequired)
    }

    @Test func `A closed service shows Closed and an unknown one shows nothing`() throws {
        let closed = makeView(try charlevoix("CC_CC1") { json in
            self.rewriteReferences(&json, "calendars") { $0["endDate"] = "2026-03-01" }
        }, now: instant("2026-03-10T16:00:00Z"))
        #expect(closed.statusLineText == Strings.onDemandStatusClosed)

        let unknown = makeView(try alexandriaWithUnknownTimeZone())
        #expect(unknown.statusLineText == nil)
        #expect(unknown.promotedDeadlineText == nil)
        #expect(unknown.tags.isEmpty)
    }

    // MARK: - Location row (item 3)

    @Test func `Location row copy follows the probe source and side`() throws {
        let service = try charlevoix("CC_CC1")
        func text(_ source: ProbeSource, inside: Bool, locality: String? = nil) -> (String?, String?) {
            let view = makeView(service, locationCheck: OnDemandLocationCheck(source: source, isInside: inside, locality: locality, coordinate: charlevoixPoint))
            return (view.locationRowText, view.locationRowSubtext)
        }
        #expect(text(.rider, inside: true, locality: "Boyne City") == (Strings.onDemandDetailLocationInside, "Pickups available in Boyne City"))
        #expect(text(.rider, inside: false, locality: "Boyne City") == (Strings.onDemandDetailLocationOutside, nil))
        #expect(text(.mapCenter, inside: true) == (Strings.onDemandDetailCenterInside, nil))
        #expect(text(.mapCenter, inside: false) == (Strings.onDemandDetailCenterOutside, nil))
        #expect(text(.point(label: nil), inside: true) == (Strings.onDemandDetailPointInside, nil))
        #expect(text(.point(label: nil), inside: false) == (Strings.onDemandDetailPointOutside, nil))
        #expect(makeView(service).locationRowText == nil, "no probe, no row")
    }

    // MARK: - Where (item 5)

    @Test func `Where appears only for zone-to-zone or multi-area services`() throws {
        #expect(makeView(try charlevoix("CC_CC1")).whereRows == nil)

        let medical = makeView(try charlevoix("CC_CC2_med"), locationCheck: OnDemandLocationCheck(source: .rider, isInside: true, locality: nil, coordinate: charlevoixPoint))
        let rows = try #require(medical.whereRows)
        #expect(rows.serviceArea == String(format: Strings.onDemandDetailIncludesLocationFormat, OnDemandCopy.zoneCount(3)), "unnamed areas fall back to the count; the rider is inside")
        #expect(rows.dropOff != nil)

        let mapCentre = makeView(try charlevoix("CC_CC2_med"), locationCheck: OnDemandLocationCheck(source: .mapCenter, isInside: true, locality: nil, coordinate: charlevoixPoint))
        #expect(mapCentre.whereRows?.serviceArea == OnDemandCopy.zoneCount(3), "only the rider source says includes your location")
    }

    // MARK: - When (item 6)

    @Test func `When merges rules with equal hours into weekday ranges`() throws {
        // Split CC1 into a Mon–Fri rule and a Sat rule with the same hours.
        let split = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            body["list"] = (body["list"] as! [[String: Any]]).map { service in
                guard service["id"] as? String == "CC_CC1" else { return service }
                var service = service
                var weekdays = (service["rules"] as! [[String: Any]])[0]
                var saturday = weekdays
                weekdays["calendarIds"] = ["CC_mon-tues-wed-thurs-fri"]
                saturday["calendarIds"] = ["CC_sat"]
                service["rules"] = [weekdays, saturday]
                return service
            }
            json["data"] = body
        }
        let view = makeView(split)
        #expect(view.whenRows.count == 1)
        #expect(view.whenRows[0].days == "Mon–Sat")
        #expect(view.whenRows[0].hours?.contains("7:20") == true)
    }

    @Test func `Weekdays without service get a No service row`() throws {
        #expect(makeView(try charlevoix("CC_CC1")).noServiceDays == "Sun")
        let weekdaysOnly = try charlevoix("CC_CC1") { json in
            self.rewriteRules(&json) { $0["calendarIds"] = ["CC_mon-tues-wed-thurs-fri"] }
        }
        #expect(makeView(weekdaysOnly).noServiceDays == "Sat–Sun")
        #expect(makeView(try charlevoix("CC_CC3")).noServiceDays == nil, "seven-day service")
    }

    @Test func `The booking office calendar does not add ride days`() throws {
        let weekdaysOnly = try charlevoix("CC_CC1") { json in
            self.rewriteRules(&json) { $0["calendarIds"] = ["CC_mon-tues-wed-thurs-fri"] }
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["bookingRules"] = (references["bookingRules"] as! [[String: Any]]).map { rule in
                guard rule["id"] as? String == "CC_booking_rule_CC1" else { return rule }
                var rule = rule
                rule["bookingType"] = 2
                rule["priorNoticeLastDay"] = 1
                rule["priorNoticeLastTime"] = "16:00:00"
                rule["priorNoticeCalendarId"] = "CC_mon-tues-wed-thurs-fri-sat-sun"
                return rule
            }
            body["references"] = references
            json["data"] = body
        }

        #expect(weekdaysOnly.calendars.count == 2, "the notice calendar still resolves")
        #expect(makeView(weekdaysOnly).noServiceDays == "Sat–Sun")
    }

    // MARK: - How to book (item 7)

    @Test func `More information is hidden when it equals the service url`() throws {
        #expect(makeView(try alexandria()).infoURL == URL(string: "https://www.alexandriava.gov/Paratransit"))
        let sameURL = try alexandriaWithURL("https://www.alexandriava.gov/Paratransit")
        #expect(makeView(sameURL).infoURL == nil)
        #expect(makeView(sameURL).service.url == URL(string: "https://www.alexandriava.gov/Paratransit"), "the agency website row still shows it")
    }

    private func alexandriaWithURL(_ url: String) throws -> OnDemandService {
        let data = Fixtures.loadData(file: "ondemand_service_alexandria.json")
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var body = try #require(json["data"] as? [String: Any])
        var entry = try #require(body["entry"] as? [String: Any])
        entry["url"] = url
        body["entry"] = entry
        json["data"] = body
        return try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: JSONSerialization.data(withJSONObject: json)).entry
    }

    private func rewriteReferences(_ json: inout [String: Any], _ key: String, _ transform: (inout [String: Any]) -> Void) {
        var body = json["data"] as! [String: Any]
        var references = body["references"] as! [String: Any]
        references[key] = (references[key] as! [[String: Any]]).map { element in
            var element = element
            transform(&element)
            return element
        }
        body["references"] = references
        json["data"] = body
    }

    private func rewriteRules(_ json: inout [String: Any], _ transform: (inout [String: Any]) -> Void) {
        var body = json["data"] as! [String: Any]
        body["list"] = (body["list"] as! [[String: Any]]).map { service in
            var service = service
            service["rules"] = (service["rules"] as! [[String: Any]]).map { rule in
                var rule = rule
                transform(&rule)
                return rule
            }
            return service
        }
        json["data"] = body
    }

    @Test func `Footnotes show every booking message verbatim`() throws {
        let view = makeView(try alexandria())
        #expect(view.footnotes.count == 1)
        #expect(view.footnotes[0].hasPrefix("DOT is the City of Alexandria's paratransit program"))
    }

    @Test func `Hosting controller carries the location check into the view`() throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let check = OnDemandLocationCheck(source: .rider, isInside: true, locality: "Boyne City", coordinate: charlevoixPoint)
        let controller = OnDemandServiceViewController(application: application, service: try charlevoix("CC_CC1"), locationCheck: check, now: { self.instant("2026-03-10T16:00:00Z") })
        #expect(controller.rootView.locationRowText == Strings.onDemandDetailLocationInside)
        #expect(
            matches(controller.rootView.statusLineText, twelveHour: "Open now · until 4:40 PM", twentyFourHour: "Open now · until 16:40"),
            "\(String(describing: controller.rootView.statusLineText))"
        )
    }

    // MARK: - Dismissal (spec 2.3, ruling F15)

    /// Appearance callbacks only run in a window with a real scene.
    private func withSceneWindow(_ root: UIViewController, _ body: () async throws -> Void) async throws {
        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = root
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer {
            root.presentedViewController?.dismiss(animated: false)
            window.rootViewController = nil
            window.isHidden = true
        }
        try await body()
    }

    private func makeDetail(countingDismissalsIn counter: SendableBox<Int>) throws -> OnDemandServiceViewController {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let detail = OnDemandServiceViewController(application: application, service: try alexandria())
        detail.onDismiss = { counter.value += 1 }
        return detail
    }

    @Test func `Popping the page reports its dismissal, covering it does not`() async throws {
        let dismissals = SendableBox(0)
        let detail = try makeDetail(countingDismissalsIn: dismissals)
        let navigation = UINavigationController(rootViewController: UIViewController())
        try await withSceneWindow(navigation) {
            navigation.pushViewController(detail, animated: false)
            await poll(until: { detail.viewIfLoaded?.window != nil }, "the detail appears")
            let cover = UIViewController()
            navigation.pushViewController(cover, animated: false)
            await poll(until: { detail.viewIfLoaded?.window == nil }, "the cover hides the detail")
            navigation.popViewController(animated: false)
            await poll(until: { detail.viewIfLoaded?.window != nil }, "the detail reappears")
            #expect(dismissals.value == 0, "a page pushed over the detail and popped back keeps the highlight")

            navigation.popViewController(animated: false)
            await poll(until: { dismissals.value > 0 }, "popping reports the dismissal")
            #expect(dismissals.value == 1)
        }
    }

    @Test func `Dismissing the presented page reports its dismissal`() async throws {
        let dismissals = SendableBox(0)
        let detail = try makeDetail(countingDismissalsIn: dismissals)
        let host = UIViewController()
        try await withSceneWindow(host) {
            await withCheckedContinuation { continuation in
                host.present(detail, animated: false) {
                    continuation.resume()
                }
            }
            #expect(dismissals.value == 0)

            await withCheckedContinuation { continuation in
                detail.dismiss(animated: false) {
                    continuation.resume()
                }
            }
            await poll(until: { dismissals.value > 0 }, "dismissing reports the dismissal")
            #expect(dismissals.value == 1)
        }
    }

    @Test func `Upcoming booking windows pair each rule with its own booking rule and render rows`() throws {
        let service = try alexandria()
        let view = makeView(service, now: now)
        let rows = view.upcomingWindowRows
        #expect(!rows.isEmpty)
        #expect(rows.count <= 3)

        // When time zone is unknown, windows cannot be placed on a timeline.
        let noZoneService = try alexandriaWithUnknownTimeZone()
        let noZoneView = makeView(noZoneService, timeZone: .some(nil), now: now)
        #expect(noZoneView.upcomingServiceWindows(now: now).isEmpty)
        #expect(noZoneView.upcomingWindowRows.isEmpty)
    }

    @Test func `Upcoming booking windows fail closed when any rule references a missing booking rule`() throws {
        let data = Fixtures.loadData(file: "ondemand_service_alexandria.json")
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var body = try #require(json["data"] as? [String: Any])
        var entry = try #require(body["entry"] as? [String: Any])
        var rules = try #require(entry["rules"] as? [[String: Any]])
        var danglingRule = try #require(rules.first)
        danglingRule["pickupBookingRuleId"] = "missing_booking_rule"
        rules.append(danglingRule)
        entry["rules"] = rules
        body["entry"] = entry
        json["data"] = body

        let service = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: JSONSerialization.data(withJSONObject: json)).entry
        let view = makeView(service, now: now)
        #expect(view.upcomingServiceWindows(now: now).isEmpty)
        #expect(view.upcomingWindowRows.isEmpty)
    }

    @Test func `No-notice service after today's last pickup marks today closed in upcoming rows`() throws {
        let data = Fixtures.loadData(file: "ondemand_service_alexandria.json")
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var body = try #require(json["data"] as? [String: Any])
        var entry = try #require(body["entry"] as? [String: Any])
        let rules = try #require(entry["rules"] as? [[String: Any]])
        entry["rules"] = rules.map { rule in
            var updated = rule
            updated["pickupBookingRuleId"] = NSNull()
            updated["dropOffBookingRuleId"] = NSNull()
            updated["startPickupTime"] = "09:00:00"
            updated["endPickupTime"] = "17:00:00"
            return updated
        }
        body["entry"] = entry
        json["data"] = body

        let service = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: JSONSerialization.data(withJSONObject: json)).entry
        // Tuesday 18:00 PDT (2026-03-11T01:00:00Z): after today's 17:00 last pickup.
        let afterCutoff = instant("2026-03-11T01:00:00Z")
        let view = makeView(service, now: afterCutoff)
        let rows = view.upcomingWindowRows
        #expect(rows.count >= 2)
        #expect(rows[0].isOpen == false)
        #expect(rows[0].statusText == Strings.onDemandWindowClosed)
        #expect(rows[1].isOpen == true)
        #expect(rows[1].statusText == Strings.onDemandNoNoticeRequired)
    }

    @Test func `Multi-rule service merges upcoming rows across Mon-Sat and Sunday rules on Friday evening`() throws {
        let service = try alexandria()
        // Friday 2026-03-13 19:00 PDT (2026-03-14T02:00:00Z): Mon-Sat rule's Friday and Saturday are closed
        // (cutoffs Thu/Fri 17:00), while the separate Sunday-only rule's Sunday is open (cutoff Sat 17:00).
        let fridayEvening = instant("2026-03-14T02:00:00Z")
        let view = makeView(service, now: fridayEvening)

        // Summary's booking line names Sunday Mar 15; upcomingWindowRows must include that Sunday row.
        #expect(view.bookingLineText?.contains("Mar 15") == true)

        let windows = view.upcomingServiceWindows(now: fridayEvening, limit: 4)
        #expect(windows.map(\.date) == [
            ServiceDate(year: 2026, month: 3, day: 13),
            ServiceDate(year: 2026, month: 3, day: 14),
            ServiceDate(year: 2026, month: 3, day: 15),
            ServiceDate(year: 2026, month: 3, day: 16),
        ])
        #expect(windows[0].evaluation.state == .closedForDate)
        #expect(windows[1].evaluation.state == .closedForDate)
        #expect(windows[2].evaluation.state == .open)
        #expect(windows[3].evaluation.state == .open)

        let rows = view.upcomingWindowRows
        #expect(rows.map(\.id) == [
            ServiceDate(year: 2026, month: 3, day: 13),
            ServiceDate(year: 2026, month: 3, day: 14),
            ServiceDate(year: 2026, month: 3, day: 15),
        ])
        #expect(rows[0].statusText == Strings.onDemandWindowClosed)
        #expect(rows[1].statusText == Strings.onDemandWindowClosed)
        #expect(rows[2].isOpen == true)
        #expect(mentionsFivePM(rows[2].statusText))
    }

    @Test func `Overlapping rules on the same service date prefer the open evaluation over closed`() throws {
        let data = Fixtures.loadData(file: "ondemand_service_alexandria.json")
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var body = try #require(json["data"] as? [String: Any])
        var entry = try #require(body["entry"] as? [String: Any])
        var references = try #require(body["references"] as? [String: Any])

        // Rule 1 uses 1-day prior notice (today is closed); Rule 2 uses real-time (type 0, today is open).
        var bookingRules = try #require(references["bookingRules"] as? [[String: Any]])
        var ruleTemplate = try #require(bookingRules.first)
        ruleTemplate["id"] = "realtime_rule"
        ruleTemplate["bookingType"] = 0
        ruleTemplate["priorNoticeLastDay"] = NSNull()
        ruleTemplate["priorNoticeLastTime"] = NSNull()
        ruleTemplate["priorNoticeStartDay"] = NSNull()
        ruleTemplate["priorNoticeStartTime"] = NSNull()
        bookingRules.append(ruleTemplate)
        references["bookingRules"] = bookingRules
        body["references"] = references

        var rules = try #require(entry["rules"] as? [[String: Any]])
        var secondRule = try #require(rules.first)
        secondRule["pickupBookingRuleId"] = "realtime_rule"
        secondRule["dropOffBookingRuleId"] = "realtime_rule"
        rules = [try #require(rules.first), secondRule]
        entry["rules"] = rules
        body["entry"] = entry
        json["data"] = body

        let service = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: JSONSerialization.data(withJSONObject: json)).entry
        let fridayAfternoon = instant("2026-03-13T18:00:00Z")
        let view = makeView(service, now: fridayAfternoon)
        let windows = view.upcomingServiceWindows(now: fridayAfternoon, limit: 3)
        #expect(windows.first?.date == ServiceDate(year: 2026, month: 3, day: 13))
        #expect(windows.first?.evaluation.state == .open)
    }

    @Test func `Overlapping open rules on the same service date keep the earliest cutoff matching the booking line`() throws {
        let data = Fixtures.loadData(file: "ondemand_service_alexandria.json")
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var body = try #require(json["data"] as? [String: Any])
        var entry = try #require(body["entry"] as? [String: Any])
        var references = try #require(body["references"] as? [String: Any])

        // Rule 1 (later cutoff): same-day 10:00 AM cutoff (priorNoticeLastDay = 0, priorNoticeLastTime = 10:00).
        // Rule 2 (earlier cutoff): prior-day 5:00 PM cutoff (priorNoticeLastDay = 1, priorNoticeLastTime = 17:00).
        // Put the later-cutoff rule first so winning cannot depend on array order.
        var bookingRules = try #require(references["bookingRules"] as? [[String: Any]])
        var sameDayMorningRule = try #require(bookingRules.first)
        sameDayMorningRule["id"] = "same_day_10am_rule"
        sameDayMorningRule["bookingType"] = 2
        sameDayMorningRule["priorNoticeLastDay"] = 0
        sameDayMorningRule["priorNoticeLastTime"] = "10:00:00"
        sameDayMorningRule["priorNoticeStartDay"] = 14
        sameDayMorningRule["priorNoticeStartTime"] = "00:00:00"
        bookingRules.append(sameDayMorningRule)
        references["bookingRules"] = bookingRules
        body["references"] = references

        let baseRules = try #require(entry["rules"] as? [[String: Any]])
        let priorDayFivePMRule = try #require(baseRules.first)
        var laterRule = priorDayFivePMRule
        laterRule["pickupBookingRuleId"] = "same_day_10am_rule"
        laterRule["dropOffBookingRuleId"] = "same_day_10am_rule"
        var noNoticeRule = priorDayFivePMRule
        noNoticeRule["pickupBookingRuleId"] = NSNull()
        noNoticeRule["dropOffBookingRuleId"] = NSNull()
        entry["rules"] = [noNoticeRule, laterRule, priorDayFivePMRule]
        body["entry"] = entry

        var calendars = try #require(references["calendars"] as? [[String: Any]])
        calendars = calendars.map { cal in
            var updated = cal
            updated["startDate"] = "2026-03-12"
            return updated
        }
        references["calendars"] = calendars
        body["references"] = references
        json["data"] = body

        let thuStartService = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: JSONSerialization.data(withJSONObject: json)).entry
        // Wednesday 2026-03-11 11:00 PDT (18:00Z): Thu 2026-03-12 is open on all 3 rules; earliest cutoff is Wed 17:00 (5:00 PM).
        let wednesdayLateMorning = instant("2026-03-11T18:00:00Z")
        let view = makeView(thuStartService, now: wednesdayLateMorning)

        #expect(mentionsFivePM(view.bookingLineText))

        let windows = view.upcomingServiceWindows(now: wednesdayLateMorning, limit: 3)
        let thu = ServiceDate(year: 2026, month: 3, day: 12)
        #expect(windows.first?.date == thu)
        #expect(windows.first?.evaluation.state == .open)
        // Wed 2026-03-11 17:00 PDT = 2026-03-12T00:00:00Z
        #expect(windows.first?.evaluation.cutoffInstant == instant("2026-03-12T00:00:00Z"))

        let rows = view.upcomingWindowRows
        #expect(rows.first?.id == thu)
        #expect(mentionsFivePM(rows.first?.statusText))
    }
}

// swiftlint:enable force_cast

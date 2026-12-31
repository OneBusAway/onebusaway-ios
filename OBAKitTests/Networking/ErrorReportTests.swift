//
//  ErrorReportTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class ErrorReportTests {

    private let base = "https://api.pugetsound.onebusaway.org/api/where"

    private func response(_ path: String, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "\(base)/\(path)?key=SECRET&app_uid=abc")!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    private func report(_ error: Error, region: String? = "Puget Sound", cellularRestricted: Bool = false) -> ErrorReport {
        ErrorReport(
            error: error,
            regionName: region,
            isCellularDataRestricted: cellularRestricted,
            date: Date(timeIntervalSince1970: 1_792_280_292),
            appVersion: "25.4.1",
            systemVersion: "26.1",
            deviceModel: "iPhone16,1",
            reference: "7F3K-Q2"
        )
    }

    // MARK: - Subjects

    @Test func `Subject comes from the endpoint`() {
        let cases: [(String, ErrorReport.Subject)] = [
            ("arrivals-and-departures-for-stop/1_20170.json", .arrivalTimes),
            ("stop/1_20170.json", .arrivalTimes),
            ("trip-details/1_871781411.json", .livePosition),
            ("trip-for-vehicle/1_1234.json", .livePosition),
            ("schedule-for-stop/1_20170.json", .schedule),
            ("stops-for-location.json", .nearbyStops),
            ("stops-for-route/1_100275.json", .routeMap),
            ("shape/1_abc.json", .routeMap),
            ("search/stop.json", .searchResults),
            ("regions/1/ghost_bus_reports", .ghostBusReport),
            ("current-time.json", .unknown)
        ]
        for (path, expected) in cases {
            #expect(ErrorReport.Subject(url: URL(string: "\(base)/\(path)")) == expected, "\(path)")
        }
        #expect(ErrorReport.Subject(url: nil) == .unknown)
    }

    // MARK: - Causes

    /// The screenshot in #1582: a 429 used to read "The server encountered an
    /// error … status code 429" with the URL pasted in.
    @Test func `429 is rate limited with rider-facing copy`() {
        let report = report(APIError.requestFailure(response("trip-details/1_871781411.json", status: 429)))
        #expect(report.cause == .rateLimited)
        #expect(report.title == "Couldn't load live position")
        #expect(report.summary.hasSuffix("is busy."))
        #expect(report.errorCode == "429 Too Many Requests (rateLimited)")
        #expect(report.action == .details)
    }

    @Test func `404 on a trip means the trip ended`() {
        let report = report(APIError.requestNotFound(response("trip-details/1_1.json", status: 404)))
        #expect(report.cause == .tripNotFound)
        #expect(report.summary == "This trip has ended.")
    }

    @Test func `404 on a stop means it's not in service`() {
        let report = report(APIError.requestNotFound(response("arrivals-and-departures-for-stop/1_1.json", status: 404)))
        #expect(report.cause == .stopNotFound)
    }

    /// A rider can still have a route the agency has since dropped, saved or in
    /// Shortcuts. `shape` shares the subject, but a missing line isn't a missing route.
    @Test func `404 on a route means the agency dropped it, but not on a shape`() {
        let route = report(APIError.requestNotFound(response("stops-for-route/1_1.json", status: 404)))
        #expect(route.cause == .routeNotFound)
        #expect(route.title == "Couldn't load the route map")
        #expect(route.summary == "The agency no longer lists this route.")

        let shape = report(APIError.requestNotFound(response("shape/1_1.json", status: 404)))
        #expect(shape.cause == .notFound)
    }

    @Test func `500 names the region`() {
        let report = report(APIError.requestFailure(response("stops-for-location.json", status: 500)))
        #expect(report.cause == .serverError)
        #expect(report.title == "Couldn't load nearby stops")
        #expect(report.summary == "The Puget Sound server hit a problem.")
    }

    @Test func `401 is reported as authentication`() {
        let report = report(APIError.requestFailure(response("stops-for-location.json", status: 401)))
        #expect(report.cause == .authentication)
        #expect(!report.cause.isRiderActionable)
        #expect(report.summary == "The server didn't accept this app's request.")
        #expect(report.explanation.contains("contact support"))
    }

    /// A failed ghost bus report is something the rider sent, not something the
    /// app loaded (#1596).
    @Test func `Ghost bus report failure says the report didn't send`() {
        let report = report(APIError.requestFailure(response("regions/1/ghost_bus_reports", status: 500)))
        #expect(report.cause == .serverError)
        #expect(report.title == "Couldn't send your report")
    }

    @Test func `Timeout is unreachable and keeps the failing URL`() {
        let url = URL(string: "\(base)/stops-for-route/1_100275.json?key=SECRET")!
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [NSURLErrorFailingURLErrorKey: url])
        let report = report(error)
        #expect(report.cause == .serverUnavailable)
        #expect(report.title == "Couldn't load the route map")
        #expect(report.errorCode == "NSURLErrorDomain -1001 (serverUnavailable)")
    }

    /// A timeout that was classified before it got here must not report an
    /// HTTP 408 the server never sent (#1733).
    @Test func `Already-classified timeout reports the URL error, not a 408`() {
        let url = URL(string: "\(base)/stops-for-route/1_100275.json?key=SECRET")!
        let timeout = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [NSURLErrorFailingURLErrorKey: url])
        let classified = ErrorClassifier.classify(timeout, regionName: "Puget Sound")
        let report = report(classified)
        #expect(report.cause == .serverUnavailable)
        #expect(report.errorCode == "NSURLErrorDomain -1001 (serverUnavailable)")
        #expect(report.requestURL == URL(string: "\(base)/stops-for-route/1_100275.json"))
        #expect(report.title == "Couldn't load the route map")
    }

    /// With no region name the classifier leaves a timeout as a network
    /// failure. The phone is online, so it mustn't read "You're offline".
    @Test func `Timeout without a region is not offline`() {
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        let report = report(error, region: nil)
        #expect(report.cause == .serverUnavailable)
        #expect(!report.cause.isRiderActionable)
    }

    @Test func `Decoding error names the case`() {
        let context = DecodingError.Context(codingPath: [], debugDescription: "missing")
        let report = report(DecodingError.keyNotFound(AnyKey("id"), context))
        #expect(report.cause == .invalidResponseData)
        #expect(report.errorCode == "DecodingError.keyNotFound")
    }

    /// Its own message is untranslated developer English ("Failed to parse
    /// GTFS-Realtime Protobuf message…"), with or without a region.
    @Test(arguments: ["Puget Sound", nil])
    func `An unusable realtime feed reads as unreadable data`(region: String?) {
        let error = GTFSRealtimeError.emptyData
        let report = report(error, region: region)
        #expect(report.cause == .invalidResponseData)
        #expect(report.explanation != error.errorDescription)
        #expect(report.summary != error.errorDescription)
        #expect(ErrorClassifier.category(for: error) == .decoding)
        // Screens that classify without building a report show this message.
        #expect(ErrorClassifier.classify(error, regionName: region).localizedDescription != error.localizedDescription)
    }

    // MARK: - Follow-ups from #1589

    /// The URL rides along without changing what callers match on.
    @Test func `A decoding error tagged with its request URL keeps its case and path`() throws {
        let url = try #require(URL(string: "\(base)/stop/1_20170.json?key=SECRET"))
        let original = DecodingError.keyNotFound(AnyKey("tripId"), DecodingError.Context(codingPath: [AnyKey("data")], debugDescription: "missing"))

        let tagged = original.withRequestURL(url)

        guard case .keyNotFound(let key, let context) = tagged else {
            Issue.record("Expected keyNotFound, got \(tagged)")
            return
        }
        #expect(key.stringValue == "tripId")
        #expect(context.codingPath.map(\.stringValue) == ["data"])
        #expect(context.debugDescription == "missing")
        #expect(report(tagged).requestURL?.absoluteString == "\(base)/stop/1_20170.json")
        #expect(report(tagged).errorCode == "DecodingError.keyNotFound")
    }

    @Test func `A caller's subject wins over the one the URL gives`() throws {
        let error = APIError.requestFailure(response("arrivals-and-departures-for-stop/1_20170.json", status: 500))
        let alertsURL = try #require(URL(string: "https://onebusaway.co/api/v1/regions/1/alerts.pb"))
        let alertsResponse = try #require(HTTPURLResponse(url: alertsURL, statusCode: 500, httpVersion: nil, headerFields: nil))
        let alertsTitle = report(APIError.requestFailure(alertsResponse)).title

        let given = ErrorReport(
            error: error, regionName: "Puget Sound", subject: .serviceAlerts,
            systemVersion: "26.1", deviceModel: "iPhone16,1"
        )

        #expect(given.title == alertsTitle)
        #expect(report(error).title != alertsTitle, "Premise: the URL alone says arrival times")
    }

    @Test func `Without a caller's subject the URL still gives it`() {
        let error = APIError.requestFailure(response("trip-details/1_871781411.json", status: 500))
        let inferred = ErrorReport(error: error, regionName: "Puget Sound", subject: nil, systemVersion: "26.1", deviceModel: "iPhone16,1")

        #expect(inferred.title == ErrorReport.Subject.livePosition.title)
    }

    @Test func `Unknown 418 uses the fallback`() {
        let report = report(APIError.requestFailure(response("arrivals-and-departures-for-stop/1_20170.json", status: 418)))
        #expect(report.cause == .fallback)
        #expect(report.title == "Couldn't load arrival times")
        #expect(report.summary == "Something went wrong.")
        #expect(report.errorCode == "418 (requestFailure)")
    }

    @Test func `Rider-side causes are flagged and cellular opens Settings`() {
        let offline = report(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        #expect(offline.cause == .offline)
        #expect(offline.cause.isRiderActionable)

        let cellular = report(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet), cellularRestricted: true)
        #expect(cellular.cause == .cellularDataRestricted)
        #expect(cellular.action == .openSettings)

        #expect(report(APIError.captivePortal).cause == .captivePortal)
        #expect(!report(APIError.requestFailure(response("stop/1.json", status: 500))).cause.isRiderActionable)
    }

    @Test func `TLS failures map to dedicated causes with actionable explanations`() {
        let untrusted = report(NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted))
        #expect(untrusted.cause == .tlsUntrustedCertificate)
        #expect(untrusted.cause.isRiderActionable)
        #expect(untrusted.summary == "The security certificate isn't trusted.")
        #expect(untrusted.explanation.contains("public Wi-Fi"))
        #expect(untrusted.action == .details)

        let expired = report(NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateHasBadDate))
        #expect(expired.cause == .tlsExpiredCertificate)
        #expect(expired.cause.isRiderActionable)
        #expect(expired.summary == "Check your device's date and time.")
        #expect(expired.explanation.contains("Settings"))
        #expect(expired.action == .details)

        let handshake = report(NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed))
        #expect(handshake.cause == .tlsHandshakeFailed)
        #expect(handshake.cause.isRiderActionable)
        #expect(handshake.summary == "Can't establish a secure connection.")
        #expect(handshake.explanation.contains("VPN"))
        #expect(handshake.action == .details)

        let clientRejected = report(NSError(domain: NSURLErrorDomain, code: NSURLErrorClientCertificateRejected))
        #expect(clientRejected.cause == .tlsUntrustedCertificate)
        #expect(clientRejected.cause.isRiderActionable)
        #expect(clientRejected.summary == "The security certificate isn't trusted.")
        #expect(clientRejected.explanation.contains("public Wi-Fi"))
        #expect(clientRejected.action == .details)

        let clientRequired = report(NSError(domain: NSURLErrorDomain, code: NSURLErrorClientCertificateRequired))
        #expect(clientRequired.cause == .tlsUntrustedCertificate)
        #expect(clientRequired.cause.isRiderActionable)
        #expect(clientRequired.summary == "The security certificate isn't trusted.")
        #expect(clientRequired.explanation.contains("public Wi-Fi"))
        #expect(clientRequired.action == .details)

        let direct = report(APIError.tlsError(reason: .handshakeFailed))
        #expect(direct.cause == .tlsHandshakeFailed)
    }

    @Test func `Survey not configured is silent`() {
        #expect(report(APIError.surveyServiceNotConfigured).isSilent)
    }

    // MARK: - Support details

    /// The API key travels in the query string; it must never reach a
    /// screenshot or a pasted report.
    @Test func `Request URL drops the query string`() {
        let report = report(APIError.requestFailure(response("trip-details/1_871781411.json", status: 429)))
        #expect(report.requestURL?.absoluteString == "\(base)/trip-details/1_871781411.json")
        #expect(report.displayRequest == "api.pugetsound.onebusaway.org/api/where/trip-details/1_871781411.json")
        #expect(!report.shareText.contains("SECRET"))
    }

    @Test func `Share text carries everything support needs`() {
        let text = report(APIError.requestFailure(response("trip-details/1_871781411.json", status: 429))).shareText
        #expect(text.contains("Couldn't load live position — "))
        #expect(text.contains("Error: 429 Too Many Requests (rateLimited)"))
        #expect(text.contains("Region: Puget Sound"))
        #expect(text.contains("Request: \(base)/trip-details/1_871781411.json"))
        #expect(text.contains("App: 25.4.1 · iOS 26.1 · iPhone16,1"))
        #expect(text.contains("Ref: 7F3K-Q2"))
    }

    @Test func `Reference is readable aloud`() {
        for _ in 0..<50 {
            let reference = ErrorReport.makeReference()
            #expect(reference.count == 7)
            #expect(reference.dropFirst(4).first == "-")
            #expect(reference.allSatisfy { !"01ILO".contains($0) })
        }
    }

    @Test func `Classifier maps 429 to rate limited`() {
        let classified = ErrorClassifier.classify(APIError.requestFailure(response("stop/1.json", status: 429)), regionName: nil)
        guard case .rateLimited = classified as? APIError else {
            Issue.record("Expected .rateLimited, got \(classified)")
            return
        }
    }

    /// An error that isn't about a request keeps its own message rather than
    /// becoming "Something went wrong".
    @Test func `Error with its own message keeps it`() {
        let report = report(UnstructuredError("This stop is in a different region."))
        #expect(report.cause == .message)
        #expect(report.summary == "This stop is in a different region.")
        #expect(report.explanation == "This stop is in a different region.")
    }

    /// Without a region the classifier turns these into an `UnstructuredError`;
    /// they must still read as unreadable data, under the endpoint's title.
    @Test func `Unreadable payload without a region isn't its own message`() {
        let context = DecodingError.Context(codingPath: [], debugDescription: "missing")
        let decoding = report(DecodingError.keyNotFound(AnyKey("id"), context), region: nil)
        #expect(decoding.cause == .invalidResponseData)

        let blank = report(APIError.requestNotFound(response("trip-details/1_1.json", status: 200)), region: nil)
        #expect(blank.cause == .invalidResponseData)
        #expect(blank.title == "Couldn't load live position")
    }

    @Test func `Cancelled requests are silent`() {
        #expect(report(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)).isSilent)
        #expect(report(APIError.networkFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))).isSilent)
        #expect(report(CancellationError()).isSilent)
    }

    @Test func `NSError with an explicit description keeps it`() {
        let error = NSError(domain: "MKErrorDomain", code: 4, userInfo: [NSLocalizedDescriptionKey: "Directions Not Available"])
        let report = report(error)
        #expect(report.cause == .message)
        #expect(report.summary == "Directions Not Available")
    }

    @Test func `Stop prefix doesn't swallow other stop endpoints`() {
        #expect(ErrorReport.Subject(url: URL(string: "\(base)/stops-for-agency/1.json")) == .unknown)
    }

    // MARK: - Crash Reporting

    private var failingURL: URL { URL(string: "\(base)/stops-for-location.json?key=SECRET&lat=47.6&lon=-122.3")! }
    private var strippedURL: String { "\(base)/stops-for-location.json" }

    @Test func `Crash reports lose the query from a failing URL`() {
        let error = URLError(.notConnectedToInternet, userInfo: [
            NSURLErrorFailingURLErrorKey: failingURL,
            NSURLErrorFailingURLStringErrorKey: failingURL.absoluteString,
            NSLocalizedDescriptionKey: "The Internet connection appears to be offline."
        ])

        let sanitized = ErrorReport.sanitizedForReporting(error) as NSError

        #expect(sanitized.domain == NSURLErrorDomain)
        #expect(sanitized.code == NSURLErrorNotConnectedToInternet)
        #expect((sanitized.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString == strippedURL)
        #expect(sanitized.userInfo[NSURLErrorFailingURLStringErrorKey] as? String == strippedURL)
        #expect(sanitized.localizedDescription == "The Internet connection appears to be offline.")
        #expect(!String(describing: sanitized.userInfo).contains("SECRET"))
    }

    @Test func `Crash reports lose userinfo from a failing URL`() {
        let url = URL(string: "https://user:pw@example.com/path?key=SECRET")!
        let error = URLError(.notConnectedToInternet, userInfo: [
            NSURLErrorFailingURLErrorKey: url,
            NSURLErrorFailingURLStringErrorKey: url.absoluteString
        ])

        let sanitized = ErrorReport.sanitizedForReporting(error) as NSError

        #expect((sanitized.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString == "https://example.com/path")
        #expect(sanitized.userInfo[NSURLErrorFailingURLStringErrorKey] as? String == "https://example.com/path")
        #expect(!sanitized.description.contains("user:pw@"))
        #expect(!sanitized.description.contains("SECRET"))
    }

    @Test func `Crash reports lose the query from nested underlying errors`() {
        let inner = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [NSURLErrorFailingURLErrorKey: failingURL])
        let middle = NSError(domain: NSCocoaErrorDomain, code: 3840, userInfo: [NSUnderlyingErrorKey: inner])
        let outer = NSError(domain: "org.onebusaway.test", code: 7, userInfo: [NSUnderlyingErrorKey: middle])

        let sanitized = ErrorReport.sanitizedForReporting(outer) as NSError

        #expect(sanitized.domain == "org.onebusaway.test")
        #expect(sanitized.code == 7)
        let sanitizedMiddle = sanitized.userInfo[NSUnderlyingErrorKey] as? NSError
        #expect(sanitizedMiddle?.code == 3840)
        let sanitizedInner = sanitizedMiddle?.userInfo[NSUnderlyingErrorKey] as? NSError
        #expect(sanitizedInner?.code == NSURLErrorTimedOut)
        #expect((sanitizedInner?.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString == strippedURL)
        #expect(!sanitized.description.contains("SECRET"))
    }

    @Test func `A decoding error keeps its domain and code for grouping`() {
        let raw = DecodingError.dataCorrupted(DecodingError.Context(
            codingPath: [],
            debugDescription: "not JSON",
            underlyingError: NSError(domain: NSCocoaErrorDomain, code: 3840, userInfo: [NSURLErrorFailingURLErrorKey: failingURL])
        ))
        let bridged = raw as NSError

        let sanitized = ErrorReport.sanitizedForReporting(raw) as NSError

        #expect(sanitized.domain == bridged.domain)
        #expect(sanitized.code == bridged.code)
        #expect(sanitized.userInfo[NSDebugDescriptionErrorKey] as? String == "not JSON")
        #expect(!sanitized.description.contains("SECRET"))
    }

    @Test func `An error with nothing to strip is passed through`() {
        let error = APIError.rateLimited
        #expect(ErrorReport.sanitizedForReporting(error) is APIError)

        let noQuery = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: URL(string: strippedURL)!])
        #expect(ErrorReport.sanitizedForReporting(noQuery) is URLError)
    }

    @Test func `A decoding error carries its request URL without the query`() {
        let tagged = DecodingError.keyNotFound(AnyKey("tripId"), DecodingError.Context(codingPath: [], debugDescription: "missing"))
            .withRequestURL(failingURL)

        #expect(tagged.requestURL?.absoluteString == strippedURL)
        #expect(!(tagged as NSError).description.contains("SECRET"))
    }
}

private struct AnyKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

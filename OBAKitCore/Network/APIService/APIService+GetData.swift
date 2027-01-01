//
//  APIService+GetData.swift
//  OBAKitCore
//
//  Created by Alan Chu on 12/28/22.
//

import Foundation
import os

/// A successful response with the clock reading from when its request attempt began.
struct APIDataResponse: Sendable {
    let data: Data
    let response: HTTPURLResponse
    let requestStartedAt: ServerClockReading
}

extension APIService {
    private static func isIdempotent(request: URLRequest) -> Bool {
        guard let method = request.httpMethod?.uppercased() else {
            return true
        }
        return method == "GET" || method == "HEAD"
    }

    /// Sends `request`, retrying a GET or HEAD under the service's `retryPolicy`.
    ///
    /// - parameter allowsRetries: Pass `false` for a GET that changes server state,
    ///   such as a problem report. If the server saved it and the reply then timed
    ///   out or failed, a retry would send it again (#1727).
    nonisolated func data(for request: URLRequest, allowsRetries: Bool = true) async throws -> (Data, HTTPURLResponse) {
        let result = try await performRequestWithAttemptStart(request, allowsRetries: allowsRetries)
        return (result.data, result.response)
    }

    /// Performs `request`, returning the clock reading captured right before the
    /// successful network attempt so latency excludes retries and backoff.
    private nonisolated func performRequestWithAttemptStart(_ request: URLRequest, allowsRetries: Bool = true) async throws -> APIDataResponse {
        let loader = dataLoader
        let requestLogger = logger
        let tracker = (self as? ServerClockTrackable)?.serverClockTracker
        let readClock: @Sendable () -> ServerClockReading = {
            tracker?.readClock() ?? ServerClockReading.current()
        }
        guard allowsRetries, Self.isIdempotent(request: request) else {
            let started = readClock()
            let (data, response) = try await performAPIDataRequest(for: request, dataLoader: loader, logger: requestLogger)
            return APIDataResponse(data: data, response: response, requestStartedAt: started)
        }
        let policy = retryPolicy
        return try await policy.execute { _ in
            let started = readClock()
            let (data, response) = try await performAPIDataRequest(for: request, dataLoader: loader, logger: requestLogger)
            return APIDataResponse(data: data, response: response, requestStartedAt: started)
        }
    }

    nonisolated func getDataWithRequestStart(
        for url: URL,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
        timeoutPolicy: RequestTimeoutPolicy = .interactive,
        allowsRetries: Bool = true,
        allowsConstrainedNetworkAccess: Bool = true
    ) async throws -> APIDataResponse {
        var request = URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: timeoutPolicy.interval)
        request.allowsConstrainedNetworkAccess = allowsConstrainedNetworkAccess
        request.httpMethod = "GET"
        request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        // Force en-US locale to prevent server-side locale-dependent number parsing issues.
        // Some OBA servers use Accept-Language to set their parsing locale, causing 400 errors
        // when parsing coordinates like "47.123" with a locale that expects "47,123".
        request.setValue("en-US", forHTTPHeaderField: "Accept-Language")

        return try await performRequestWithAttemptStart(request, allowsRetries: allowsRetries)
    }

    nonisolated func getData(
        for url: URL,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
        timeoutPolicy: RequestTimeoutPolicy = .interactive,
        allowsRetries: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        let result = try await getDataWithRequestStart(for: url, cachePolicy: cachePolicy, timeoutPolicy: timeoutPolicy, allowsRetries: allowsRetries)
        return (result.data, result.response)
    }

    nonisolated func getData<T: Decodable>(
        for url: URL,
        decodeAs: T.Type,
        using decoder: DataDecoder,
        timeoutPolicy: RequestTimeoutPolicy = .interactive,
        allowsRetries: Bool = true
    ) async throws -> T {
        try await getDataAndResponse(for: url, decodeAs: decodeAs, using: decoder, cachePolicy: .useProtocolCachePolicy, timeoutPolicy: timeoutPolicy, allowsRetries: allowsRetries).decoded
    }

    private nonisolated func getDataAndResponse<T: Decodable>(
        for url: URL,
        decodeAs: T.Type,
        using decoder: DataDecoder,
        cachePolicy: URLRequest.CachePolicy,
        timeoutPolicy: RequestTimeoutPolicy = .interactive,
        allowsRetries: Bool = true,
        allowsConstrainedNetworkAccess: Bool = true
    ) async throws -> (decoded: T, result: APIDataResponse) {
        let result = try await self.getDataWithRequestStart(
            for: url,
            cachePolicy: cachePolicy,
            timeoutPolicy: timeoutPolicy,
            allowsRetries: allowsRetries,
            allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess
        )
        let decoded = try decode(decodeAs, from: result.data, response: result.response, url: url, using: decoder)
        return (decoded, result)
    }

    private nonisolated func decode<T: Decodable>(
        _ decodeAs: T.Type,
        from data: Data,
        response: HTTPURLResponse,
        url: URL,
        using decoder: DataDecoder
    ) throws -> T {
        guard response.hasJSONContentType else {
            logger.error("Failed network request for \(ErrorReport.stripQuery(url), privacy: .public): Invalid content type (actual: \(response.contentType ?? "<nil>", privacy: .public))")
            throw APIError.invalidContentType(originalError: nil, expectedContentType: "json", actualContentType: response.contentType)
        }

        if data.count < 10 && String(data: data, encoding: .utf8) == "null" {
            // 10 ^^^ is arbitrary. This could really be 8 or maybe even 4, but this is a
            // belt and suspenders check.
            logger.error("Decoder failed for \(ErrorReport.stripQuery(url), privacy: .public): endpoint returned the string 'null' instead of a real value.")
            throw APIError.invalidContentType(originalError: nil, expectedContentType: "json", actualContentType: "nothing")
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch let error as DecodingError {
            let message = DecodingErrorReporter.message(from: error)
            logger.error("Decoder failed for \(ErrorReport.stripQuery(url), privacy: .public): \(message, privacy: .public)")
            DecodingErrorReporter.report(error: error, url: url, httpMethod: "GET")
            throw error.withRequestURL(url)
        } catch {
            logger.error("Decoder failed for \(ErrorReport.stripQuery(url), privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// Convenience. Also records the response's `ServerClockSample`.
    nonisolated func getData<T: Decodable & Sendable>(
        for url: URL,
        decodeRESTAPIResponseAs decodeType: T.Type,
        using decoder: DataDecoder,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
        timeoutPolicy: RequestTimeoutPolicy = .interactive,
        allowsConstrainedNetworkAccess: Bool = true
    ) async throws -> RESTAPIResponse<T> {
        let result = try await getDataAndResponse(
            for: url,
            decodeAs: RESTAPIResponse<T>.self,
            using: decoder,
            cachePolicy: cachePolicy,
            timeoutPolicy: timeoutPolicy,
            allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess
        )
        return stampServerClock(on: result.decoded, from: result.result.response, requestStartedAt: result.result.requestStartedAt)
            .withFeedStatus(from: result.result.response)
    }

    /// `getData(for:decodeRESTAPIResponseAs:...)`, also returning the response
    /// body as received, for a caller that keeps it to decode again later.
    nonisolated func getDataKeepingBody<T: Decodable & Sendable>(
        for url: URL,
        decodeRESTAPIResponseAs decodeType: T.Type,
        using decoder: DataDecoder,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
        allowsConstrainedNetworkAccess: Bool = true
    ) async throws -> (RESTAPIResponse<T>, Data) {
        let result = try await self.getDataWithRequestStart(
            for: url,
            cachePolicy: cachePolicy,
            allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess
        )
        let decoded = try decode(RESTAPIResponse<T>.self, from: result.data, response: result.response, url: url, using: decoder)
        let response = stampServerClock(on: decoded, from: result.response, requestStartedAt: result.requestStartedAt)
            .withFeedStatus(from: result.response)
        return (response, result.data)
    }

    /// Returns a copy of `response` stamped with its `ServerClockSample`: its
    /// `currentTime` against the device clock, adjusted by the HTTP `Age` header,
    /// with monotonic skew tracking and step detection recorded on the service's tracker.
    /// Responses whose clock sample is filtered as out-of-order receive `nil` so
    /// downstream estimators do not ingest stale timestamps.
    nonisolated func stampServerClock<Response: ServerClockStampable>(
        on response: Response,
        from http: HTTPURLResponse,
        requestStartedAt: ServerClockReading? = nil
    ) -> Response {
        let age = http.value(forHTTPHeaderField: "Age")

        guard let tracker = (self as? ServerClockTrackable)?.serverClockTracker else {
            let received = ServerClockReading.current()
            let rawLatency = requestStartedAt.map { received.monotonicTime - $0.monotonicTime } ?? 0
            guard let sample = ServerClockSample(
                currentTime: response.currentTime,
                age: age,
                receivedAt: received.wallTime,
                monotonicTimestamp: received.monotonicTime,
                latency: max(rawLatency, 0),
                requestStartedAt: requestStartedAt?.monotonicTime
            ) else {
                return response
            }
            return response.withServerClock(sample)
        }

        guard let recorded = tracker.recordResponse(
            currentTime: response.currentTime,
            age: age,
            requestStartedAt: requestStartedAt
        ) else {
            return response
        }

        switch recorded.outcome {
        case .rejectedOutOfOrder:
            logger.debug("Filtered out-of-order server clock sample for \(http.url?.path ?? "<unknown>", privacy: .public).")
            return response.withServerClock(nil)
        case .recorded(.deviceClock(let delta)):
            logger.info("Detected device clock NTP step (\(delta, privacy: .public)s) while tracking server clock.")
        case .recorded(.serverClock(let delta)):
            logger.info("Detected server clock step (\(delta, privacy: .public)s) while tracking server clock.")
        case .recorded(nil):
            break
        }

        return response.withServerClock(recorded.sample)
    }

    nonisolated func errorLooksLikeCaptivePortal(_ error: NSError) -> Bool {
        Self.errorLooksLikeCaptivePortal(error)
    }

    nonisolated static func errorLooksLikeCaptivePortal(_ error: NSError) -> Bool {
        isCaptivePortalError(error)
    }
}

private func isCaptivePortalError(_ error: NSError) -> Bool {
    if error.domain == NSCocoaErrorDomain && error.code == 3840 {
        return true
    }

    // The literal value of `kCFErrorDomainCFNetwork`. watchOS has no
    // CFNetwork, so the symbol cannot be named in code that builds there;
    // CaptivePortalDetectionTests pins this string against the real constant.
    if error.domain == "kCFErrorDomainCFNetwork" && error.code == NSURLErrorAppTransportSecurityRequiresSecureConnection {
        return true
    }

    return false
}

private func performAPIDataRequest(for request: URLRequest, dataLoader: URLDataLoader, logger: os.Logger) async throws -> (Data, HTTPURLResponse) {
    let (data, response): (Data, URLResponse)
    do {
        // Per-request begin/finish is high-volume trace detail (the unit-test
        // suite alone fires ~1,600 mocked requests), so log it at `.debug` to
        // keep it out of the default os_log / CI capture. Failures below stay
        // at `.error`.
        logger.debug("Begin network request for \(request.loggableURL, privacy: .public)")
        (data, response) = try await dataLoader.data(for: request)
        logger.debug("Finish network request for \(request.loggableURL, privacy: .public)")
    } catch let error as NSError {
        logger.error("Failed network request for \(request.loggableURL, privacy: .public): \(ErrorReport.sanitizedForReporting(error) as NSError, privacy: .public)")
        if isCaptivePortalError(error) {
            throw APIError.captivePortal
        } else {
            throw error
        }
    }

    guard let httpResponse = response as? HTTPURLResponse else {
        logger.error("Failed network request for \(request.loggableURL, privacy: .public): missing response.")
        throw APIError.networkFailure(nil)
    }

    guard 200...299 ~= httpResponse.statusCode else {
        if httpResponse.statusCode == 404 {
            logger.error("Failed network request for \(request.loggableURL, privacy: .public): 404 not found.")
            throw APIError.requestNotFound(httpResponse)
        } else {
            logger.error("Failed network request for \(request.loggableURL, privacy: .public): HTTP \(httpResponse.statusCode, privacy: .public).")
            throw APIError.requestFailure(httpResponse)
        }
    }

    // The REST API doesn't do a good job of surfacing what should be 404 errors.
    // If you request a valid endpoint, but provide it with a bogus piece of
    // data (e.g. a non-existent Stop ID), it should return a 404 error to you.
    // Instead, it gives a 200 and a blank body.
    //
    // Only GETs are covered by this: for a DELETE, an empty body is the expected
    // shape of *success* (the sidecar's alarm and live activity endpoints answer
    // with a bare 204, and older deployments with a bare 200), so applying the
    // heuristic there reported every successful delete as a missing resource.
    if request.httpMethod == "GET" && httpResponse.expectedContentLength == 0 && httpResponse.statusCode == 200 {
        logger.error("Failed network request for \(request.loggableURL, privacy: .public): 404 not found.")
        throw APIError.requestNotFound(httpResponse)
    }

    if request.httpMethod == "GET" && data.isEmpty {
        logger.error("Failed network request for \(request.loggableURL, privacy: .public): missing response body.")
        throw APIError.noResponseBody
    }

    return (data, httpResponse)
}

extension URLRequest {
    /// The request URL without its query, for log lines marked `.public` (#1723).
    /// The query holds the region's API key and, for calls like
    /// stops-for-location, the rider's coordinates.
    var loggableURL: String {
        url.map { ErrorReport.stripQuery($0).absoluteString } ?? "(nil)"
    }
}

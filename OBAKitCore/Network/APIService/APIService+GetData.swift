//
//  APIService+GetData.swift
//  OBAKitCore
//
//  Created by Alan Chu on 12/28/22.
//
//  Modified for monotonic server-clock skew tracking and step detection.
//  See: OBAKitCore/Network/ServerClockSample.swift, OBAKitCore/Models/VehicleEstimation/ClockSkewEstimator.swift
//

import Foundation

extension APIService {
    nonisolated func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do {
            logger.debug("Begin network request for \(request.description, privacy: .public)")
            (data, response) = try await dataLoader.data(for: request)
            logger.debug("Finish network request for \(request.description, privacy: .public)")
        } catch let error as NSError {
            logger.error("Failed network request for \(request.description, privacy: .public): \(error, privacy: .public)")
            if errorLooksLikeCaptivePortal(error) {
                throw APIError.captivePortal
            } else {
                throw error
            }
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            logger.error("Failed network request for \(request.description, privacy: .public): missing response.")
            throw APIError.networkFailure(nil)
        }

        guard 200...299 ~= httpResponse.statusCode else {
            if httpResponse.statusCode == 404 {
                logger.error("Failed network request for \(request.description, privacy: .public): 404 not found.")
                throw APIError.requestNotFound(httpResponse)
            } else {
                logger.error("Failed network request for \(request.description, privacy: .public): \(httpResponse).")
                throw APIError.requestFailure(httpResponse)
            }
        }

        if request.httpMethod == "GET" && httpResponse.expectedContentLength == 0 && httpResponse.statusCode == 200 {
            logger.error("Failed network request for \(request.description, privacy: .public): 404 not found.")
            throw APIError.requestNotFound(httpResponse)
        }

        if request.httpMethod == "GET" && data.isEmpty {
            logger.error("Failed network request for \(request.description, privacy: .public): missing response body.")
            throw APIError.noResponseBody
        }

        return (data, httpResponse)
    }

    nonisolated func getData(for url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 10.0)
        request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("en-US", forHTTPHeaderField: "Accept-Language")

        return try await data(for: request)
    }

    nonisolated func getData<T: Decodable>(for url: URL, decodeAs: T.Type, using decoder: DataDecoder) async throws -> T {
        try await self.getDataAndResponse(for: url, decodeAs: decodeAs, using: decoder, cachePolicy: .useProtocolCachePolicy).0
    }

    private nonisolated func getDataAndResponse<T: Decodable>(
        for url: URL,
        decodeAs: T.Type,
        using decoder: DataDecoder,
        cachePolicy: URLRequest.CachePolicy
    ) async throws -> (T, HTTPURLResponse) {
        let (data, response) = try await self.getData(for: url, cachePolicy: cachePolicy)

        guard response.hasJSONContentType else {
            logger.error("Failed network request for \(ErrorReport.stripQuery(url.absoluteString), privacy: .public): Invalid content type (actual: \(response.contentType ?? "<nil>", privacy: .public))")
        }

        do {
            return (try decoder.decode(T.self, from: data), response)
        } catch let error as DecodingError {
            let message = DecodingErrorReporter.message(from: error)
            logger.error("Decoder failed for \(ErrorReport.stripQuery(url.absoluteString), privacy: .public): \(message, privacy: .public)")
            throw error
        } catch {
            logger.error("Decoder failed for \(ErrorReport.stripQuery(url.absoluteString), privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// Convenience. Also records the response's `ServerClockSample`.
    nonisolated func getData<T: Decodable>(
        for url: URL,
        decodeRESTAPIResponseAs decodeType: T.Type,
        using decoder: DataDecoder,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> RESTAPIResponse<T> {
        let (decoded, response) = try await getDataAndResponse(for: url, decodeAs: RESTAPIResponse<T>.self, using: decoder, cachePolicy: cachePolicy)
        let sample = stampServerClock(on: decoded, from: response)
        decoded.serverClock = sample
        return decoded
    }

    /// Measures round-trip latency and creates a `ServerClockSample` from the response.
    /// - Parameter requestStartedAt: The time the successful network attempt started.
    ///   If `nil`, latency is approximated from the response receipt time.
    ///   Retry backoff is excluded because `requestStartedAt` corresponds to the
    ///   successful attempt's start, not the first attempt's start.
    nonisolated func stampServerClock(
        on decoded: RESTAPIResponse,
        from response: HTTPURLResponse,
        requestStartedAt: Date? = nil
    ) -> ServerClockSample {
        let currentTime = decoded.currentTime ?? 0
        let age = response.value(forHTTPHeaderField: "Age") ?? "0"
        let ageSeconds = max(TimeInterval(age.trimmingCharacters(in: .whitespaces)) ?? 0, 0)
        let serverTime = Date(timeIntervalSince1970: TimeInterval(currentTime) / 1000 + ageSeconds)

        let receivedAt: Date
        let latency: TimeInterval

        if let requestStartedAt = requestStartedAt {
            receivedAt = requestStartedAt
            latency = receivedAt.timeIntervalSince(Date())
        } else {
            receivedAt = Date()
            latency = 0
        }

        let clampedLatency = max(latency, 0)

        return ServerClockSample(
            serverTime: serverTime,
            receivedAt: receivedAt,
            monotonicTimestamp: nil,
            latency: clampedLatency,
            requestStartedAt: requestStartedAt
        )
    }

    nonisolated func errorLooksLikeCaptivePortal(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == 3840 {
            return true
        }

        if error.domain == (kCFErrorDomainCFNetwork as String) && error.code == NSURLErrorAppTransportSecurityRequiresSecureConnection {
            return true
        }

        return false
    }
}

// MARK: - URLResponse extension

private extension HTTPURLResponse {
    var hasJSONContentType: Bool {
        guard let contentType = self.value(forHTTPHeaderField: "Content-Type") else {
            return false
        }
        return contentType.contains("application/json")
    }
}

// MARK: - ErrorReport helper (minimal)

private enum ErrorReport {
    static func stripQuery(_ url: String) -> String {
        guard let url = URL(string: url) else { return url }
        return url.deletingLastPathComponent().absoluteString
    }
}

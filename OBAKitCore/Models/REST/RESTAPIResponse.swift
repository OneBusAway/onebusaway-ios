//
//  RESTAPIResponse.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Internal protocol enabling immutable `serverClock` stamping across `CoreRESTAPIResponse`
/// and `RESTAPIResponse`.
protocol ServerClockStampable {
    var currentTime: Int64? { get }
    func withServerClock(_ sample: ServerClockSample?) -> Self
}

/// Represents the most simple type of response from the OBA REST API.
///
/// This type is used to model the server responses for requests like getting the current time or reporting stop or trip
/// problems. Responses that lack a `list` or `entry` key in their response body are represented by this type.
public struct CoreRESTAPIResponse: Decodable, Sendable, ServerClockStampable {
    public let code: Int
    /// Epoch milliseconds. `Int64`, not `Int`: `Int` is 32 bits on `arm64_32`
    /// Apple Watches and this value does not fit.
    public let currentTime: Int64?
    public let text: String?
    public let version: Int

    /// `currentTime` against the device clock at receipt; `nil` when the response
    /// carried no time. Set by the networking layer via `withServerClock(_:)`.
    public let serverClock: ServerClockSample?

    fileprivate enum CodingKeys: String, CodingKey {
        case code, currentTime, data, text, version
    }

    public init(
        code: Int,
        currentTime: Int64?,
        text: String?,
        version: Int,
        serverClock: ServerClockSample? = nil
    ) {
        self.code = code
        self.currentTime = currentTime
        self.text = text
        self.version = version
        self.serverClock = serverClock
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(Int.self, forKey: .code)
        currentTime = try container.decodeIfPresent(Int64.self, forKey: .currentTime)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        version = try container.decode(Int.self, forKey: .version)
        serverClock = nil
    }

    /// Returns a copy of this response with `serverClock` set to `sample`.
    public func withServerClock(_ sample: ServerClockSample?) -> CoreRESTAPIResponse {
        CoreRESTAPIResponse(
            code: code,
            currentTime: currentTime,
            text: text,
            version: version,
            serverClock: sample
        )
    }
}

/// Represents an OBA REST API server response that includes a payload of one or more model objects.
///
/// This type is used to model server responses for requests like retrieving a list of stops or trip details.
public struct RESTAPIResponse<T>: Decodable, Sendable, ServerClockStampable where T: Decodable & Sendable {
    private let envelope: CoreRESTAPIResponse

    public var code: Int { envelope.code }
    /// Epoch milliseconds. `Int64`, not `Int`: `Int` is 32 bits on `arm64_32`
    /// Apple Watches and this value does not fit.
    public var currentTime: Int64? { envelope.currentTime }
    public var text: String? { envelope.text }
    public var version: Int { envelope.version }

    /// `currentTime` against the device clock at receipt; `nil` when the response
    /// carried no time. Set by the networking layer via `withServerClock(_:)`.
    public var serverClock: ServerClockSample? { envelope.serverClock }

    /// Whether the server marked the static transit data as expired in this response's HTTP headers.
    public private(set) var isStaticDataExpired = false

    public let limitExceeded: Bool?
    public let outOfRange: Bool?
    public let references: References?

    /// The decoded data model or models.
    ///
    /// - Note: This value is identical to `entry`. You should use whichever property feels more 'ergonomic' for your use case.
    public let list: T

    /// The decoded data model or models.
    ///
    /// - Note: This value is identical to `list`. You should use whichever property feels more 'ergonomic' for your use case.
    public var entry: T { list }

    private enum DataCodingKeys: String, CodingKey {
        case data, limitExceeded, entry, list, outOfRange, references
    }

    public init(
        code: Int,
        currentTime: Int64?,
        text: String?,
        version: Int,
        serverClock: ServerClockSample? = nil,
        limitExceeded: Bool? = nil,
        outOfRange: Bool? = nil,
        references: References? = nil,
        list: T
    ) {
        self.envelope = CoreRESTAPIResponse(
            code: code,
            currentTime: currentTime,
            text: text,
            version: version,
            serverClock: serverClock
        )
        self.limitExceeded = limitExceeded
        self.outOfRange = outOfRange
        self.references = references
        self.list = list
    }

    private init(
        envelope: CoreRESTAPIResponse,
        isStaticDataExpired: Bool,
        limitExceeded: Bool?,
        outOfRange: Bool?,
        references: References?,
        list: T
    ) {
        self.envelope = envelope
        self.isStaticDataExpired = isStaticDataExpired
        self.limitExceeded = limitExceeded
        self.outOfRange = outOfRange
        self.references = references
        self.list = list
    }

    public init(from decoder: Decoder) throws {
        envelope = try CoreRESTAPIResponse(from: decoder)

        let container = try decoder.container(keyedBy: CoreRESTAPIResponse.CodingKeys.self)

        // Data Field
        let dataContainer = try container.nestedContainer(keyedBy: DataCodingKeys.self, forKey: .data)

        if let entry = try dataContainer.decodeIfPresent(T.self, forKey: .entry) {
            list = entry
        }
        else {
            list = try dataContainer.decode(T.self, forKey: .list)
        }

        references = try dataContainer.decodeIfPresent(References.self, forKey: .references)

        let regionIdentifier = decoder.userInfo[References.regionIdentifierUserInfoKey] as? Int

        if let list = list as? HasReferences, let references = references {
            list.loadReferences(references, regionIdentifier: regionIdentifier)
        }

        limitExceeded = try dataContainer.decodeIfPresent(Bool.self, forKey: .limitExceeded)
        outOfRange = try dataContainer.decodeIfPresent(Bool.self, forKey: .outOfRange)
    }

    /// Returns a copy of this response with `serverClock` set to `sample`.
    public func withServerClock(_ sample: ServerClockSample?) -> RESTAPIResponse<T> {
        RESTAPIResponse(
            envelope: envelope.withServerClock(sample),
            isStaticDataExpired: isStaticDataExpired,
            limitExceeded: limitExceeded,
            outOfRange: outOfRange,
            references: references,
            list: list
        )
    }

    func withFeedStatus(from response: HTTPURLResponse) -> Self {
        let expiry = response.value(forHTTPHeaderField: "X-Data-Expired")?.trimmingCharacters(in: .whitespacesAndNewlines)
        var stamped = self
        stamped.isStaticDataExpired = expiry?.caseInsensitiveCompare("true") == .orderedSame
        return stamped
    }
}

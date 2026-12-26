//
//  TripAttributes.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import Foundation
import ActivityKit

// swiftlint:disable nesting

/// Live Activities data contract for trip bookmark tracking.
///
/// `ContentState` is the semantic wire contract with OBACloud: the server
/// pushes exactly this JSON shape (snake_case keys, epoch-second dates) via
/// APNs `content-state`, and the app builds the identical shape locally for
/// foreground refreshes. Apple decodes pushed content-state with a
/// default-strategy JSONDecoder, so every struct declares explicit
/// CodingKeys and dates travel as epoch-second integers, never `Date`.
/// The canonical fixture is OBAKitTests/fixtures/live_activity_content_state.json,
/// mirrored in the obacloud repo.
public struct TripAttributes: ActivityAttributes, Sendable {
    public struct StaticData: Codable, Hashable, Sendable {
        /// The agency-prefixed route ID. Legacy activities may omit it.
        public let routeID: RouteID?
        /// The raw route short name for legacy activity matching and registration.
        /// Show `routeDisplayName` on the card.
        public let routeShortName: String
        /// The route name to show on the card. Never used for identity.
        /// Falls back to `routeShortName` for activities started before this
        /// field existed.
        public let routeDisplayName: String
        public let routeHeadsign: String
        public let stopID: String
        public let routeColorHex: String?
        /// The region that hosts this stop, encoded in the widget URL so tapping
        /// the Live Activity opens the correct stop page.
        public let regionID: Int
        /// The tracked trip. Distinguishes two vehicles on the same route and
        /// headsign at one stop (#1334). Empty for activities started before
        /// this field existed.
        public let tripID: String

        enum CodingKeys: String, CodingKey {
            case routeID, routeShortName, routeDisplayName, routeHeadsign, stopID, routeColorHex, regionID, tripID
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            routeID = try c.decodeIfPresent(RouteID.self, forKey: .routeID)
            routeShortName = try c.decode(String.self, forKey: .routeShortName)
            routeDisplayName = try c.decodeIfPresent(String.self, forKey: .routeDisplayName) ?? routeShortName
            routeHeadsign = try c.decode(String.self, forKey: .routeHeadsign)
            stopID = try c.decode(String.self, forKey: .stopID)
            routeColorHex = try c.decodeIfPresent(String.self, forKey: .routeColorHex)
            regionID = (try? c.decode(Int.self, forKey: .regionID)) ?? 0
            tripID = (try? c.decode(String.self, forKey: .tripID)) ?? ""
        }

        public init(
            routeShortName: String,
            routeDisplayName: String? = nil,
            routeHeadsign: String,
            stopID: String,
            routeColorHex: String? = nil,
            regionID: Int = 0,
            tripID: String = "",
            routeID: RouteID? = nil
        ) {
            self.routeID = routeID
            self.routeShortName = routeShortName
            self.routeDisplayName = routeDisplayName ?? routeShortName
            self.routeHeadsign = routeHeadsign
            self.stopID = stopID
            self.routeColorHex = routeColorHex
            self.regionID = regionID
            self.tripID = tripID
        }
    }

    public struct ContentState: Codable, Hashable, Sendable {
        public enum ScheduleStatusValue: String, Codable, Hashable, Sendable {
            case onTime = "on_time"
            case early
            case delayed
            case unknown

            /// Bridges to the presentation enum used by Formatters.
            public var scheduleStatus: ScheduleStatus {
                switch self {
                case .onTime: return .onTime
                case .early: return .early
                case .delayed: return .delayed
                case .unknown: return .unknown
                }
            }

            public init(_ status: ScheduleStatus) {
                switch status {
                case .onTime: self = .onTime
                case .early: self = .early
                case .delayed: self = .delayed
                default: self = .unknown
                }
            }
        }

        public struct ArrivalInfo: Codable, Hashable, Sendable {
            /// Epoch seconds. An Int (not Date): the default JSONDecoder
            /// would decode a Date as seconds-since-2001 and corrupt it.
            public let departureTime: Int
            public let scheduleStatus: ScheduleStatusValue
            /// Seconds late (positive) or early (negative).
            public let scheduleDeviation: Int
            public let isArrival: Bool

            enum CodingKeys: String, CodingKey {
                case departureTime = "departure_time"
                case scheduleStatus = "schedule_status"
                case scheduleDeviation = "schedule_deviation"
                case isArrival = "is_arrival"
            }

            public init(departureTime: Int, scheduleStatus: ScheduleStatusValue, scheduleDeviation: Int, isArrival: Bool) {
                self.departureTime = departureTime
                self.scheduleStatus = scheduleStatus
                self.scheduleDeviation = scheduleDeviation
                self.isArrival = isArrival
            }

            public var departureDate: Date {
                Date(timeIntervalSince1970: TimeInterval(departureTime))
            }
        }

        /// Up to 3 upcoming arrivals, soonest first.
        public let arrivals: [ArrivalInfo]

        /// Arrivals whose departure time is at or after `now`, soonest first.
        /// Push updates and stale content states may include already-departed
        /// trips; use this for display rather than `arrivals` directly.
        public func upcomingArrivals(now: Date = Date()) -> [ArrivalInfo] {
            arrivals
                .filter { $0.departureDate >= now }
                .sorted { $0.departureTime < $1.departureTime }
        }

        enum CodingKeys: String, CodingKey {
            case arrivals
        }

        public init(arrivals: [ArrivalInfo]) {
            self.arrivals = arrivals
        }
    }

    public let staticData: StaticData

    /// Draw the "swipe to dismiss" line on the Lock Screen card. Set only on a
    /// rider's first activity; see `LiveActivityDismissHint`.
    public let showsDismissHint: Bool

    enum CodingKeys: String, CodingKey {
        case staticData, showsDismissHint
    }

    public init(staticData: StaticData, showsDismissHint: Bool = false) {
        self.staticData = staticData
        self.showsDismissHint = showsDismissHint
    }

    /// `showsDismissHint` is optional on the wire: activities started before it
    /// existed must still decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        staticData = try c.decode(StaticData.self, forKey: .staticData)
        showsDismissHint = try c.decodeIfPresent(Bool.self, forKey: .showsDismissHint) ?? false
    }
}

// swiftlint:enable nesting

#endif // os(iOS)

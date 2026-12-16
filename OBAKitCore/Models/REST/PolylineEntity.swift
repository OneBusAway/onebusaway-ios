//
//  PolylineEntity.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit

// @unchecked Sendable: all stored state is immutable `let` (`points`); `NSObject` prevents a checked conformance.
public final class PolylineEntity: NSObject, Decodable, @unchecked Sendable {
    public let points: String

    private enum CodingKeys: String, CodingKey {
        case points
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        points = try container.decode(String.self, forKey: .points)
    }

    public var polyline: MKPolyline? {
        Polyline(encodedPolyline: points).mkPolyline
    }
}

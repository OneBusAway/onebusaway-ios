//
//  WatchScreenMetrics.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreGraphics
import WatchKit

enum WatchScreenMetrics {
    /// Current watch screen width in points (e.g. 162pt on 40mm, 198pt on 45mm, 205pt on 49mm Ultra).
    static var width: CGFloat {
        WKInterfaceDevice.current().screenBounds.width
    }
}

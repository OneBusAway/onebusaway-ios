//
//  WatchAmbientStyle.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreGraphics
import Foundation

/// Presentation and update policy for watchOS Always-On Display (wrist-down) mode.
///
/// When `isLuminanceReduced` is `true`, watch screens dim non-essential chrome,
/// replace solid high-luminance route fills with outlined badges, and pause
/// periodic live timers to respect watchOS power budgets.
public struct WatchAmbientStyle: Equatable, Sendable {
    public let isLuminanceReduced: Bool

    public init(isLuminanceReduced: Bool) {
        self.isLuminanceReduced = isLuminanceReduced
    }

    /// Overall opacity applied to watch row/list content during wrist-down presentation.
    public var contentOpacity: Double {
        isLuminanceReduced ? 0.72 : 1.0
    }

    /// Opacity of a departure that leaves before the rider could walk to its
    /// stop. The row is gray too, so this is less than the phone's stop page
    /// fades one: small gray text any fainter is hard to read. With the wrist
    /// down the list is already at `contentOpacity`, so it isn't faded twice.
    public func missedDepartureOpacity(increasedContrast: Bool) -> Double {
        isLuminanceReduced || increasedContrast ? 1.0 : 0.85
    }

    /// Fill opacity for route badges; switches from solid fill to subtle tint on wrist-down.
    public var badgeFillOpacity: Double {
        isLuminanceReduced ? 0.14 : 1.0
    }

    /// Stroke opacity for outlined route badges when luminance is reduced.
    public var badgeBorderOpacity: Double {
        isLuminanceReduced ? 0.75 : 0.0
    }

    /// Stroke width for outlined route badges when luminance is reduced.
    public var badgeBorderLineWidth: CGFloat {
        isLuminanceReduced ? 1.5 : 0
    }

    /// Whether periodic wrist-up timers and animations should pause.
    public var pausesLiveUpdates: Bool {
        isLuminanceReduced
    }

    /// Whether text may count in seconds. A timeline can still offer a one
    /// second cadence with the wrist down, so its cadence alone doesn't say.
    public func showsSeconds(refreshesEverySecond: Bool) -> Bool {
        refreshesEverySecond && !isLuminanceReduced
    }

    /// Returns whether active polling / periodic wrist-up timers should run.
    public static func shouldRunLiveUpdates(
        isVisible: Bool,
        isActiveScene: Bool,
        isLuminanceReduced: Bool
    ) -> Bool {
        isVisible && isActiveScene && !isLuminanceReduced
    }
}

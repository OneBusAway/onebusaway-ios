//
//  MapPanelAvailability.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKitCore

/// Which interface a rider gets when they haven't chosen one in Settings > Layout.
///
/// The map panel is the default everywhere it can be a panel. Before iOS 27, a
/// detented SwiftUI sheet in a regular-width window is a form sheet: a card in
/// the middle of the map that clips its content when collapsed and hides what
/// the rider is looking at when expanded. iOS 27's `presentationPlacement(.leading)`
/// turns it into a side panel (`FloatingSheetContainer`). So iPads on iOS 18–26
/// default to the classic interface, which has a real side panel; they can still
/// switch in Settings.
///
/// The idiom, not the size class, decides, because the choice is made once at
/// launch, before there is a window to measure, and has to hold through Split
/// View and Stage Manager resizes that cross size classes.
enum MapPanelAvailability {
    static var isDefault: Bool {
        isDefault(idiom: UIDevice.current.userInterfaceIdiom, supportsLeadingPlacement: supportsLeadingPlacement)
    }

    static func isDefault(idiom: UIUserInterfaceIdiom, supportsLeadingPlacement: Bool) -> Bool {
        idiom != .pad || supportsLeadingPlacement
    }

    private static var supportsLeadingPlacement: Bool {
        if #available(iOS 27.0, *) {
            true
        } else {
            false
        }
    }

    /// `FeatureFlags.isMapPanelExperienceEnabled` with this device's default.
    static func isEnabled(userDefaults: UserDefaults) -> Bool {
        FeatureFlags.isMapPanelExperienceEnabled(userDefaults: userDefaults, defaultValue: isDefault)
    }
}

//
//  ConfirmBarButtonItem.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKitCore

extension UIBarButtonItem {
    /// A Done or Save button: on iOS 26 and later, a white checkmark on a prominent
    /// `brandAccent` capsule.
    ///
    /// The system `.done` item, and any `.prominent` item, takes its glyph colour
    /// from the capsule's tint, and for the brand green it picks a dark glyph
    /// (#1597). So the checkmark is drawn white, on `brandAccent` and not
    /// `brandTint`: `brandTint` lightens in dark mode, leaving white at 2.7:1, while
    /// the accent keeps it above 4.5:1 in both appearances. Earlier releases keep
    /// the text button.
    ///
    /// - Parameter title: What VoiceOver reads, and what Large Content Viewer shows
    ///   under the glyph.
    static func confirm(title: String, target: Any?, action: Selector) -> UIBarButtonItem {
        let item = UIBarButtonItem(title: title, style: .done, target: target, action: action)
        item.applyConfirmStyle(title: title)
        return item
    }

    /// ``confirm(title:target:action:)`` with a closure.
    static func confirm(title: String, primaryAction: UIAction) -> UIBarButtonItem {
        let item = UIBarButtonItem(primaryAction: primaryAction)
        item.style = .done
        item.applyConfirmStyle(title: title)
        return item
    }

    private func applyConfirmStyle(title: String) {
        // The bar draws the image; the title is what Large Content Viewer shows.
        self.title = title
        guard #available(iOS 26.0, *) else { return }
        image = Self.confirmCheckmark
        style = .prominent
        tintColor = ThemeColors.shared.brandAccent
        accessibilityLabel = title
    }

    /// The checkmark ``confirm(title:target:action:)`` draws, already white: the
    /// system would pick its colour from the tint. `SheetDismissButton` draws its
    /// Done with it too.
    static let confirmCheckmark = Icons.checkmark.withTintColor(.white, renderingMode: .alwaysOriginal)
}

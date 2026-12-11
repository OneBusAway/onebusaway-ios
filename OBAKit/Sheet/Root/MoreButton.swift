//
//  MoreButton.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Floating capsule button rendered in the top-trailing overlay slot of
/// `MapPanelRootView`. Tapping it pushes `AppSheetRoute.more` onto the
/// sheet coordinator; the button itself is pure presentation.
struct MoreButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "line.3.horizontal")
                .font(.body.bold())
                .glassCircleLabel(diameter: 38)
                // The interaction shape alone is set above; keep the pointer
                // highlight and previews circular too.
                .contentShape([.hoverEffect, .contextMenuPreview, .dragPreview], Circle())
        }
        .buttonStyle(.plain)
        .regularGlassEffectIfAvailable(in: Circle(), tint: MapChromeGlass.tint)
        .mapChromeShadow()
        .accessibilityLabel(Text(Strings.moreTabTitle))
    }
}

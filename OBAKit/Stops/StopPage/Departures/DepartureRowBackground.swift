//
//  DepartureRowBackground.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

extension View {
    /// A departure row's list background. A row matching the rider's inbound
    /// transfer trip (`TransferTripHighlight`) is tinted; any other row is
    /// opaque, or left clear on sheet glass (`drawsOnSheetGlass`) so the glass
    /// shows through.
    func departureRowBackground(isHighlighted: Bool) -> some View {
        modifier(DepartureRowBackground(isHighlighted: isHighlighted))
    }
}

extension View {
    /// A chronological departure row's list insets: the page's 16pt side
    /// margins, and `StopTripSpacing.departureRowVertical` above and below in
    /// place of the List's roomier default.
    func departureRowInsets() -> some View {
        modifier(DepartureRowInsets())
    }
}

private struct DepartureRowInsets: ViewModifier {
    @AppStorage(UserDefaultsStore.stopTripCompactModeKey) private var compactMode = false

    func body(content: Content) -> some View {
        let vertical = StopTripSpacing.departureRowVertical(compactMode)
        content.listRowInsets(EdgeInsets(top: vertical, leading: 16, bottom: vertical, trailing: 16))
    }
}

private struct DepartureRowBackground: ViewModifier {
    let isHighlighted: Bool
    @Environment(\.drawsOnSheetGlass) private var onSheetGlass

    func body(content: Content) -> some View {
        content.listRowBackground(background)
    }

    private var background: Color {
        if isHighlighted {
            Color(uiColor: ThemeColors.shared.brand).opacity(0.14)
        } else if onSheetGlass {
            .clear
        } else {
            Color(uiColor: .secondarySystemGroupedBackground)
        }
    }
}

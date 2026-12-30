//
//  OnDemandServicesSection.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI

/// The stop page's on-demand card: one row per service that covers this
/// stop, in the same `StopPageTintedCard` as `ServiceAlertsSection` but never
/// collapsible — there are one or two rows at most.
struct OnDemandServicesSection: View {
    let services: [OnDemandService]
    let onSelect: (OnDemandService) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// What the rows render; exposed so tests assert the projection without a host.
    var rows: [OnDemandServiceListing] {
        services.map(OnDemandServiceListing.init)
    }

    func select(_ row: OnDemandServiceListing) {
        guard let service = services.first(where: { $0.id == row.id }) else { return }
        onSelect(service)
    }

    var body: some View {
        StopPageTintedCard(tint: .accentColor) {
            // `brandAccent` under the badge's white glyph, not the accent: the
            // accent lightens in dark mode, where white on it is 2.8:1.
            StopPageCardHeader(systemImage: "car.fill", title: Strings.onDemandSectionTitle, tint: Color(uiColor: ThemeColors.shared.brandAccent))
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                StopPageCardDivider()
                serviceRow(row)
            }
        }
    }

    private func serviceRow(_ row: OnDemandServiceListing) -> some View {
        StopPageCardRow {
            select(row)
        } label: {
            Text(row.title)
                .font(.subheadline)
                .foregroundStyle(.primary)
                // No limit at accessibility sizes, where two lines hold a word or two.
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .multilineTextAlignment(.leading)
        }
    }
}

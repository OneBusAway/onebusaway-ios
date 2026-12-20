//
//  LayoutInvariantTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Programmatic layout and rendering invariants across Light, Dark, High-Contrast,
/// and AX3 trait configurations using `HostedRender` and `UIHostingController`.
@MainActor
@Suite(.serialized)
struct LayoutInvariantTests {

    private func assertInvariant<V: View>(
        _ view: V,
        proposedWidth: CGFloat,
        minHeight: CGFloat = 16,
        maxHeight: CGFloat = 240,
        style: UIUserInterfaceStyle = .light,
        contrast: UIAccessibilityContrast = .normal,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let host = UIHostingController(rootView: view)
        host.traitOverrides.accessibilityContrast = contrast
        let size = host.sizeThatFits(in: CGSize(width: proposedWidth, height: CGFloat.greatestFiniteMagnitude))

        #expect(size.width > 0 && size.width <= proposedWidth + 1, sourceLocation: sourceLocation)
        #expect(size.height >= minHeight && size.height <= maxHeight, sourceLocation: sourceLocation)

        let render = try HostedRender(
            view,
            size: CGSize(width: proposedWidth, height: max(ceil(size.height), minHeight)),
            userInterfaceStyle: style
        )
        #expect(render.width >= Int(proposedWidth), sourceLocation: sourceLocation)
        #expect(render.height >= Int(minHeight), sourceLocation: sourceLocation)
    }

    @Test(arguments: [UIUserInterfaceStyle.light, UIUserInterfaceStyle.dark])
    func `Shared route badges and countdowns satisfy bounds in light and dark mode`(style: UIUserInterfaceStyle) throws {
        let row = HStack(spacing: 10) {
            OBAKitCore.RouteBadgeView(routeShortName: "44", routeColor: .blue)
            Text("Ballard / UW Station")
                .font(.headline)
                .lineLimit(2)
            Spacer(minLength: 4)
            CountdownView(minutes: 4, isRealTime: true, color: .green)
        }
        .padding(12)

        try assertInvariant(row, proposedWidth: 340, minHeight: 44, maxHeight: 120, style: style)
    }

    @Test func `RouteBadgeView and ScheduleStatusGlyph satisfy AX3 and High Contrast invariants`() throws {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        let scheduled = Date(timeIntervalSinceReferenceDate: 699_999_960)
        let display = DepartureTimeDisplay(
            scheduledDate: scheduled,
            expectedDate: scheduled.addingTimeInterval(540),
            isRealTime: true,
            formatters: formatters
        )
        let view = VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                OBAKitCore.RouteBadgeView(routeShortName: "554X", routeColor: .yellow, routeTextColor: .white)
                Image(systemName: ScheduleStatus.delayed.differentiateWithoutColorGlyphName(isRealTime: true))
                    .foregroundStyle(.red)
                OBAKitCore.RealtimeGlyph(isRealTime: true, color: .green, size: 12)
            }
            DepartureTimeText(display: display)
                .font(.body)
        }
        .padding(12)
        .environment(\.dynamicTypeSize, .accessibility3)

        try assertInvariant(view, proposedWidth: 340, minHeight: 50, maxHeight: 260, style: .light, contrast: .high)
        try assertInvariant(view, proposedWidth: 340, minHeight: 50, maxHeight: 260, style: .dark, contrast: .high)
    }
}

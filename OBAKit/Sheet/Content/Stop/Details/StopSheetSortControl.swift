//
//  StopSheetSortControl.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// How the map's stop sheet sorts its departures, as a menu at the end of the
/// header's chip row: Time or Route, and the past departures when there are any.
///
/// The pushed stop page gives these a row of their own (`StopPageListHeaderRow`).
/// On the sheet that row cost about one departure's height.
struct StopSheetSortControl: View {
    let mode: StopSort
    /// Zero in grouped mode, which has no past departures to show.
    let pastCount: Int
    let showPast: Bool
    let onChangeMode: (StopSort) -> Void
    let onTogglePast: () -> Void

    /// Grows with the chips beside it.
    @ScaledMetric(relativeTo: .footnote) private var capsuleHeight: CGFloat = 28

    var body: some View {
        Menu {
            Picker(Strings.sort, selection: Binding(get: { mode }, set: { if $0 != mode { onChangeMode($0) } })) {
                ForEach([StopSort.time, .route], id: \.self) { sort in
                    Text(StopPageModeToggle.title(for: sort)).tag(sort)
                }
            }
            .pickerStyle(.inline)

            if pastCount > 0 {
                Section {
                    Button(StopPageListHeaderRow.pastToggleActionTitle(count: pastCount, showPast: showPast)) {
                        onTogglePast()
                        StopPageListHeaderRow.announcePastToggle(count: pastCount, wasShowing: showPast)
                    }
                }
            }
        } label: {
            // The system's sort symbol, not the decreasing lines, which mean
            // Filter in the bar above.
            Image(systemName: "arrow.up.arrow.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(uiColor: .label))
                .frame(minWidth: GlassCircleMetrics.minimumTouchTarget, minHeight: capsuleHeight)
                .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                // A 44pt target (HIG) around the shorter capsule, as on the chips.
                .frame(minHeight: GlassCircleMetrics.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Strings.sort)
        .accessibilityValue(StopPageModeToggle.title(for: mode))
        .accessibilityIdentifier("stop_sheet_sort")
        // The glyph has no caption, so a long press shows one enlarged.
        .accessibilityShowsLargeContentViewer {
            Label(Strings.sort, systemImage: "arrow.up.arrow.down")
        }
    }
}

#Preview {
    StopSheetSortControl(mode: .time, pastCount: 3, showPast: false, onChangeMode: { _ in }, onTogglePast: {})
}

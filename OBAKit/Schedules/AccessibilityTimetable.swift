//
//  AccessibilityTimetable.swift
//  OBAKit
//
//  Created by Aaron Brethorst on 12/7/25.
//

import SwiftUI

/// A list-style timetable for ScheduleForRouteView used when the system font size is set to Accessibility1 or larger.
struct AccessibilityTimetable: View {
    @Environment(ScheduleForRouteViewModel.self) var viewModel

    var body: some View {
        // Rebuild when region zone lands (#332 / PR #1308).
        let _ = viewModel.formattersTimeZoneGeneration
        List {
            // All departure times in one section (24-hour format)
            ForEach(Array(viewModel.departureTimesDisplay.enumerated()), id: \.offset) { _, tripTimes in
                accessibilityTripRow(times: tripTimes)
            }
        }
        .listStyle(.plain)
        .id(viewModel.formattersTimeZoneGeneration)
    }

    private func accessibilityTripRow(times: [ScheduleForRouteViewModel.TimetableCell?]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(zip(viewModel.stopNames, times).enumerated()), id: \.offset) { index, pair in
                let (stopName, time) = pair
                VStack(spacing: 0) {
                    if index > 0 {
                        Divider()
                    }
                    HStack {
                        Text(stopName)
                            .font(.body)
                        Spacer()
                        Text(viewModel.cellLabel(time, accessible: true))
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }
}

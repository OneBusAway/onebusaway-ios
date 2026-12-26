//
//  RouteTimetableStopPicker.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Finds a named stop visit without traversing every column of the full timetable.
struct RouteTimetableStopPicker: View {
    static let title = OBALoc("route_timetable.find_stop", value: "Find a Stop", comment: "Action that opens the searchable list of stops in this route timetable")

    let viewModel: ScheduleForRouteViewModel
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            let stops = viewModel.timetableStops.filter { $0.matches(query) }
            Group {
                if stops.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List(stops) { stop in
                        NavigationLink(stop.title, value: stop.id)
                    }
                }
            }
            .searchable(text: $query, prompt: Text(Strings.stops))
            .navigationTitle(Self.title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: RouteTimetableStop.ID.self) { id in
                timesView(for: id)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetDismissButton(.close) { dismiss() }
                }
            }
        }
    }

    private func timesView(for stop: RouteTimetableStop.ID) -> some View {
        let columns = viewModel.timetableStops
        let title = columns.first(where: { $0.id == stop })?.title ?? stop.stopID
        let times = RouteTimetableStop.times(for: stop, in: columns, rows: viewModel.departureTimes)
        return Group {
            if times.isEmpty, viewModel.isLoading {
                ProgressView(Strings.loading)
            } else if times.isEmpty {
                Text(OBALoc("schedule_view.no_schedule_data", value: "No schedule data available", comment: "Message shown when schedule data is not available"))
                    .foregroundStyle(.secondary)
            } else {
                List(Array(times.enumerated()), id: \.offset) { _, time in
                    Text(viewModel.application.formatters.contextualDateTimeString(time, now: viewModel.selectedDate))
                        .font(.body.monospacedDigit())
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

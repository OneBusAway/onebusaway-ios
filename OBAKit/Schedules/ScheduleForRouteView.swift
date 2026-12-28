//
//  ScheduleForRouteView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

// MARK: - Localized Strings

enum ScheduleStrings {
    static let noScheduleData = OBALoc("schedule_view.no_schedule_data", value: "No schedule data available", comment: "Message shown when schedule data is not available")
    static let unableToLoad = OBALoc("schedule_view.unable_to_load", value: "Unable to load schedule", comment: "Error message when schedule fails to load")
    static let date = OBALoc("schedule_view.date", value: "Date", comment: "Label for date picker in schedule view")
    static let direction = OBALoc("schedule_view.direction", value: "Direction", comment: "Label for direction picker in schedule view")
    static let noStopsFound = OBALoc("schedule_view.no_stops_found", value: "No stops found for this direction", comment: "Message when no stops are available for the selected direction")
    static let noTripsScheduled = OBALoc("schedule_view.no_trips", value: "No trips scheduled for this direction", comment: "Message when stops exist for the selected direction but no trips are scheduled on the selected date")

    static func directionNumber(_ number: Int) -> String {
        return OBALoc("schedule_view.direction_number_fmt", value: "Direction %d", comment: "Default direction label when no headsign is available")
            .replacingOccurrences(of: "%d", with: "\(number)")
    }

    static func toHeadsign(_ headsign: String) -> String {
        return OBALoc("schedule_view.to_headsign_fmt", value: "To: %@", comment: "Headsign label showing destination")
            .replacingOccurrences(of: "%@", with: headsign)
    }
}

/// Internal content view that can be embedded without NavigationStack
/// Use this when embedding the route schedule inside another view (e.g., ScheduleForStopView)
struct RouteScheduleContentView: View {
    @Bindable var viewModel: ScheduleForRouteViewModel
    @State private var hasLoadedOnce = false
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    /// Whether to show the date picker (false when embedded in ScheduleForStopView which has its own)
    var showDatePicker: Bool = true

    /// The current region name for error classification.
    var regionName: String?

    var body: some View {
        content
            .toolbar {
                if let timetable = viewModel.csvExport {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(item: timetable, preview: SharePreview(timetable.filename, image: Image(systemName: "tablecells"))) {
                            Label(
                                OBALoc("schedule_view.share_timetable_csv", value: "Share Timetable CSV", comment: "Shares the visible route timetable as a spreadsheet file"),
                                systemImage: "square.and.arrow.up"
                            )
                        }
                    }
                }
            }
            // The generation is part of the identity so a formatter time
            // zone change refetches the schedule in the new zone (#1978).
            .task(id: ScheduleFetchIdentity(selectedDate: viewModel.selectedDate, formattersTimeZoneGeneration: viewModel.formattersTimeZoneGeneration)) {
                await viewModel.fetchSchedule()
                if !Task.isCancelled {
                    hasLoadedOnce = true
                }
            }
    }

    // MARK: - Content

    private var hasDirectionHeaderControls: Bool {
        viewModel.directions.count > 1 || !viewModel.currentHeadsign.isEmpty
    }

    @ViewBuilder
    private var content: some View {
        let state = viewModel.contentState
        let showsDirections = state.isContent && hasDirectionHeaderControls
        VStack(spacing: 0) {
            if state.showsRouteHeader(
                showDatePicker: showDatePicker,
                hasDirectionControls: hasDirectionHeaderControls,
                hasCompletedLoad: hasLoadedOnce
            ) {
                headerSection(showsDirectionControls: showsDirections)
                Divider()
            }

            switch state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let error):
                ErrorView(headline: ScheduleStrings.unableToLoad, error: error, regionName: regionName) {
                    Task {
                        await viewModel.fetchSchedule()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .content:
                if viewModel.isStaticDataExpired {
                    ScheduleDataExpiryNotice()
                }
                timetableSection
            case .empty:
                Text(ScheduleStrings.noScheduleData)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Header Section

    private func headerSection(showsDirectionControls: Bool) -> some View {
        VStack(spacing: 12) {
            // Date Picker (optional)
            if showDatePicker {
                HStack {
                    Text(ScheduleStrings.date)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    DatePicker(
                        "",
                        selection: $viewModel.selectedDate,
                        displayedComponents: [.date]
                    )
                    .labelsHidden()
                    .environment(\.timeZone, viewModel.application.formatters.timeZone)
                }
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, showsDirectionControls ? 0 : 8)
            }

            if showsDirectionControls {
                // Direction Picker (if multiple directions)
                if viewModel.directions.count > 1 {
                    Picker(ScheduleStrings.direction, selection: $viewModel.selectedDirectionIndex) {
                        ForEach(Array(viewModel.directions.enumerated()), id: \.offset) { index, direction in
                            Text(direction.tripHeadsigns.first ?? ScheduleStrings.directionNumber(index + 1))
                                .tag(index)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.top, showDatePicker ? 0 : 8)
                }

                // Current headsign display
                if !viewModel.currentHeadsign.isEmpty {
                    Text(ScheduleStrings.toHeadsign(viewModel.currentHeadsign))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 8)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Timetable Section

    @ViewBuilder
    private var timetableSection: some View {
        switch viewModel.timetableState {
        case .noStops:
            Text(ScheduleStrings.noStopsFound)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .noTrips:
            Text(ScheduleStrings.noTripsScheduled)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .timetable:
            if dynamicTypeSize.isAccessibilitySize {
                AccessibilityTimetable()
                    .environment(viewModel)
            } else {
                GridTimetable()
                    .environment(viewModel)
            }
        }
    }
}

/// A SwiftUI view that displays the schedule for a specific route
/// This is the standalone version with NavigationStack for direct presentation
struct ScheduleForRouteView: View {
    @State private var viewModel: ScheduleForRouteViewModel
    @Environment(\.dismiss) private var dismiss

    private let application: Application

    init(routeID: RouteID, application: Application) {
        self.application = application
        _viewModel = State(initialValue: ScheduleForRouteViewModel(routeID: routeID, application: application))
    }

    var body: some View {
        NavigationStack {
            RouteScheduleContentView(viewModel: viewModel, regionName: application.currentRegionName)
                .navigationTitle(viewModel.routeName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        SheetDismissButton(.close) {
                            dismiss()
                        }
                    }
                }
        }
    }
}

// MARK: - Preview

#Preview {
    // Note: Preview requires mock Application object
    Text("Schedule Preview")
}

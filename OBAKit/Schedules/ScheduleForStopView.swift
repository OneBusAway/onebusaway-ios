//
//  ScheduleForStopView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

// MARK: - Localized Strings

private enum StopScheduleStrings {
    static let noScheduleData = OBALoc("stop_schedule_view.no_schedule_data", value: "No schedule data available", comment: "Message shown when schedule data is not available")
    static let unableToLoad = OBALoc("stop_schedule_view.unable_to_load", value: "Unable to load schedule", comment: "Error message when schedule fails to load")
    static let date = OBALoc("stop_schedule_view.date", value: "Date", comment: "Label for date picker in schedule view")
    static let route = OBALoc("stop_schedule_view.route", value: "Route", comment: "Label for route picker in schedule view")
    static let noDepartures = OBALoc("stop_schedule_view.no_departures", value: "No departures", comment: "Message when no departures are scheduled")
    static let stopSchedule = OBALoc("stop_schedule_view.stop_schedule", value: "Stop Schedule", comment: "Title for the stop schedule toggle")
    static let fullRouteSchedule = OBALoc("stop_schedule_view.full_route_schedule", value: "Full Route Schedule", comment: "Title for the full route schedule toggle")
    static let toDestination = OBALoc("stop_schedule_view.to_destination_fmt", value: "To: %@", comment: "Format string for destination. e.g. To: Downtown")
    static let chooseScheduleType = OBALoc("stop_schedule_view.accessibility.choose_schedule_type", value: "Choose between stop schedule and full route schedule", comment: "Accessibility label for schedule type picker")
}

/// A SwiftUI view that displays the schedule for a specific stop
/// When a route is selected, embeds the full route timetable (RouteScheduleContentView)
struct ScheduleForStopView: View {
    @State private var stopViewModel: ScheduleForStopViewModel
    @State private var routeViewModel: ScheduleForRouteViewModel?
    @State private var isShowingFullRouteSchedule = false
    @State private var hasLoadedOnce = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let application: Application

    /// Creates a schedule view for a stop with an optional pre-selected route.
    /// - Parameters:
    ///   - stopID: The ID of the stop whose schedule is displayed.
    ///   - routeID: An optional route ID to pre-select in the schedule view.
    ///   - application: The application context providing network and service access.
    init(stopID: StopID, routeID: RouteID? = nil, application: Application) {
        self.application = application
        _stopViewModel = State(
            initialValue: ScheduleForStopViewModel(stopID: stopID, routeID: routeID, application: application)
        )
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Strings.schedules)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        SheetDismissButton(.close) {
                            dismiss()
                        }
                    }
                }
                // The generation is part of the identity so a formatter time
                // zone change refetches the schedule in the new zone (#1978).
                .task(id: ScheduleFetchIdentity(selectedDate: stopViewModel.selectedDate, formattersTimeZoneGeneration: stopViewModel.formattersTimeZoneGeneration)) {
                    await stopViewModel.fetchSchedule()
                    if !Task.isCancelled {
                        hasLoadedOnce = true
                    }
                    if routeViewModel?.routeID != stopViewModel.selectedRouteID {
                        updateRouteViewModel(for: stopViewModel.selectedRouteID)
                    }
                }
                .onChange(of: stopViewModel.selectedRouteID) { _, newRouteID in
                    // Reset the toggle so the user starts fresh on the new route
                    isShowingFullRouteSchedule = false

                    updateRouteViewModel(for: newRouteID)
                }
                .onChange(of: stopViewModel.selectedDate) { _, newDate in
                    routeViewModel?.selectedDate = newDate
                }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        let state = stopViewModel.contentState
        VStack(spacing: 0) {
            if state.showsDateHeader(hasCompletedLoad: hasLoadedOnce) {
                headerSection(showsRouteControls: state.isContent)
                Divider()
            }

            switch state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let error):
                ErrorView(headline: StopScheduleStrings.unableToLoad, error: error, regionName: application.currentRegionName) {
                    Task {
                        await stopViewModel.fetchSchedule()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .content:
                if isShowingFullRouteSchedule && stopViewModel.savedScheduleAt == nil && (application.currentRegion?.supportsScheduleForRoute ?? true) {
                    fullRouteScheduleSection
                } else {
                    if stopViewModel.isStaticDataExpired {
                        ScheduleDataExpiryNotice()
                    }
                    stopFocusedScheduleSection
                }
            case .empty:
                Text(StopScheduleStrings.noScheduleData)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Header Section

    private func headerSection(showsRouteControls: Bool) -> some View {
        let showsRoutes = showsRouteControls && (!stopViewModel.availableRoutes.isEmpty || stopViewModel.selectedRouteID != nil)
        return VStack(spacing: 12) {
            // Stop Name
            Text(stopViewModel.stopName)
                .font(.headline)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)

            // Date Picker
            HStack {
                Text(StopScheduleStrings.date)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                DatePicker(
                    "",
                    selection: $stopViewModel.selectedDate,
                    displayedComponents: [.date]
                )
                .labelsHidden()
                .environment(\.timeZone, application.formatters.timeZone)
            }
            .padding(.horizontal)
            .padding(.bottom, showsRoutes ? 0 : 12)

            if showsRouteControls {
                // Route Picker (dropdown style)
                if stopViewModel.availableRoutes.count > 1 {
                    HStack {
                        Text(StopScheduleStrings.route)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker(StopScheduleStrings.route, selection: Binding(
                            get: { stopViewModel.selectedRouteID ?? "" },
                            set: { stopViewModel.selectRoute($0) }
                        )) {
                            ForEach(stopViewModel.availableRoutes, id: \.id) { route in
                                Text(route.name)
                                    .tag(route.id)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                } else if let route = stopViewModel.availableRoutes.first {
                    HStack {
                        Text(StopScheduleStrings.route)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(route.name)
                            .font(.subheadline)
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }

                // Segmented control: Stop Focused Schedules vs Full Route Schedules
                // Only show the full route schedule option if the region supports the schedule-for-route API.
                if stopViewModel.savedScheduleAt == nil && stopViewModel.selectedRouteID != nil && (application.currentRegion?.supportsScheduleForRoute ?? true) {
                    Picker(StopScheduleStrings.chooseScheduleType, selection: $isShowingFullRouteSchedule) {
                        Text(StopScheduleStrings.stopSchedule).tag(false)
                        Text(StopScheduleStrings.fullRouteSchedule).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel(StopScheduleStrings.chooseScheduleType)
                    .padding(.horizontal)
                    .padding(.bottom, 12)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Stop-Focused Schedule Section

    @ViewBuilder
    private var stopFocusedScheduleSection: some View {
        let departures = stopViewModel.departuresForSelectedRoute

        if let savedAt = stopViewModel.savedScheduleAt {
            savedScheduleNotice(savedAt: savedAt)
        }
        if stopViewModel.isLoading && departures.isEmpty {
            ProgressView()
                .padding()
        } else if departures.isEmpty {
            Text(StopScheduleStrings.noDepartures)
                .foregroundStyle(.secondary)
                .padding()
        } else {
            List(departures) { departure in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(stopViewModel.formatRowTime(for: departure))
                            .font(.headline)
                        Spacer()
                    }

                    Text(String(format: StopScheduleStrings.toDestination, departure.headsign))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        // The destination decides the row; don't cut it off at large text sizes.
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
                .padding(.vertical, 4)
            }
            .listStyle(.plain)
            .id(stopViewModel.formattersTimeZoneGeneration)
        }
    }

    private func savedScheduleNotice(savedAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                OBALoc("stop_schedule_view.saved_timetable", value: "Showing saved timetable", comment: "Notice when a stop timetable is read from the device because the server could not be reached"),
                systemImage: "wifi.slash"
            )
            .font(.footnote.weight(.semibold))
            Text(String(format: Strings.updatedAtFormat, application.formatters.shortDateTimeFormatter.string(from: savedAt)))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(Strings.retry) {
                Task { await stopViewModel.fetchSchedule() }
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(.rect)
            .disabled(stopViewModel.isLoading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: - Route Schedule Section (embedded timetable)

    @ViewBuilder
    private var fullRouteScheduleSection: some View {
        if let routeVM = routeViewModel {
            RouteScheduleContentView(viewModel: routeVM, showDatePicker: false, regionName: application.currentRegionName)
                .id(routeVM.routeID)
        } else {
            ProgressView()
                .padding()
        }
    }

    // MARK: - Helper Methods

    /// Updates or recreates the embedded route schedule view model for the specified route.
    /// - Parameter routeID: The route ID to show the schedule for, or `nil` to clear it.
    private func updateRouteViewModel(for routeID: RouteID?) {
        guard let routeID = routeID else {
            routeViewModel = nil
            return
        }

        // Create a new route view model for the selected route
        let newRouteVM = ScheduleForRouteViewModel(
            routeID: routeID,
            application: application,
            initialDate: stopViewModel.selectedDate
        )
        routeViewModel = newRouteVM
    }
}

// MARK: - Preview

#Preview {
    // Note: Preview requires mock Application object
    Text("Schedule For Stop Preview")
}

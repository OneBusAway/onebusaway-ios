//
//  SettingsView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UniformTypeIdentifiers
import OBAKitCore

/// The Settings form. Every switch writes through `SettingsViewModel` as it
/// changes; the Done button, toasts and the share sheet belong to the hosting
/// surface (`SettingsSheetView` or `SettingsViewController`).
struct SettingsView: View {
    @Bindable var viewModel: SettingsViewModel
    var usesNativeShareLink = false
    @State private var isImportingBackup = false

    var body: some View {
        Form {
            mapSection
            weatherSection
            arrivalDisplaySection
            layoutSection
            experimentalSection
            accessibilitySection
            walkingSpeedSection
            bikeModeSection
            surveySection
            if viewModel.debugMode {
                feedbackSection
            }
            debugSection
            if viewModel.hasAnalytics {
                privacySection
            }
            if viewModel.hasDataToMigrate || viewModel.debugMode {
                Section {
                    Button(Strings.migrateData, action: viewModel.migrateData)
                } footer: {
                    Text(Strings.migrateDataDescription)
                }
            }
            Section {
                let exportBackupTitle = OBALoc(
                    "settings_controller.backup_section.export",
                    value: "Export Backup Archive",
                    comment: "Settings button to export bookmarks, groups, and custom regions as a JSON backup archive"
                )
                if usesNativeShareLink {
                    ShareLink(
                        item: ExportedBackupFile { try viewModel.exportBackupArchiveFile() },
                        preview: SharePreview("backup.obabackup")
                    ) {
                        Text(exportBackupTitle)
                    }
                } else {
                    Button(exportBackupTitle, action: viewModel.exportBackupArchive)
                }
                Button(
                    OBALoc("settings_controller.backup_section.import", value: "Import Backup Archive", comment: "Settings button to restore bookmarks, groups, and custom regions from a JSON backup archive")
                ) {
                    isImportingBackup = true
                }
                if usesNativeShareLink {
                    ShareLink(
                        item: ExportedSettingsFile { try viewModel.exportDefaultsFile() },
                        preview: SharePreview("userdefaults.xml")
                    ) {
                        Text(Strings.exportData)
                    }
                } else {
                    Button(Strings.exportData, action: viewModel.exportData)
                }
            }
        }
        .fileImporter(isPresented: $isImportingBackup, allowedContentTypes: [.json, .data]) { result in
            switch result {
            case .success(let url):
                Task {
                    do {
                        try await viewModel.importBackupArchive(from: url, mode: .merge)
                        viewModel.notifyBackupImported()
                    } catch {
                        viewModel.showErrorToast(error.localizedDescription)
                    }
                }
            case .failure(let error):
                viewModel.showErrorToast(error.localizedDescription)
            }
        }
        .tint(Color(ThemeColors.shared.brandTint))
    }

    // MARK: - Map

    private var mapSection: some View {
        Section(OBALoc("settings_controller.map_section.title", value: "Map", comment: "Settings > Map section title")) {
            Picker(OBALoc("settings_controller.walking_directions.title", value: "Walking directions", comment: "Settings picker for the default external walking directions provider"), selection: $viewModel.walkingDirectionsProvider) {
                ForEach(WalkingDirectionsProvider.allCases, id: \.self) { provider in
                    Text(provider.localizedTitle).tag(provider)
                }
            }
            Toggle(OBALoc("settings_controller.map_section.shows_scale", value: "Shows scale", comment: "Settings > Map section > Shows scale"), isOn: $viewModel.mapShowsScale)
            Toggle(OBALoc("settings_controller.map_section.shows_traffic", value: "Shows traffic", comment: "Settings > Map section > Shows traffic"), isOn: $viewModel.mapShowsTraffic)
            Toggle(OBALoc("settings_controller.map_section.shows_heading", value: "Show my current heading", comment: "Settings > Map section > Show my current heading"), isOn: $viewModel.mapShowsHeading)
            Toggle(OBALoc("settings_controller.map_section.shows_points_of_interest", value: "Points of Interest", comment: "Settings > Map section > Show Apple MapKit Points of Interest"), isOn: $viewModel.mapShowsPointsOfInterest)
            ForEach(viewModel.mapLayers) { layer in
                Toggle(isOn: Binding(
                    get: { layer.isEnabled },
                    set: { viewModel.setMapLayer(layer.id, enabled: $0) }
                )) {
                    Text(layer.title)
                    if let reason = layer.unavailableReason {
                        Text(reason)
                    }
                }
                .disabled(!layer.isTapEnabled)
            }
        }
    }

    // MARK: - Weather

    private var weatherSection: some View {
        Section {
            Picker(
                OBALoc(
                    "settings_controller.weather_section.temperature_unit",
                    value: "Temperature",
                    comment: "Settings > Weather section > Temperature unit picker"
                ),
                selection: $viewModel.temperatureUnitPreference
            ) {
                ForEach(TemperatureUnitPreference.allCases, id: \.self) { preference in
                    Text(preference.localizedTitle).tag(preference)
                }
            }
        } header: {
            Text(OBALoc(
                "settings_controller.weather_section.title",
                value: "Weather",
                comment: "Settings > Weather section title"
            ))
        }
    }

    // MARK: - Arrival & Departure Display

    private var arrivalDisplaySection: some View {
        Section {
            Picker(OBALoc("settings_controller.arrival_filter.title", value: "Show Departures", comment: "Title for the departure filter setting row"), selection: $viewModel.arrivalDepartureFilter) {
                ForEach(ArrivalDepartureFilter.allCases, id: \.self) { filter in
                    Text(filter.displayTitle).tag(filter)
                }
            }
            Toggle(
                OBALoc("settings_controller.arrival_display_section.highlight_trip", value: "Highlight your trip on stop pages", comment: "Settings > Arrival & Departure Display > Toggle that highlights the rider's trip in a stop's departures when they open that stop from the trip"),
                isOn: $viewModel.highlightsTransferTrip
            )
            Toggle(
                OBALoc("settings_controller.arrival_display_section.region_time_zone", value: "Show times in region time zone", comment: "Settings > Arrival & Departure Display > Opt-in toggle for displaying arrival clocks in the transit region's time zone"),
                isOn: $viewModel.showsRegionTimeZone
            )
            Stepper(value: $viewModel.yellowDelayMinutes, in: 1...(viewModel.redDelayMinutes - 1)) {
                Text(String.localizedStringWithFormat(
                    OBALoc("settings_controller.trip_delay.yellow", value: "Yellow on map from %d min late", comment: "Minimum delay for a yellow trip line"),
                    viewModel.yellowDelayMinutes
                ))
            }
            Stepper(value: $viewModel.redDelayMinutes, in: (viewModel.yellowDelayMinutes + 1)...60) {
                Text(String.localizedStringWithFormat(
                    OBALoc("settings_controller.trip_delay.red", value: "Red on map from %d min late", comment: "Minimum delay for a red trip line"),
                    viewModel.redDelayMinutes
                ))
            }
        } header: {
            Text(OBALoc("settings_controller.arrival_display_section.title", value: "Arrival & Departure Display", comment: "Settings section title for controlling which arrivals/departures are shown"))
        } footer: {
            Text(OBALoc(
                "settings_controller.arrival_display_section.footer",
                value: "Trip highlight: when you open a stop from a trip, that trip's departure is highlighted on the stop page. Region time zone: clock times use the transit region's zone, with a short badge when your phone differs. Both are independent.",
                comment: "Settings > Arrival & Departure Display > Footer describing the trip highlight and region time zone toggles"
            ))
        }
    }

    // MARK: - Layout

    private var layoutSection: some View {
        Section {
            Toggle(OBALoc("settings_controller.layout_section.classic_tab_bar", value: "Classic tab bar layout", comment: "Settings > Layout section > Toggle that replaces the full-screen map and sliding panel with the tab bar layout from earlier versions of the app"), isOn: $viewModel.usesClassicTabBarLayout)
        } header: {
            Text(OBALoc("settings_controller.layout_section.title", value: "Layout", comment: "Settings > Layout section title. The section chooses how the app's main screen is arranged."))
        } footer: {
            Text(OBALoc("settings_controller.layout_section.footer", value: "Uses the tab bar from earlier versions instead of the full-screen map with a sliding panel.", comment: "Settings > Layout section footer explaining the Classic tab bar layout toggle"))
        }
    }

    // MARK: - Experimental

    private var experimentalSection: some View {
        Section {
            // Only the classic layout's map clusters stops; the panel's ignores this.
            if viewModel.usesClassicTabBarLayout {
                Toggle(OBALoc("settings_controller.experimental_section.cluster_stops", value: "Group nearby stops on the map", comment: "Settings > Experimental section > Toggle that merges overlapping stop pins on the map into a single numbered pin"), isOn: $viewModel.clustersStops)
            }
            Toggle(OBALoc("settings_controller.experimental_section.estimate_vehicle_positions", value: "Estimate where vehicles are now", comment: "Settings > Experimental section > Toggle that moves a followed trip's vehicle along its route between real-time updates, instead of showing it where it last reported"), isOn: $viewModel.estimatesVehiclePositions)
        } header: {
            Text(OBALoc("settings_controller.experimental_section.title", value: "Experimental", comment: "Settings > Experimental section title"))
        }
    }

    // MARK: - Accessibility

    private var accessibilitySection: some View {
        Section(OBALoc("settings_controller.accessibility_section.title", value: "Accessibility", comment: "Settings > Accessibility section title")) {
            Toggle(OBALoc("settings_controller.accessibility_section.enable_reload_haptic", value: "Haptic feedback on reload", comment: "Settings > Accessibility section > Haptic feedback on reload"), isOn: $viewModel.hapticFeedbackOnReload)
            Toggle(OBALoc("settings_controller.accessibility_section.default_full_sheet_voiceover", value: "Always show full sheet on Voiceover", comment: "Settings > Accessibility section > Always show full sheet on Voiceover"), isOn: $viewModel.alwaysShowsFullSheetOnVoiceOver)
            Toggle(OBALoc("settings_controller.accessibility_section.show_stop_annotation_labels", value: "Show route labels on the map", comment: "Settings > Accessibility section > Show route labels on the map"), isOn: $viewModel.showsStopAnnotationLabels)
            Toggle(OBALoc("settings_controller.accessibility_section.reduce_stop_colors", value: "Reduce colors on stop page", comment: "Settings > Accessibility section > Toggle that renders stop page route badges as a thin color bar beside plain text instead of a colored square"), isOn: $viewModel.reducesStopColors)
            Toggle(OBALoc("settings_controller.accessibility_section.compact_stop_trip", value: "Compact stop and trip pages", comment: "Settings > Accessibility > Toggle that tightens spacing on the new stop and trip screens"), isOn: $viewModel.compactsStopAndTripPages)
        }
    }

    // MARK: - Walking Speed

    private var walkingSpeedSection: some View {
        Section {
            Picker(OBALoc("settings_controller.walking_speed.title", value: "Walking speed", comment: "Settings > Walking Speed section > Speed picker"), selection: $viewModel.walkingSpeed) {
                ForEach(WalkingSpeedPreset.allCases, id: \.self) { preset in
                    Text(preset.localizedTitle).tag(preset)
                }
            }
            .disabled(viewModel.speedSyncText != nil && viewModel.walkingSpeedIsSynced)
            if let text = viewModel.speedSyncText {
                speedSyncToggle(text.toggleTitle, isOn: $viewModel.walkingSpeedIsSynced)
            }
        } header: {
            Text(OBALoc("settings_controller.walking_speed_section.title", value: "Walking Speed", comment: "Settings > Walking Speed section title"))
        } footer: {
            if let text = viewModel.speedSyncText {
                Text(text.walkingFooter)
            }
        }
    }

    /// A switch that turns on speed sync, marked with a glyph so the integration is
    /// identifiable at a glance.
    private func speedSyncToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: "heart.fill")
                    .foregroundStyle(.pink)
            }
        }
    }

    // MARK: - Bike Mode

    private var bikeModeSection: some View {
        Section {
            Toggle(OBALoc("settings_controller.bike_mode.title", value: "Bike Mode", comment: "Settings > Bike Mode > on/off toggle"), isOn: $viewModel.bikeModeEnabled)
            if let text = viewModel.speedSyncText {
                speedSyncToggle(text.toggleTitle, isOn: $viewModel.bikeSpeedIsSynced)
            }
        } header: {
            Text(OBALoc("settings_controller.bike_mode_section.title", value: "Bike Mode", comment: "Settings > Bike Mode section title"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(OBALoc("settings_controller.bike_mode_section.footer", value: "Uses a faster travel speed for walk-time estimates, arrival ETAs, and the Stop page.", comment: "Settings > Bike Mode section footer"))
                if let text = viewModel.speedSyncText {
                    Text(text.bikeFooter)
                }
            }
        }
    }

    // MARK: - Surveys and Privacy

    private var surveySection: some View {
        Section(OBALoc("settings_controller.survey_section.title", value: "Surveys", comment: "Settings > Surveys section title")) {
            Toggle(OBALoc("settings_controller.survey_section.always_show_on_stops", value: "Always show on stops", comment: "Settings > Surveys section > Always show surveys on stops"), isOn: $viewModel.alwaysShowsSurveysOnStops)
        }
    }

    private var privacySection: some View {
        Section(OBALoc("settings_controller.privacy_section.title", value: "Privacy", comment: "Settings > Privacy section title")) {
            Toggle(OBALoc("settings_controller.privacy_section.reporting_enabled", value: "Send usage data to developer", comment: "Settings > Privacy section > Send usage data"), isOn: $viewModel.reportingEnabled)
        }
    }

    // MARK: - Feedback (debug only)

    private var feedbackSection: some View {
        Section {
            Toggle(OBALoc("settings_controller.feedback_section.always_show", value: "Always show feedback prompt", comment: "Settings > Feedback section > Debug toggle that bypasses the prompt's gating"), isOn: $viewModel.alwaysShowsFeedbackPrompt)
            Button(OBALoc("settings_controller.feedback_section.reset", value: "Reset feedback prompt state", comment: "Settings > Feedback section > Clears all feedback prompt bookkeeping"), action: viewModel.resetFeedbackPrompt)
        } header: {
            Text(OBALoc("settings_controller.feedback_section.title", value: "Feedback", comment: "Settings > Feedback section title"))
        } footer: {
            Text(OBALoc(
                "settings_controller.feedback_section.footer",
                value: "Resetting clears the saved prompt state but leaves this toggle turned on.",
                comment: "Settings > Feedback section > Footer noting that resetting the prompt state does not turn the debug toggle off"
            ))
        }
    }

    // MARK: - Debug

    private var debugSection: some View {
        Section(OBALoc("settings_controller.debug_section.title", value: "Debug", comment: "Settings > Debug section title")) {
            Toggle(OBALoc("settings_controller.debug_section.debug_mode", value: "Debug Mode", comment: "Settings > Debug section > Debug mode"), isOn: $viewModel.debugMode)

            if viewModel.debugMode {
                Toggle(OBALoc("settings_controller.debug_section.always_refresh_regions", value: "Refresh regions on every launch", comment: "Settings > Debug section > Refresh regions on every launch"), isOn: $viewModel.alwaysRefreshesRegionsOnLaunch)

                Toggle(OBALoc("settings_controller.debug_section.show_raw_vehicle_fix", value: "Show reported vehicle positions", comment: "Settings > Debug section > Toggle that draws a vehicle's last reported GPS position and the server's position beside its estimated marker"), isOn: $viewModel.showsRawVehicleFix)

                if viewModel.canCrash {
                    Button(action: viewModel.crashApp) {
                        HStack {
                            Text(OBALoc("more_controller.debug_section.crash_row", value: "Crash the app", comment: "Title for a button that will crash the app."))
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }

                let pushIDTitle = OBALoc("more_controller.debug_section.push_id.title", value: "Push ID", comment: "Title for the Push Notification ID row in the More Controller")
                if let pushUserID = viewModel.pushUserID {
                    CopyableValueRow(title: pushIDTitle, value: pushUserID, truncatesValue: true)
                } else {
                    LabeledContent(pushIDTitle, value: OBALoc("more_controller.debug_section.push_id.not_available", value: "Not available", comment: "This is displayed instead of the user's push ID if the value is not available."))
                }

                LabeledContent(OBALoc("settings_controller.debug_section.test_device_description", value: "Test Device Name", comment: "Settings > Debug section > Name identifying this device for test push notifications")) {
                    TextField(
                        OBALoc("settings_controller.debug_section.test_device_description.placeholder", value: "e.g. Aaron's iPhone", comment: "Placeholder example for the test device name field"),
                        text: $viewModel.testDeviceName
                    )
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                }

                Toggle(OBALoc("settings_controller.alerts_section.display_test_alerts", value: "Display test alerts", comment: "Settings > Debug section > Display test alerts"), isOn: $viewModel.displaysTestAlerts)
                    .disabled(!viewModel.hasTestDeviceName)
            }
        }
    }
}

/// Transfers `userdefaults.xml` lazily when the native SwiftUI share sheet is presented.
private nonisolated struct ExportedSettingsFile: Transferable, Sendable {
    let exportURL: @MainActor @Sendable () throws -> URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .xml) { item in
            let url = try await item.exportURL()
            return SentTransferredFile(url)
        }
    }
}

/// Transfers `backup.obabackup` lazily when the native SwiftUI share sheet is presented.
private nonisolated struct ExportedBackupFile: Transferable, Sendable {
    let exportURL: @MainActor @Sendable () throws -> URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            let url = try await item.exportURL()
            return SentTransferredFile(url)
        }
    }
}

//
//  StopDeparturesBuilder.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Assembles `StopDeparturesSections`, the trip panel and the row actions from
/// a `StopViewModel`.
///
/// `StopDeparturesSections` takes around forty arguments, and both Stop page
/// presentations — the pushed `StopPageView` and the map's
/// `StopDetailsSheetView` — need the same forty. Building that list in each view
/// meant every departure-row behaviour existed twice: the alarm-toggle branch,
/// the collapse-accordions-on-sort-change side effect, the donation dismissal.
/// A change applied to one was invisible from the other.
///
/// So the assembly lives here instead, and the views supply only what genuinely
/// differs between them (`onRetry`, and the `@State` they own).
@MainActor
struct StopDeparturesBuilder {
    let viewModel: StopViewModel
    let navigation: StopPageNavigationHandler
    /// The app-group suite, for the "last used sort" seed the mode toggle writes.
    let userDefaults: UserDefaults

    /// The one behaviour that legitimately differs: the pushed page just
    /// refreshes, while the sheet's version holds a spinner up for a minimum
    /// duration so the tap has a visible result.
    let onRetry: () -> Void

    @Binding var expandedGroupID: String?
    @Binding var donationHidden: Bool
    @Binding var pastCollapsed: Bool

    /// Whether the stale-arrivals notice repeats the "Updated: …" line. The
    /// map sheet has no other freshness on screen; the pushed page shows it in
    /// its header and toolbar already.
    var showsFreshnessInStaleNotice = false

    /// The map sheet's shorter list; see `StopDeparturesSections.isCondensed`.
    var isCondensed = false

    /// - Parameter walkTime: passed in rather than re-read off the view model,
    ///   so the header chip, the chronological partition and the walk divider
    ///   all render one snapshot of a value that moves with the user's location.
    func sections(content: StopPageContent, walkTime: WalkTimeInfo?) -> StopDeparturesSections {
        StopDeparturesSections(
            content: content,
            survey: viewModel.currentSurvey,
            serviceAlerts: viewModel.stopArrivals?.serviceAlerts ?? [],
            onDemandServices: viewModel.onDemandServices,
            stationSiblings: viewModel.stationSiblings,
            sortType: viewModel.stopPreferences.sortType,
            walkMinutes: walkTime?.walkMinutes,
            // Read straight off the view model, unlike `walkTime`: it has no
            // location-drift-within-one-render-pass concern to guard against,
            // so there's no snapshot-consistency reason to thread it through
            // the caller too.
            isBikeMode: viewModel.isBikeModeEnabled,
            pillDirections: navigation.pillDirections,
            minutesAfter: viewModel.minutesAfter,
            isBrokenBookmark: viewModel.isBrokenBookmark,
            errorText: viewModel.operationErrorMessage,
            staleNoticeStatusText: showsFreshnessInStaleNotice && !viewModel.statusText.isEmpty ? viewModel.statusText : nil,
            showsDonation: content.hasLoadedArrivals && viewModel.shouldRequestDonations && !donationHidden,
            isLoadMoreExhausted: viewModel.isLoadMoreExhausted,
            isLoading: viewModel.isLoading,
            pastCollapsed: pastCollapsed,
            expandedGroupID: expandedGroupID,
            highlightedDepartureID: TransferTripHighlight.departureID(in: content.departures, context: viewModel.transferContext),
            statusProvider: statusProvider,
            alarmLookup: { viewModel.alarm(for: $0) },
            alarmLeadTime: { viewModel.alarmLeadTimeMinutes($0) },
            canAlarm: { viewModel.canCreateAlarm(for: $0) },
            actionsProvider: makeActions(for:),
            onSurveyNext: submitSurveyAnswer(_:),
            onSurveyDismiss: { viewModel.dismissCurrentSurvey() },
            onSurveyExternal: launchExternalSurvey,
            onDonate: navigation.showDonation,
            onDonationClose: hideDonation,
            onSelectAlert: navigation.showAlertDetail,
            onSelectOnDemandService: navigation.showOnDemandService,
            onSelectStationSibling: navigation.showStop,
            onChangeMode: change(sortType:),
            onTogglePast: togglePast,
            onToggleGroup: toggleExpandedGroup(_:),
            onSelectDeparture: navigation.showTrip,
            onAlarmToggle: toggleAlarm(for:),
            onRetry: onRetry,
            onShowAllRoutes: { viewModel.isListFiltered = false },
            onShowAllDepartureTypes: { viewModel.updateArrivalDepartureFilter(.all) },
            onLoadMore: loadMore,
            isCondensed: isCondensed
        )
    }

    // MARK: - List actions

    private func submitSurveyAnswer(_ answer: String) {
        Task { await viewModel.submitHeroAnswer(answer, stopLocation: viewModel.stop?.coordinate) }
    }

    private func launchExternalSurvey() {
        viewModel.launchExternalSurvey(viewModel.currentSurvey, onFailure: navigation.showExternalSurveyError)
    }

    /// Drops the card as soon as the user actually hides it, rather than waiting
    /// for the next refresh to re-read `shouldRequestDonations`.
    private func hideDonation() {
        navigation.dismissDonation { donationHidden = true }
    }

    /// Switching modes collapses the open route card, then persists the choice
    /// as the app-wide "last used" seed.
    func change(sortType: StopSort) {
        withAnimation {
            expandedGroupID = nil
            userDefaults.set(sortType.rawValue, forKey: StopPageLifecycleKeys.lastUsedStopSort)
            viewModel.updateSortType(sortType)
        }
    }

    func togglePast() {
        withAnimation { pastCollapsed.toggle() }
    }

    private func toggleExpandedGroup(_ groupID: String) {
        withAnimation(.snappy) {
            expandedGroupID = expandedGroupID == groupID ? nil : groupID
        }
    }

    private func toggleAlarm(for departure: ArrivalDeparture) {
        guard !viewModel.isCancelInFlight(for: departure) else { return }
        if viewModel.alarm(for: departure) != nil {
            Task {
                guard await viewModel.cancelAlarm(for: departure) else { return }
                AccessibilityNotification.Announcement(AlarmVisitIdentity.removedAnnouncement).post()
            }
        } else {
            navigation.showAlarmPicker(departure)
        }
    }

    private func loadMore() {
        Task { await viewModel.loadMoreDepartures() }
    }

    // MARK: - Row plumbing

    /// A saved prediction is no longer live, so offline rows don't get the
    /// real-time treatment, as on the bookmark cards.
    var statusProvider: (ArrivalDeparture) -> DepartureStatus {
        guard viewModel.savedArrivals != nil else { return { DepartureStatus(arrivalDeparture: $0) } }
        return { _ in DepartureStatus(isRealTime: false, scheduleStatus: .unknown, deviationMinutes: 0) }
    }

    func makeActions(for departure: ArrivalDeparture) -> DepartureRowActions {
        DepartureRowActions(
            canAlarm: viewModel.canCreateAlarm(for: departure),
            hasAlarm: viewModel.alarm(for: departure) != nil,
            onAlarmToggle: { toggleAlarm(for: departure) },
            onSchedule: { navigation.showScheduleForRoute(departure) },
            onBookmark: { navigation.showBookmarkEditor(departure) },
            onShowTrip: { navigation.showTrip(departure) },
            onShareTrip: { navigation.shareTrip(departure) },
            makePreview: { navigation.makeTripPreview(departure) }
        )
    }
}

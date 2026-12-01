//
//  BookmarkActions.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import ActivityKit
import OBAKitCore

/// Bookmark row actions shared by the Bookmarks tab (`BookmarksViewController`)
/// and the Bookmarks index sheet (`BookmarksSheetView`).
///
/// Holds no view model and presents nothing: arrivals are passed in, deletion is
/// performed by the caller's view model, and the bookmark editor is *built* here
/// but presented by whoever asked for it. That's what lets a `UIViewController`
/// and a SwiftUI view share one implementation — the tab presents via
/// `viewRouter`, the sheet via `.sheet(item:)`.
@MainActor
final class BookmarkActions {

    /// What `startLiveActivity` did. Failure is returned rather than alerted:
    /// `showLiveActivityErrorAlert()` is a `UIViewController` extension, so the
    /// tab raises a `UIAlertController` while the sheet raises a SwiftUI `.alert`.
    enum TrackResult: Equatable {
        case started
        case promotedExisting
        case failed
    }

    private let application: Application

    init(application: Application) {
        self.application = application
    }

    // MARK: - Deletion

    /// Reports the remove-bookmark analytics event. The caller still performs
    /// the delete on its own view model.
    func reportDeletion(of bookmark: Bookmark) {
        guard let routeID = bookmark.routeID, let headsign = bookmark.tripHeadsign else { return }

        application.analytics?.reportEvent(
            pageURL: "app://localhost/bookmarks",
            label: AnalyticsLabels.removeBookmark,
            value: AnalyticsLabels.addRemoveBookmarkValue(
                routeID: routeID,
                headsign: headsign,
                stopID: bookmark.stopID))
    }

    // MARK: - Pinning

    /// Toggles the pinned state of `bookmark` in the user data store.
    func togglePin(for bookmark: Bookmark) {
        setPinned(!bookmark.isPinned, for: bookmark)
    }

    /// Sets the pinned state of `bookmark` in the user data store.
    func setPinned(_ isPinned: Bool, for bookmark: Bookmark) {
        application.userDataStore.setPinned(isPinned, for: bookmark)
    }

    // MARK: - Bookmark Editor

    /// Builds the bookmark editor inside a navigation controller. Presentation
    /// is the caller's job.
    func makeBookmarkEditor(for bookmark: Bookmark, delegate: BookmarkEditorDelegate) -> UINavigationController {
        let editor = EditBookmarkViewController(
            application: application,
            stop: bookmark.stop,
            bookmark: bookmark,
            delegate: delegate
        )
        return UINavigationController(rootViewController: editor)
    }

    // MARK: - Live Activities

    /// The route name/headsign pair stored in a Live Activity's `StaticData`.
    /// Creation and reconciliation must apply the same fallbacks — comparing
    /// raw optionals against these stored values would never match a bookmark
    /// whose route name or headsign is missing.
    static func liveActivityKeys(for bookmark: Bookmark) -> (routeShortName: String, routeHeadsign: String) {
        // Use structured properties directly from the Bookmark model instead of parsing
        // the display name, which would break on hyphenated route names like "A-Line".
        (bookmark.routeShortName ?? bookmark.name, bookmark.tripHeadsign ?? "")
    }

    /// The `StaticData` stored when Track is tapped on a bookmark row.
    ///
    /// Bookmark identity is stop + route + headsign only. `tripID` is left empty
    /// so duplicate guards reconcile across refresh rollovers and so refresh uses
    /// the unpinned multi-arrival builder. Trip pinning belongs on the stop-page
    /// start path, where the rider picks a specific vehicle.
    static func liveActivityStaticData(
        for bookmark: Bookmark,
        regionID: Int,
        arrivalDepartures: [ArrivalDeparture]
    ) -> TripAttributes.StaticData {
        let (routeShortName, routeHeadsign) = liveActivityKeys(for: bookmark)
        return TripAttributes.StaticData(
            routeShortName: routeShortName,
            routeHeadsign: routeHeadsign,
            stopID: bookmark.stopID,
            routeColorHex: arrivalDepartures.first?.route?.color?.toHex(),
            regionID: regionID,
            tripID: ""
        )
    }

    /// The arrival that should drive OBACloud re-registration metadata for a
    /// running activity on relaunch.
    ///
    /// Prefer the pinned `staticData.tripID` when present and still in the list;
    /// otherwise the soonest bookmark arrival. Kept in lockstep with
    /// `buildRefreshContentState`'s pin lookup so push registration can't drift
    /// onto a different vehicle than the Lock Screen card while the pin holds.
    static func refreshPrimaryArrival(
        for staticData: TripAttributes.StaticData,
        arrivalDepartures: [ArrivalDeparture]
    ) -> ArrivalDeparture? {
        if !staticData.tripID.isEmpty,
           let tracked = arrivalDepartures.first(where: { $0.tripID == staticData.tripID }) {
            return tracked
        }
        return arrivalDepartures.first
    }

    /// Builds refreshed content for a running bookmark Live Activity.
    ///
    /// Stop-page activities carry a pinned `tripID` in `StaticData` and keep
    /// following that vehicle. Bookmark activities leave `tripID` empty and show
    /// up to the soonest three same-bookmark arrivals. When a pin is set but
    /// that trip has left the list, fall back to the unpinned builder
    /// (degradation) rather than silently re-pinning the soonest arrival.
    static func buildRefreshContentState(
        for staticData: TripAttributes.StaticData,
        arrivalDepartures: [ArrivalDeparture]
    ) -> TripAttributes.ContentState? {
        guard !arrivalDepartures.isEmpty else { return nil }
        if !staticData.tripID.isEmpty,
           let tracked = arrivalDepartures.first(where: { $0.tripID == staticData.tripID }) {
            return buildContentState(from: arrivalDepartures, matching: tracked)
        }
        return buildContentState(from: arrivalDepartures)
    }

    /// Builds content from whatever arrivals a bookmark row has loaded, or `nil`
    /// when it has none — the bookmark paths have no single departure to fall
    /// back on, so an empty list really is a failure for them.
    static func buildContentState(from arrivalDepartures: [ArrivalDeparture]) -> TripAttributes.ContentState? {
        guard !arrivalDepartures.isEmpty else {
            return nil
        }
        return contentState(from: arrivalDepartures)
    }

    /// Builds content for the trip the rider actually tracked.
    ///
    /// Pins by `tripID` so Track follows that vehicle's ETA (#1334), not the
    /// next same-route/headsign arrival. If the stop list no longer contains
    /// that trip, fall back to the tapped departure alone.
    ///
    /// Non-optional on purpose. When the stop list no longer contains the tracked
    /// trip — stale data, or a list that never loaded — this falls back to
    /// `departure` itself, so there is always at least one arrival to show and
    /// callers need no failure branch.
    static func buildContentState(
        from arrivalDepartures: [ArrivalDeparture],
        matching departure: ArrivalDeparture
    ) -> TripAttributes.ContentState {
        let sameTrip = arrivalDepartures
            .filter { $0.id == departure.id }
            .sorted { $0.arrivalDepartureDate < $1.arrivalDepartureDate }
        let source = sameTrip.isEmpty ? [departure] : sameTrip
        return contentState(from: source)
    }

    /// Maps the soonest three arrivals into the Live Activity payload.
    ///
    /// Internal rather than private because the trip page starts from a single
    /// `ArrivalDeparture` with no stop list to filter (#1393). It wants this
    /// mapping and not `buildContentState(from:matching:)`, whose headsign warning
    /// describes a direction-mixing risk that a one-element list cannot have —
    /// logging it there would assert something permanently untrue.
    ///
    /// - Precondition: `arrivalDepartures` is non-empty. Every entry point
    ///   establishes that — by guarding, by falling back to the tracked
    ///   departure, or by passing that departure directly — which is why only the
    ///   guarding one returns an `Optional`.
    static func contentState(from arrivalDepartures: [ArrivalDeparture]) -> TripAttributes.ContentState {
        // Documented above, and unenforced until this became internal: the
        // guarding wrapper used to be the only way in. An empty array yields a
        // card with no arrivals rather than being refused, so say so in debug
        // rather than shipping a blank Live Activity.
        assert(!arrivalDepartures.isEmpty, "contentState(from:) needs at least one arrival")

        let arrivals = arrivalDepartures.prefix(3).map { arrDep in
            TripAttributes.ContentState.ArrivalInfo(
                departureTime: Int(arrDep.arrivalDepartureDate.timeIntervalSince1970),
                scheduleStatus: .init(arrDep.scheduleStatus),
                scheduleDeviation: arrDep.deviationFromScheduleInMinutes * 60,
                isArrival: arrDep.arrivalDepartureStatus == .arriving
            )
        }
        return TripAttributes.ContentState(arrivals: Array(arrivals))
    }

    @discardableResult
    func startLiveActivity(for bookmark: Bookmark, arrivalDepartures: [ArrivalDeparture]) -> TrackResult {
        let staticData = Self.liveActivityStaticData(
            for: bookmark,
            regionID: application.currentRegion?.regionIdentifier ?? 0,
            arrivalDepartures: arrivalDepartures
        )

        // Tapping Track again on a bookmark that is already tracked — or tracking
        // the same trip from the stop page — would otherwise mint a second
        // activity for one stop, leaving the user with duplicate Lock Screen
        // cards and duplicate OBACloud push registrations. Re-Track still needs
        // to promote the existing activity: after A→B the Island is on B with A
        // demoted to 0, so tapping Track on A again must bump A (not just toast).
        // Built before the duplicate check so a re-Track can install it: the rider
        // has asked for this trip while the app holds current arrivals, and the
        // running card would otherwise keep whatever the last push left (#1390).
        // Still optional here — a nil simply leaves the promotion score-only,
        // which is what it always was.
        let freshContentState = Self.buildContentState(from: arrivalDepartures)

        if let existing = Activity<TripAttributes>.running(matching: staticData) {
            Logger.info("Live Activity already running for stop \(staticData.stopID) route \(staticData.routeShortName); promoting instead of duplicating.")
            let existingID = existing.id
            Task {
                await Activity<TripAttributes>.promoteToDynamicIsland(
                    activityID: existingID,
                    state: freshContentState
                )
            }
            showLiveActivityStartedToast()
            return .promotedExisting
        }

        guard let contentState = freshContentState else {
            // Shouldn't happen — the context menu only offers Track once arrival
            // data has loaded — but if data was cleared between the menu render
            // and the tap, tell the user rather than silently doing nothing.
            Logger.error("Failed to build content state for Live Activity")
            return .failed
        }

        do {
            let activity = try Activity<TripAttributes>.requestProminent(
                staticData: staticData,
                state: contentState,
                userDefaults: application.userDefaults
            )
            trackLiveActivity(activity, arrivalDepartures: arrivalDepartures)
            Logger.info("Started Live Activity with ID: \(activity.id)")
            showLiveActivityStartedToast()
            return .started
        } catch {
            Logger.error("Failed to start Live Activity: \(error)")
            return .failed
        }
    }

    /// Shared by the start path and the already-tracking guard, so a duplicate
    /// tap gets the same confirmation the first tap did rather than silently
    /// appearing to do nothing.
    private func showLiveActivityStartedToast() {
        let message = OBALoc("live_activity.started.title", value: "Tracking on Lock Screen", comment: "Toast shown when a Live Activity starts on the Lock Screen")
        ProgressHUD.showSuccessAndDismiss(message: message)
    }

    /// Hands `activity` to the app-scoped tracker, which owns the push-token and lifecycle
    /// observers. They deliberately outlive this controller — and every other screen — so that an
    /// activity is unregistered when it actually ends rather than when a view controller happens
    /// to be deallocated. See `LiveActivityTracker`.
    private func trackLiveActivity(_ activity: Activity<TripAttributes>, arrivalDepartures: [ArrivalDeparture]) {
        application.liveActivityTracker.track(
            activity: activity,
            metadata: .init(arrivalDepartures.first)
        )
    }
}

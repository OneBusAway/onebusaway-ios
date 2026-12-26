//
//  EditBookmarkViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore

/// Describes what is being bookmarked. Using a tagged enum instead of two optionals
/// makes the dual-nil state unrepresentable at the call site.
enum BookmarkSource {
    case stop(Stop)
    case arrivalDeparture(ArrivalDeparture)

    var dataObjectName: String {
        switch self {
        case .stop(let stop):
            return Formatters.formattedTitle(stop: stop)
        case .arrivalDeparture(let arrival):
            return arrival.routeAndHeadsign
        }
    }

    /// The departure a trip bookmark is built from; `nil` for a stop bookmark.
    var arrivalDeparture: ArrivalDeparture? {
        if case .arrivalDeparture(let arrival) = self { return arrival }
        return nil
    }

    /// The default bookmark name once a destination is chosen, e.g.
    /// "Pine St → Main St (10)". Falls back to `dataObjectName` without one,
    /// or when the boarding stop did not resolve.
    func dataObjectName(destination: Stop?) -> String {
        guard let destination, let arrival = arrivalDeparture, let boardingStop = arrival.stop else { return dataObjectName }
        let format = OBALoc("edit_bookmark_controller.destination_default_name_fmt", value: "%1$@ → %2$@ (%3$@)", comment: "Default name for a trip bookmark with a destination stop. 1st placeholder is the boarding stop's name, 2nd is the destination stop's name, 3rd is the route's short name, e.g. 'Pine St → Main St (10)'.")
        return String(format: format, boardingStop.name, destination.name, arrival.routeDisplayName)
    }

    /// Stop ID the bookmark will (or already does) request arrivals for.
    var stopID: StopID {
        switch self {
        case .stop(let stop):
            return stop.id
        case .arrivalDeparture(let arrival):
            return arrival.stopID
        }
    }
}

/// Outcome of validating a save. New vs existing is a separate case so a
/// `(bookmark, isNew)` pair can never disagree (#1145).
enum SaveOutcome {
    case regionUnavailable
    case stopUnavailable
    case readyToSaveNew(Bookmark)
    case readyToSaveExisting(Bookmark)
    case duplicateRequiresConfirmation(Bookmark)
}

/// User response to the duplicate-bookmark alert. Cancel must not persist or
/// fire analytics (#1145 / #1138).
enum DuplicateBookmarkDecision {
    case cancelled
    case createDuplicate(Bookmark)
}

/// Shared ViewModel for creating and editing a single bookmark.
///
/// Owns: the form's state (name, Today View switch, group), the groups offered, duplicate
/// detection against the data store, and bookmark persistence (including the
/// `addBookmark` analytics event for new trip bookmarks).
@MainActor
@Observable
final class EditBookmarkViewModel {

    // MARK: - Form State

    /// The name field's text. Blank saves as the transit-derived name.
    var name: String

    /// Optional boarding instructions entered by the rider.
    var note: String

    /// The "Show in Today View widget" switch.
    var isFavorite: Bool

    /// The checked group, or `nil` for (No Group).
    var selectedGroupID: UUID?

    /// The destination stop chosen for a new trip bookmark, if any (#1080).
    private(set) var destinationStop: Stop?

    /// The groups offered in the picker, in display order. Refreshed when the
    /// rider adds one, since `BookmarkGroup` isn't observable.
    private(set) var groups: [BookmarkGroup]

    // MARK: - Static Context

    /// `true` when creating a new bookmark; `false` when editing an existing one.
    var isAddMode: Bool {
        if case .add = mode { return true }
        return false
    }

    /// Transit-derived name (stop title or route + headsign, plus the
    /// destination when one is chosen). Used as the fallback when the user
    /// leaves the name field empty.
    private var dataObjectName: String {
        source.dataObjectName(destination: destinationStop)
    }

    /// Whether the rider can pick a destination stop: only when creating a trip bookmark.
    /// A saved bookmark's destination is part of its identity, like its route.
    var canChooseDestination: Bool {
        isAddMode && source.arrivalDeparture != nil
    }

    /// The departure the destination picker lists stops for.
    var destinationPickerArrivalDeparture: ArrivalDeparture? {
        canChooseDestination ? source.arrivalDeparture : nil
    }

    /// The destination name to show: the one being chosen, or the saved bookmark's.
    var destinationName: String? {
        destinationStop?.name ?? existingDestinationName
    }

    /// Whether the form shows the destination section at all.
    var showsDestinationSection: Bool {
        canChooseDestination || existingDestinationName != nil
    }

    /// The saved bookmark's destination, shown read-only in edit mode.
    private let existingDestinationName: String?

    /// Stop ID used for arrivals-and-departures requests. Shown in the editor
    /// so a broken bookmark can be identified without trial-and-error deletes (#1421).
    let stopID: StopID

    // MARK: - Private

    private enum Mode {
        case add
        case edit(Bookmark)
    }

    @ObservationIgnored private let application: Application
    @ObservationIgnored private let source: BookmarkSource
    @ObservationIgnored private let mode: Mode

    // MARK: - Init

    init(application: Application, source: BookmarkSource, bookmark: Bookmark?) {
        self.application = application
        self.source = source
        self.mode = bookmark.map(Mode.edit) ?? .add
        self.existingDestinationName = bookmark.flatMap { $0.hasDestination ? $0.destinationStopName : nil }
        self.stopID = bookmark?.stopID ?? source.stopID
        self.name = bookmark?.name ?? source.dataObjectName
        self.note = bookmark?.note ?? ""
        self.isFavorite = bookmark?.isFavorite ?? true

        let groups = application.userDataStore.bookmarkGroups
        self.groups = groups
        // The store's view of the bookmark's group, not `bookmark.groupID`: the
        // rider may have moved it on another screen since it was handed to us.
        // A group that no longer exists shows as (No Group).
        let storedGroupID = bookmark.flatMap { application.userDataStore.findBookmark(id: $0.id)?.groupID }
        self.selectedGroupID = groups.contains { $0.id == storedGroupID } ? storedGroupID : nil
    }

    // MARK: - Destination

    /// Sets (or, with `nil`, clears) the destination of a new trip bookmark.
    ///
    /// A name the rider hasn't touched follows the destination, so the default
    /// says where the trip goes; a name they typed is left alone.
    func setDestination(_ stop: Stop?) {
        guard canChooseDestination else { return }

        let previousDefault = dataObjectName
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        destinationStop = stop

        if trimmedName.isEmpty || trimmedName == previousDefault {
            name = dataObjectName
        }
    }

    // MARK: - Groups

    /// Creates a group named `name`, appended after the existing ones, offers it
    /// in the picker, and checks it. Blank names are ignored.
    func addGroup(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let group = BookmarkGroup(name: name, sortOrder: Int.max)
        application.userDataStore.upsert(bookmarkGroup: group)
        groups = application.userDataStore.bookmarkGroups
        selectedGroupID = group.id
    }

    // MARK: - Save

    /// Validates that a region is available and, in add mode, builds the `Bookmark`
    /// from the form's `name` and destination and checks for duplicates against the
    /// data store.
    ///
    /// Does NOT mutate the existing bookmark or write to the data store;
    /// `persistNew` and `persistExisting` apply the form values.
    func prepareToSave() -> SaveOutcome {
        guard let region = application.currentRegion else { return .regionUnavailable }

        switch mode {
        case .add:
            let bookmark: Bookmark
            switch source {
            case .stop(let stop):
                bookmark = Bookmark(name: resolvedName, regionIdentifier: region.regionIdentifier, stop: stop)
            case .arrivalDeparture(let ad):
                guard let stop = ad.stop else { return .stopUnavailable }
                bookmark = Bookmark(name: resolvedName, regionIdentifier: region.regionIdentifier, arrivalDeparture: ad, stop: stop, destinationStop: destinationStop)
            }
            if application.userDataStore.checkForDuplicates(bookmark: bookmark) {
                return .duplicateRequiresConfirmation(bookmark)
            }
            return .readyToSaveNew(bookmark)
        case .edit(let bookmark):
            return .readyToSaveExisting(bookmark)
        }
    }

    /// Applies the form's `name` and `isFavorite` to a new `bookmark`, saves it into
    /// `selectedGroupID`'s group, and reports `addBookmark` for a trip bookmark.
    func persistNew(_ bookmark: Bookmark) {
        persist(bookmark, reportAddAnalytics: true)
    }

    /// Like `persistNew`, for a bookmark that's already saved; reports nothing.
    func persistExisting(_ bookmark: Bookmark) {
        persist(bookmark, reportAddAnalytics: false)
    }

    /// Handles the duplicate alert. Cancel is a no-op (no store write, no analytics).
    func resolveDuplicate(_ decision: DuplicateBookmarkDecision) {
        switch decision {
        case .cancelled:
            return
        case .createDuplicate(let bookmark):
            persistNew(bookmark)
        }
    }

    /// Callers go through `persistNew` and `persistExisting`, so the new/existing
    /// flag can't be mismatched.
    private func persist(_ bookmark: Bookmark, reportAddAnalytics: Bool) {
        bookmark.name = resolvedName
        bookmark.note = String.nilifyBlankValue(note.trimmingCharacters(in: .whitespacesAndNewlines))
        bookmark.isFavorite = isFavorite

        let store = application.userDataStore
        if let stored = store.findBookmark(id: bookmark.id) {
            // Write through the store's copy so fields changed on another
            // screen since `bookmark` was handed to us (pinning, say) survive.
            stored.name = bookmark.name
            stored.note = bookmark.note
            stored.isFavorite = bookmark.isFavorite
            if stored.groupID == selectedGroupID {
                // Same group: save in place. `add(_:to:)` would move it to the
                // bottom of its group.
                store.update(stored)
            } else {
                store.add(stored, to: selectedGroupID.flatMap { store.findGroup(id: $0) })
            }
        } else {
            store.add(bookmark, to: selectedGroupID.flatMap { store.findGroup(id: $0) })
        }

        if reportAddAnalytics, case .arrivalDeparture(let ad) = source {
            let value = AnalyticsLabels.addRemoveBookmarkValue(
                routeID: ad.routeID,
                headsign: ad.tripHeadsign,
                stopID: ad.stopID
            )
            application.analytics?.reportEvent(
                pageURL: "app://localhost/bookmarks",
                label: AnalyticsLabels.addBookmark,
                value: value
            )
        }
    }

    /// The form's `name`, or the stop's or route's own name when it's blank.
    private var resolvedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? dataObjectName : name
    }
}

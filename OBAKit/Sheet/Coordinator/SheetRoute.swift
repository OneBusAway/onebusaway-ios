//
//  SheetRoute.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import MapKit
import OBAKitCore
import OTPKit

// MARK: - TripPlannerRequest

/// Parameters for initiating the OTPKit trip planner.
///
/// Both map-item and rental entry points carry payloads to prefill planner state:
/// a map item prefills the destination and leaves the mode open; a rental prefills
/// the origin (the vehicle) and the mode. All fields are optional so the planner
/// can open empty (all `nil`), with partial prefill, or fully configured.
nonisolated struct TripPlannerRequest: Hashable, Equatable {
    /// Starting point, if prefilled by the entry point. The rental sheet's "Plan a
    /// trip using this vehicle" sets it to the vehicle: starting on top of a
    /// vehicle in bike-rental mode is what makes OTP rent it (`RentalTripPlan`).
    /// Nil leaves the planner on the rider's current location.
    let origin: MKMapItem?

    /// Destination pin on the map, if prefilled by the entry point (e.g., a
    /// tapped map item). The planner uses this to seed the destination field.
    let destination: MKMapItem?

    /// Intermediate point (stopover) for multi-segment trips. No entry point sets
    /// it today — the rental sheet used to, but OTP never turned a via point into
    /// a rental leg. `CLLocationCoordinate2D` is not `Hashable` or `Equatable`,
    /// so we implement both over latitude/longitude.
    let viaPoint: CLLocationCoordinate2D?

    /// Transport mode to preselect. The rental sheet sets `.bikeRental`; map-item
    /// entry leaves it `nil` so the user can pick freely.
    let transportMode: TransportMode?

    /// Initializer with all parameters optional, defaulting to `nil`.
    init(
        origin: MKMapItem? = nil,
        destination: MKMapItem? = nil,
        viaPoint: CLLocationCoordinate2D? = nil,
        transportMode: TransportMode? = nil
    ) {
        self.origin = origin
        self.destination = destination
        self.viaPoint = viaPoint
        self.transportMode = transportMode
    }

    // MARK: - Hashable

    func hash(into hasher: inout Hasher) {
        // `MKMapItem` is a reference type; follow what `AppSheetRoute.mapItem`
        // does — hash the coordinate.
        for item in [origin, destination] {
            if let item {
                let coordinate = item.placemark.coordinate
                hasher.combine(coordinate.latitude)
                hasher.combine(coordinate.longitude)
            } else {
                hasher.combine(NSNull())
            }
        }

        // `CLLocationCoordinate2D` is not `Hashable`; hash its components.
        if let viaPoint {
            hasher.combine(viaPoint.latitude)
            hasher.combine(viaPoint.longitude)
        } else {
            hasher.combine(NSNull())
        }

        hasher.combine(transportMode)
    }

    // MARK: - Equatable

    static func == (lhs: TripPlannerRequest, rhs: TripPlannerRequest) -> Bool {
        // For reference types like `MKMapItem`, compare by identity (===) or
        // coordinate. The mapItem case uses coordinates, so we do the same.
        func sameItem(_ lhs: MKMapItem?, _ rhs: MKMapItem?) -> Bool {
            guard let lhs, let rhs else { return lhs == nil && rhs == nil }
            let lhsCoord = lhs.placemark.coordinate
            let rhsCoord = rhs.placemark.coordinate
            return lhsCoord.latitude == rhsCoord.latitude && lhsCoord.longitude == rhsCoord.longitude
        }
        let originEqual = sameItem(lhs.origin, rhs.origin)
        let destinationEqual = sameItem(lhs.destination, rhs.destination)

        // For `CLLocationCoordinate2D`, compare latitude and longitude.
        let viaPointEqual: Bool
        if let lhsVia = lhs.viaPoint, let rhsVia = rhs.viaPoint {
            viaPointEqual = (lhsVia.latitude == rhsVia.latitude &&
                            lhsVia.longitude == rhsVia.longitude)
        } else {
            viaPointEqual = (lhs.viaPoint == nil && rhs.viaPoint == nil)
        }

        let transportModeEqual = lhs.transportMode == rhs.transportMode

        return originEqual && destinationEqual && viaPointEqual && transportModeEqual
    }
}

// MARK: - SheetDetentConfiguration

/// Per-route configuration for detent behaviour, drag indicator, dismiss lock, and background interaction.
nonisolated struct SheetDetentConfiguration {
    let detents: Set<PresentationDetent>
    let initialDetent: PresentationDetent
    /// Whether the route always shows or always hides its grabber. `nil` shows
    /// it unless dismissal is disabled, by the route or by a sheet covering it;
    /// see `dragIndicatorVisibility(interactiveDismissDisabled:)`.
    let explicitShowDragIndicator: Bool?
    let isDismissDisabled: Bool
    let backgroundInteraction: PresentationBackgroundInteraction

    /// When set, background interaction is forced to `.disabled` while the sheet
    /// is parked at this detent — useful for the iPhone-landscape case where the
    /// sheet covers the full screen and nothing remains behind it to interact
    /// with. The `upThrough:` form of `PresentationBackgroundInteraction` isn't
    /// honored with custom `.height` detents, hence the explicit field.
    let fullScreenDetent: PresentationDetent?

    init(
        detents: Set<PresentationDetent>,
        initialDetent: PresentationDetent,
        showDragIndicator: Bool? = nil,
        isDismissDisabled: Bool,
        backgroundInteraction: PresentationBackgroundInteraction = .enabled(upThrough: .medium),
        fullScreenDetent: PresentationDetent? = nil
    ) {
        // `initialDetent` and `fullScreenDetent` must live inside `detents` —
        // both are matched by `==` against the current selection, so a stray
        // value would be silently dead config (initialDetent never seeded,
        // fullScreenDetent never matched). Catch the slip where it happens.
        precondition(detents.contains(initialDetent), "initialDetent must be a member of detents.")
        if let fullScreenDetent {
            precondition(detents.contains(fullScreenDetent), "fullScreenDetent must be a member of detents.")
        }

        self.detents = detents
        self.initialDetent = initialDetent
        self.explicitShowDragIndicator = showDragIndicator
        self.isDismissDisabled = isDismissDisabled
        self.backgroundInteraction = backgroundInteraction
        self.fullScreenDetent = fullScreenDetent
    }
}

// MARK: - SheetRouteable

/// Protocol that all sheet route enums must conform to.
/// Each case provides detent configuration and a stacking preference.
/// ViewModel construction lives in `AppSheetViewFactory`, not on the route itself.
nonisolated protocol SheetRouteable: Identifiable, Hashable {
    var detentConfiguration: SheetDetentConfiguration { get }
    /// When `true`, `SheetCoordinator.push(_:)` routes this case to the stacked
    /// layer (a second sheet over the base sheet); otherwise content-swap.
    var prefersStacking: Bool { get }
    /// What the sheet shows behind its content where its glass doesn't; see
    /// `SheetBackground`. `FloatingSheetContainer` applies it to every sheet.
    var sheetBackground: SheetBackground { get }
    /// Returns `true` when opening `self` should replace an existing `other`
    /// entry in the stacked pile rather than stacking a second copy alongside it.
    func isSameSingletonKind(as other: Self) -> Bool
}

nonisolated extension SheetRouteable {
    func isSameSingletonKind(as other: Self) -> Bool { false }
}

/// A panel sheet's background where its Liquid Glass doesn't show (dark mode, and
/// before iOS 26; see `ColorScheme.showsSheetGlass`). Over the dark map a sheet's
/// glass washes out, so every sheet gets one of these unless it draws its own.
nonisolated enum SheetBackground: Hashable {
    /// `systemGroupedBackground`, for the list and index sheets. Their
    /// `insetGrouped` rows are filled with `secondarySystemGroupedBackground`,
    /// which in light mode matches a sheet's default `systemBackground` before
    /// iOS 26, so the cards would be white on white with no list edges. The
    /// grouped colour gives them their contrast back, and covering the whole
    /// sheet, not just the `List`, keeps the header from going two-tone.
    case grouped
    /// `systemBackground`: a sheet's own default before iOS 26, for the stop
    /// sheet and the detail pages that don't sit on a grouped list.
    case plain
    /// The sheet's view sets its own background.
    case custom
}

// MARK: - OnDemandPickerPayload

/// A pushed overlap picker: the matches and where they were probed. Equality
/// is by `id` so two pushes of the same list are two sheets.
nonisolated struct OnDemandPickerPayload: Hashable {
    let id: String
    let request: OnDemandPickerRequest
    let locality: String?

    init(request: OnDemandPickerRequest, locality: String?) {
        id = UUID().uuidString
        self.request = request
        self.locality = locality
    }

    static func == (lhs: OnDemandPickerPayload, rhs: OnDemandPickerPayload) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - AppSheetRoute

/// All navigable destinations within the floating sheet.
nonisolated enum AppSheetRoute: SheetRouteable {
    // Base layer
    case home
    case search
    case nearbyAll
    case recentStopsAll
    case bookmarksAll

    // Stacked layer
    // The context is the trip the rider tapped this stop on, when there was one,
    // and isn't part of the route's identity: see `id`.
    case stopDetails(stopID: Stop.ID, transferContext: TransferContext? = nil)
    case tripPlanner(TripPlannerRequest)
    // The convertible, not just its trip ID: the trip page's view model fetches
    // with the vehicle and service date as well, which an ID can't supply.
    case tripDetails(TripConvertible, destinationStopID: StopID? = nil, transferContext: TransferContext? = nil)
    /// Choose a Bus: the vehicles a trip suggestion found moving with the rider.
    case tripSuggestions([TripSuggestionCandidate])
    case transitAlert(alertID: String)
    case rentalDetail(rentalID: VehicleRental.ID)
    case rentalCluster(memberIDs: [VehicleRental.ID])
    case onDemandService(OnDemandService, locationCheck: OnDemandLocationCheck? = nil)
    case onDemandPicker(OnDemandPickerPayload)
    case searchResults(SearchResponse)
    case mapItem(MKMapItem)
    case routeStops(StopsForRoute)
    case nearbyStops(coordinate: CLLocationCoordinate2D)

    case more
    /// Pushed as a stacked sheet from Home's Settings row.
    case settings
    case mapSettings

}

nonisolated extension AppSheetRoute {
    // MARK: Identifiable

    /// Case-name prefix only — `String(describing:)` for a case-less enum value
    /// renders the case name (e.g. `"home"`); for cases with associated values
    /// it includes the payload, which we strip and reapply per-case below so
    /// each suffix can be intentionally formatted.
    private var caseName: String {
        let mirror = Mirror(reflecting: self)
        if let label = mirror.children.first?.label {
            return label
        }
        // No associated value → `String(describing:)` is already just the case name.
        return String(describing: self)
    }

    /// Stable identifier used by `Identifiable` and the sheet coordinator.
    /// Prefix is derived mechanically from the case name (typo-proof against
    /// hand-keyed strings); only the associated-value suffix is hand-written
    /// per case so each can pick its own formatting.
    var id: String {
        switch self {
        case .home, .search, .nearbyAll, .recentStopsAll, .bookmarksAll,
             .more, .settings, .mapSettings:
            return caseName
        case .stopDetails(let stopID, _):
            // Not the transfer context. A stop is one sheet however it was
            // reached, so `SheetCoordinator.open` goes back to a copy already open
            // rather than stacking a second, and routes rebuilt from the stop ID
            // alone (a sheet's map drawing, the source of its taps) still match.
            return "\(caseName)-\(stopID)"
        case .tripPlanner(let request):
            // Analytics key based on payload presence. Privacy guard: no
            // coordinates in the key (rider location is sensitive). Instead, flag
            // which fields are present so analytics can track entry points
            // separately (map item, rental, etc.) without leaking location.
            var parts: [String] = []
            if request.origin != nil {
                parts.append("origin")
            }
            if request.destination != nil {
                parts.append("destination")
            }
            if request.viaPoint != nil {
                parts.append("viaPoint")
            }
            if request.transportMode != nil {
                parts.append("transportMode")
            }
            let suffix = parts.isEmpty ? "blank" : parts.joined(separator: "_")
            return "\(caseName)_\(suffix)"
        case .tripDetails(let convertible, let destinationStopID, _):
            // Keyed on the trip and optional destination stop so a shared trip
            // with a destination is distinguished from a bare trip.
            let destSuffix = destinationStopID.map { "-\($0)" } ?? ""
            return "\(caseName)-\(convertible.tripID)\(destSuffix)"
        case .tripSuggestions(let candidates):
            return "\(caseName)-\(candidates.map(\.id).joined(separator: "_"))"
        case .transitAlert(let alertID):
            return "\(caseName)-\(alertID)"
        case .rentalDetail(let rentalID):
            return "\(caseName)-\(rentalID)"
        case .rentalCluster(let memberIDs):
            // Sorted so the id is order-independent — the same pile of vehicles
            // must produce the same route regardless of feed ordering, which is
            // what keeps an open sheet bound to its marker across a camera move.
            return "\(caseName)-\(memberIDs.sorted().joined(separator: ","))"
        case .onDemandService(let service, _):
            return "\(caseName)-\(service.id)"
        case .onDemandPicker(let payload):
            return "\(caseName)-\(payload.id)"
        case .searchResults(let response):
            return "\(caseName)-\(response.request.searchType.rawValue)-\(response.request.query)"
        case .mapItem(let item):
            let coordinate = item.placemark.coordinate
            return "\(caseName)-\(coordinate.latitude)-\(coordinate.longitude)"
        case .routeStops(let stopsForRoute):
            return "\(caseName)-\(stopsForRoute.id)"
        case .nearbyStops(let coordinate):
            return "\(caseName)-\(coordinate.latitude)-\(coordinate.longitude)"
        }
    }

    // MARK: Hashable / Equatable

    static func == (lhs: AppSheetRoute, rhs: AppSheetRoute) -> Bool {
        switch (lhs, rhs) {
        case (.tripPlanner(let lhsRequest), .tripPlanner(let rhsRequest)):
            // `.tripPlanner`'s `id` intentionally omits coordinates for analytics
            // privacy, so route equality must compare the full request payload.
            return lhsRequest == rhsRequest
        default:
            return lhs.id == rhs.id
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        if case .tripPlanner(let request) = self {
            hasher.combine(request)
        }
    }

    func isSameSingletonKind(as other: AppSheetRoute) -> Bool {
        if case .tripPlanner = self, case .tripPlanner = other {
            return true
        }
        return false
    }
}

nonisolated extension AppSheetRoute {
    /// Grouped for the sheets built on grouped lists; plain for the stop sheet and
    /// the detail pages, whose look before iOS 26 is a sheet's default; the map
    /// settings sheet draws its own. A new route has to pick one here.
    var sheetBackground: SheetBackground {
        switch self {
        case .home, .search, .nearbyAll, .recentStopsAll, .bookmarksAll, .tripPlanner,
             .searchResults, .routeStops, .nearbyStops, .more:
            .grouped
        case .stopDetails, .tripDetails, .tripSuggestions, .transitAlert, .rentalDetail,
             .rentalCluster, .onDemandService, .onDemandPicker, .mapItem, .settings:
            .plain
        // `MapSheetView.mapSheetBackground()`.
        case .mapSettings:
            .custom
        }
    }
}

nonisolated extension AppSheetRoute {
    /// Detail destinations prefer the stacked layer so the base sheet peeks beneath.
    var prefersStacking: Bool {
        switch self {
        case .stopDetails, .tripPlanner, .tripDetails, .tripSuggestions, .transitAlert, .more, .nearbyAll,
             .recentStopsAll, .bookmarksAll, .settings, .mapSettings, .rentalDetail, .rentalCluster,
             .onDemandService, .onDemandPicker, .searchResults, .mapItem, .routeStops, .nearbyStops:
            return true
        case .home, .search:
            return false
        }
    }

    /// Whether this is a stop page.
    var isStopDetails: Bool {
        if case .stopDetails = self { true } else { false }
    }
}

nonisolated extension AppSheetRoute {

    /// "Almost-full" detent used as the largest stop for the home sheet and
    /// other content-swap routes. `.fraction(0.99)` rather than `.large`
    /// preserves the floating-card look (a sliver of map remains visible at
    /// the top edge) and lets `fullScreenDetent` reliably match — `.large`
    /// reports through a different detent identity that `==` comparison can't
    /// catch.
    static var largeDetent: PresentationDetent {
        return .fraction(0.99)
    }

    /// The collapsed home sheet's height at the default text size: the estimate
    /// for the first frame, before `HomeCollapsedDetent` measures the header,
    /// and the least the detent asks for.
    ///
    /// The header itself (the search field over the Home / Recent / Bookmarks
    /// tab bar, #1750) decides the collapsed height; it is laid out at its
    /// standard padding and comes to about this. This is a floor, kept as a
    /// safety net: a regular-width sheet has no tab bar, and its shorter header
    /// leaves the top of the list showing under the field.
    ///
    /// Not less: this is about as short as iOS 26 will draw a floating sheet.
    /// Once the system's own extra is given back, a detent under ~100pt (on an
    /// iPhone 17 Pro) draws the sheet narrower and lifted off the bottom.
    static let homeCollapsedHeight: CGFloat = 135

    /// The home sheet's smallest detent; see `HomeCollapsedDetent`.
    static var homeCollapsedDetent: PresentationDetent { .custom(HomeCollapsedDetent.self) }

    /// The stop sheet's smallest detent; see `StopCollapsedDetent`.
    static var stopCollapsedDetent: PresentationDetent { .custom(StopCollapsedDetent.self) }

    /// Height of the trip planner's tip detent — a "peek" rung that leaves the
    /// map dominant when the panel is minimized. OTPKit's
    /// `DirectionsSheetView.tipDetent` collapses its own view when turn-by-turn
    /// directions open, and the panel owns detents centrally, so the trip
    /// planner needs a comparable rung for that handoff. Sized similarly to
    /// `homeCollapsedHeight`: a single row (e.g., just a button bar) with
    /// minimal padding.
    static let tripPlannerTipHeight: CGFloat = 80

    var detentConfiguration: SheetDetentConfiguration {
        switch self {
        case .home:
            // Keep background interaction enabled at small/medium detents so the
            // map and its overlays remain tappable. `upThrough:` isn't honored
            // with custom `.height` detents, so `fullScreenDetent` flips
            // background interaction to `.disabled` only when the sheet is
            // parked at `largeDetent` (covers ~the full screen).
            return SheetDetentConfiguration(
                detents: [AppSheetRoute.homeCollapsedDetent, .medium, AppSheetRoute.largeDetent],
                initialDetent: AppSheetRoute.homeCollapsedDetent,
                showDragIndicator: true,
                isDismissDisabled: true,
                backgroundInteraction: .enabled,
                fullScreenDetent: AppSheetRoute.largeDetent
            )
        case .search:
            // Base-layer: dismiss is locked so the user pops via the back affordance,
            // not by dragging the sheet off-screen.
            return SheetDetentConfiguration(
                detents: [.large],
                initialDetent: .large,
                isDismissDisabled: true,
                backgroundInteraction: .disabled
            )
        case .nearbyAll, .recentStopsAll, .bookmarksAll:
            // Stacked-layer: the OS owns dismissal so storage stays in sync with
            // the drag-down gesture via `dismissStackedLayer`.
            return SheetDetentConfiguration(
                detents: [.large],
                initialDetent: .large,
                isDismissDisabled: false,
                backgroundInteraction: .disabled
            )
        case .stopDetails:
            // Opens at `.medium`, as `.tripDetails` does: the panel's map draws the
            // stop's routes and arriving vehicles behind the sheet, and a
            // full-height start would cover them.
            //
            // It keeps the default `backgroundInteraction`,
            // `.enabled(upThrough: .medium)`, which needs `.medium` in `detents`.
            // Without it UIKit has no detent at which to begin dimming, so the
            // sheet stays non-modal and every touch falls through to the map; that
            // is why the `[.large]`-only routes above state `.disabled`. The
            // collapsed detent sits below `.medium`, so the map stays usable there.
            //
            // A swipe down stops at the collapsed detent rather than closing the
            // sheet, so a rider dragging for more map, or scrolling the arrivals
            // past the top, doesn't lose the stop. Only Close dismisses it, and
            // Close pops the route through the coordinator itself (#1751).
            return SheetDetentConfiguration(
                detents: [AppSheetRoute.stopCollapsedDetent, .medium, .large],
                initialDetent: .medium,
                showDragIndicator: true,
                isDismissDisabled: true
            )
        case .tripPlanner:
            // Opens at `.medium`: planning a trip is a map task, and the origin and
            // destination fields are what the rider reads first — a full-height sheet
            // hides the very map the trip is being drawn on.
            //
            // OTPKit's trip planner also collapses to its own custom tip detent when
            // directions open. The panel owns detents, so it needs a comparable tip
            // rung to stay in sync with OTPKit's collapsed state.
            return SheetDetentConfiguration(
                detents: [.height(AppSheetRoute.tripPlannerTipHeight), .medium, .large],
                initialDetent: .medium,
                isDismissDisabled: false
            )
        case .tripDetails:
            // Opens at `.medium`: the trip page draws no map of its own and relies
            // on the panel's, so a full-height start would cover the map it needs.
            return SheetDetentConfiguration(
                detents: [.medium, .large],
                initialDetent: .medium,
                isDismissDisabled: false
            )
        case .transitAlert, .more, .settings:
            return SheetDetentConfiguration(
                detents: [.medium, .large],
                initialDetent: .large,
                isDismissDisabled: false
            )
        case .tripSuggestions:
            // `.medium`: the list is two or three rows, and the map above shows
            // the buses it names.
            return SheetDetentConfiguration(
                detents: [.medium, .large],
                initialDetent: .medium,
                isDismissDisabled: false
            )
        case .rentalDetail, .rentalCluster:
            // `.medium` first: a rental sheet is a glance, and the map behind it
            // is the context for "is this one near me?".
            return SheetDetentConfiguration(
                detents: [.medium, .large],
                initialDetent: .medium,
                isDismissDisabled: false
            )
        case .onDemandService, .onDemandPicker:
            // `.medium` first, like a rental: the zone the rider tapped (or the
            // picker's highlighted zone) stays in view above the sheet, and
            // `.large` shows the whole page.
            return SheetDetentConfiguration(
                detents: [.medium, .large],
                initialDetent: .medium,
                isDismissDisabled: false
            )
        case .mapSettings:
            // Opens at `.medium` so the map stays visible behind the basemap
            // tiles: picking a basemap you cannot see is a guess.
            return SheetDetentConfiguration(
                detents: [.medium, .large],
                initialDetent: .medium,
                isDismissDisabled: false
            )
        case .mapItem:
            // Medium only: the sheet is a detail card over the map, and the map has
            // to stay visible behind it. Long content scrolls inside the detent.
            return SheetDetentConfiguration(
                detents: [.medium],
                initialDetent: .medium,
                isDismissDisabled: false
            )
        case .routeStops:
            // Opens at medium so the route polyline stays on screen; the user can
            // drag to large for the full stop list.
            return SheetDetentConfiguration(
                detents: [.medium, .large],
                initialDetent: .medium,
                isDismissDisabled: false
            )
        case .searchResults:
            return SheetDetentConfiguration(
                detents: [.medium, .large],
                initialDetent: .large,
                isDismissDisabled: false
            )
        case .nearbyStops:
            return SheetDetentConfiguration(
                detents: [.large],
                initialDetent: .large,
                isDismissDisabled: false
            )
        }
    }

}

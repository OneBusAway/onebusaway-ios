//
//  StopPageSheetHeaderView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

/// Geometry shared between the collapsed sheet header and the panel layout that has to leave
/// room for it.
///
/// `StopSheetPresenter` sizes its `.tip` detent from `collapsedHeight(for:)` rather than taking
/// FloatingPanel's stock 69 pt. A detent shorter than its header doesn't merely crop the header:
/// SwiftUI pins a `safeAreaInset(edge: .top)` view's *bottom* edge to the clamped inset boundary
/// and lets the rest overflow upward, off the top of the sheet — so the first things to leave the
/// screen are the stop name and the close button, the two the rider most needs there.
nonisolated enum StopSheetHeaderMetrics {
    static let topPadding: CGFloat = 4
    static let collapsedBottomPadding: CGFloat = 10
    /// Under the expanded header's last block. Shared with the loading
    /// placeholder, so the header doesn't shift when the stop arrives.
    static let expandedBottomPadding: CGFloat = 10
    /// Between the expanded header's blocks; shared with the placeholder too.
    static let blockSpacing: CGFloat = 8
    /// Between the stop's name and the subtitle under it; shared with the placeholder too.
    static let titleSubtitleSpacing: CGFloat = 2
    /// The close button's fixed size, and so the floor on the collapsed header's content row.
    static let closeButtonSize: CGFloat = 30
    /// Under the chip row when the name is in the bar above and the chips are
    /// the whole header. Small: a chip's 44pt touch target already stands it
    /// off from what follows.
    static let chipRowBottomPadding: CGFloat = 2

    /// The height `StopPageSheetHeaderView(isCollapsed: true)` needs: one line of the stop name
    /// (or the close button, whichever is taller), its padding, and the divider hairline.
    static func collapsedHeight(for traitCollection: UITraitCollection) -> CGFloat {
        let nameLine = UIFont.preferredFont(forTextStyle: .title2, compatibleWith: traitCollection).lineHeight
        return topPadding + max(closeButtonSize, ceil(nameLine)) + collapsedBottomPadding + 1
    }
}

/// The Stop page header used when the page is presented as a sheet over the map.
///
/// Where `StopPageHeaderView` is a full-bleed dark map card — the right call when the page
/// replaces the map wholesale on a push — this variant is light and compact, because the map is
/// already visible directly above the sheet. Repeating it inside the header would spend the
/// sheet's scarce vertical space showing the rider something they can see by looking up.
///
/// Two other things move out of here relative to the dark card: there is no "Updated: …" status
/// line (Refresh in the sheet's More menu carries freshness, and `StopStaleArrivalsNotice` says
/// when the times stopped updating), and the walk pill is
/// tinted rather than solid, since it no longer has to hold up against a photographic backdrop.
///
/// A plain-value view except for `mapFocus` — it never touches `StopViewModel`.
struct StopPageSheetHeaderView: View {
    let stop: Stop
    /// Walk time at the user's walking speed — always shown, independent of Bike Mode.
    let walkTime: WalkTimeInfo?
    /// Bike time at the user's cycling speed — always shown, independent of Bike Mode.
    var bikeTime: WalkTimeInfo?
    /// What the walk and bike pills do (VC-owned); see `StopDirectionsPill`.
    let pillDirections: StopPillDirections
    /// Dismisses the sheet. The close button lives here rather than in a navigation bar: the
    /// sheet's root has no bar (see `StopSheetPresenter`), because a bar would impose a top safe
    /// area on the hosting controller that this header would absorb as dead space above the name.
    let onClose: () -> Void
    /// `false` where something else already offers a way out — the map sheet's
    /// pinned top bar carries its own Close, and two ✕ a few points apart read
    /// as a mistake. Defaults to showing it: the pushed sheet presentation has
    /// no navigation bar behind it, so this is that presentation's only way out.
    var showsCloseButton = true
    /// `true` at the sheet's `.tip` detent, where the header has roughly one row's worth of
    /// height to work with. See `collapsedHeight` for what has to survive that budget and why.
    var isCollapsed = false
    /// `false` on the map panel's stop sheet, whose pinned top bar carries the
    /// name and stop code beside its buttons (`StopSheetTitleBlock`). The bar
    /// was a row of buttons over an empty strip, with the name on a row of its
    /// own beneath: a band of the sheet's height spent on nothing.
    var showsTitleBlock = true
    /// Pinned at the end of the chip row, which scrolls beside it. The map
    /// sheet's only way to change the sort, so it never scrolls out of reach.
    var sortControl: StopSheetSortControl?

    /// Map focus state. This is the one view in the Stop page subtree that
    /// observes it — see `StopPageView`'s note on observation discipline.
    @ObservedObject var mapFocus: StopMapFocus

    /// Reports the height of the name and stop code/direction, with the
    /// header's top padding and its collapsed bottom padding: what the map
    /// panel's collapsed stop sheet shows under its top bar (`StopCollapsedDetent`).
    var onTitleBlockHeight: ((CGFloat) -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var subtitle: String {
        StopSheetHeaderText.subtitle(for: stop)
    }

    /// Sorted, de-duplicated route labels for the badge row. Falls back through
    /// `Route.displayName` (long name, description, ID) and trims whitespace-only
    /// names so long-name-only routes keep a tappable chip instead of disappearing
    /// or drawing a blank pill (#2972).
    private var routeBadgeNames: [String] {
        chips.map(\.shortName)
    }

    var chips: [RouteChip] {
        RouteChip.chips(for: stop.routes)
    }

    /// How many lines the stop name gets. Collapsed the header has one row to spend, so a
    /// second line would push the close button's row past the detent and clip both.
    private var nameLineLimit: Int {
        if isCollapsed { return 1 }
        // Accessibility sizes get more lines so the full name still reads instead of clipping
        // at the larger glyph sizes. Still a limit there, unlike the rows below: the header is
        // pinned above the list and never scrolls, so an unlimited name could fill the sheet.
        return dynamicTypeSize.isAccessibilitySize ? 4 : 2
    }

    var body: some View {
        // `spacing: 0` with an explicit trailing `Divider()`: inside a VStack the divider is
        // unambiguously horizontal, where an `.overlay` gives it no axis to infer one from.
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: StopSheetHeaderMetrics.blockSpacing) {
                // The close button shares the name's line rather than sitting above it, so the
                // header costs no vertical space beyond its content.
                if showsTitleBlock {
                    HStack(alignment: .top, spacing: 12) {
                        StopSheetTitleBlock(
                            stop: stop,
                            nameLineLimit: nameLineLimit,
                            showsSubtitle: !isCollapsed,
                            accessibilityLabel: headerAccessibilityLabel
                        )

                        if showsCloseButton {
                            StopSheetCloseButton(action: onClose)
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        onTitleBlockHeight?(
                            StopSheetHeaderMetrics.topPadding + height + StopSheetHeaderMetrics.collapsedBottomPadding
                        )
                    }
                }

                if !isCollapsed, walkTime != nil || bikeTime != nil || !chips.isEmpty || sortControl != nil {
                    // Walk pill, bike pill, and chips share one row — the pills lead, a
                    // hairline separates them from the routes — on one line that scrolls
                    // sideways. It wrapped once, and a busy downtown stop's dozen routes took
                    // three lines of a half-height sheet, pushing the departures, which are
                    // what the rider opened the stop for, down out of view.
                    //
                    // The pills and chips are tappable `Text`-shaped views rather than
                    // `Button`s; see `chipView(_:)`.
                    HStack(spacing: 6) {
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                if let walkTime {
                                    travelPill(.walk, walkTime)
                                }
                                if let bikeTime {
                                    travelPill(.bike, bikeTime)
                                }
                                if (walkTime != nil || bikeTime != nil) && !chips.isEmpty {
                                    rowSeparator
                                }
                                ForEach(chips) { chip in
                                    chipView(chip)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        // Edge to edge, so chips scroll out under the sheet's edge rather than
                        // stopping at the header's margin, which reads as cut off.
                        // At the trailing end, only where nothing is pinned there.
                        .contentMargins(.leading, 16, for: .scrollContent)
                        .contentMargins(.trailing, sortControl == nil ? 16 : 0, for: .scrollContent)
                        .padding(.leading, -16)
                        .padding(.trailing, sortControl == nil ? -16 : 0)
                        // `.contain`, not `.ignore`: each chip carries its own trait and label (and
                        // needs to be individually reachable for `.onTapGesture` to work under
                        // VoiceOver), so the row can no longer collapse to one summary element. The
                        // summary itself moved onto the header's identity label above.
                        .accessibilityElement(children: .contain)

                        if let sortControl { sortControl }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        // With the name in the bar above, this row is what the
                        // collapsed sheet shows under it.
                        if !showsTitleBlock { onTitleBlockHeight?(height + StopSheetHeaderMetrics.chipRowBottomPadding) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, showsTitleBlock ? StopSheetHeaderMetrics.topPadding : 0)
            .padding(.bottom, bottomPadding)

            // Separates the identity block from the scrolling departures below it. The sheet has
            // no nav bar hairline to do this job — its one bar is pinned above. Without the
            // title block the chips sit directly over the cards and rows, and need no rule.
            if showsTitleBlock {
                Divider()
            }
        }
    }

    private var bottomPadding: CGFloat {
        if !showsTitleBlock { return StopSheetHeaderMetrics.chipRowBottomPadding }
        return isCollapsed ? StopSheetHeaderMetrics.collapsedBottomPadding : StopSheetHeaderMetrics.expandedBottomPadding
    }

    /// The hairline between the walk pill and the route chips. Sized off the same metric the
    /// pill and chips are, so it stays proportional as Dynamic Type grows them.
    private var rowSeparator: some View {
        Capsule()
            .fill(Color(uiColor: .separator))
            .frame(width: 1, height: pillHeight)
            .padding(.horizontal, 3)
            .accessibilityHidden(true)
    }

    /// A neutral capsule, as every control in this header is (#1754): colour here is
    /// kept for data (route colours, alert severity), and walk and bike are neither. The
    /// icon names the mode, so the text is just the minutes; VoiceOver reads both.
    ///
    /// Deliberately the same font and padding as a chip. `FlowLayout` places its subviews
    /// top-anchored, so pill and chips must resolve to the same height or the row reads as
    /// ragged — matching their type ramp is what holds that at every Dynamic Type size, where
    /// a hardcoded height would not.
    private func travelPill(_ pill: StopDirectionsPill, _ info: WalkTimeInfo) -> some View {
        StopTravelPill(
            pill: pill, info: info,
            font: chipFont, foreground: Color(uiColor: .label), fill: Color(uiColor: .secondarySystemFill),
            horizontalPadding: chipHorizontalPadding, verticalPadding: chipVerticalPadding,
            directions: pillDirections,
            showsShortText: true
        )
    }

    // MARK: - Shared pill metrics

    /// One type ramp for the pill and the chips — see `travelPill(_:_:color:)` on why they must match.
    private var chipFont: Font { .footnote.weight(.semibold) }
    private var chipHorizontalPadding: CGFloat { 10 }
    private var chipVerticalPadding: CGFloat { 5 }

    @ScaledMetric(relativeTo: .footnote) private var pillHeight: CGFloat = 20
    /// The route-colour dot grows with the chip's text, as the route badges do.
    @ScaledMetric(relativeTo: .footnote) private var chipDotSize: CGFloat = 7

    @ViewBuilder
    private func chipView(_ chip: RouteChip) -> some View {
        let drawn = chip.drawnRoute(in: mapFocus)
        let isFocused = chip.focusableRouteID(in: mapFocus) == mapFocus.focusedRouteID
            && mapFocus.focusedRouteID != nil
        let isDimmed = mapFocus.focusedRouteID != nil && !isFocused

        let appearance = RouteChipAppearance(isSelected: isFocused, isDimmed: isDimmed)

        HStack(spacing: 5) {
            if let drawn {
                // One small dot in the route's map-line colour, so the chip and its
                // line read as one thing. The only colour on the chip (#1754).
                Circle()
                    .fill(Color(uiColor: drawn.color))
                    .frame(width: chipDotSize, height: chipDotSize)
            }
            Text(chip.shortName)
                .font(chipFont.weight(appearance.fontWeight))
                .monospacedDigit()
                .foregroundStyle(Color(uiColor: .label).opacity(appearance.textOpacity))
                // A route's short name ("8", "C Line"), never wrapped: the chip is a
                // token, and the row scrolls sideways rather than squeezing it.
                .lineLimit(1)
        }
        .padding(.horizontal, chipHorizontalPadding)
        .padding(.vertical, chipVerticalPadding)
        .background(Capsule().fill(Color(uiColor: appearance.fill)))
        // Selection reads without colour: an outline and heavier text.
        .overlay(Capsule().strokeBorder(Color(uiColor: .label), lineWidth: appearance.strokeWidth))
        // A 44pt target (HIG) around the shorter capsule, which keeps its size. The
        // interactive walk pill beside the chips is already this tall, so the row
        // only grows where there is no pill.
        .frame(minHeight: GlassCircleMetrics.minimumTouchTarget)
        // NOT a Button: FlowLayout proposes .unspecified, which a Button answers with a greedy
        // height — that is what stretched the walk pill down the whole sheet. See the note above
        // this view.
        .contentShape(Rectangle())
        .onTapGesture { chip.toggleFocus(in: mapFocus) }
        // One element per chip: the dot is a drawn shape the label already
        // describes, and the action below needs a single target.
        .accessibilityElement(children: .ignore)
        // A toggle (#1754): VoiceOver says it can be switched, and `.isSelected`
        // below says which way it's set.
        .accessibilityAddTraits(chip.isInteractive(in: mapFocus) ? [.isButton, .isToggle] : [])
        // `.isSelected` alongside the spoken suffix: the trait is what VoiceOver
        // users learn to listen for on a toggle, the suffix says what it toggles.
        .accessibilityAddTraits(isFocused ? .isSelected : [])
        .accessibilityLabel(chipAccessibilityLabel(for: chip, drawn: drawn, isFocused: isFocused))
        // `.onTapGesture` is invisible to assistive tech. `toggleFocus` is a no-op
        // for a chip with nothing on the map, matching its missing button trait.
        .accessibilityAction { chip.toggleFocus(in: mapFocus) }
    }

    private func chipAccessibilityLabel(
        for chip: RouteChip,
        drawn: StopRouteFocusModel.DrawnRoute?,
        isFocused: Bool
    ) -> String {
        var parts = [chip.shortName]
        if drawn?.hasLiveVehicle == true { parts.append(liveTrackingLabel) }
        if isFocused { parts.append(highlightedLabel) }
        return parts.joined(separator: ", ")
    }

    private var liveTrackingLabel: String {
        OBALoc("stop_header.chip.live_tracking", value: "live tracking",
               comment: "Spoken suffix on a route chip whose route has a vehicle on the map.")
    }

    private var highlightedLabel: String {
        OBALoc("stop_header.chip.highlighted", value: "highlighted on map",
               comment: "Spoken suffix on the currently-focused route chip.")
    }

    private var routeListAccessibilityLabel: String {
        Formatters.formattedRoutes(stop.routes) ?? routeBadgeNames.joined(separator: ", ")
    }

    /// The header identity element's spoken label: name, then (uncollapsed) subtitle and the
    /// routes-served summary that used to live on the chip row. Built explicitly rather than left
    /// to `.accessibilityElement(children: .combine)`'s default combination because
    /// `.accessibilityLabel` below replaces that default outright.
    private var headerAccessibilityLabel: String {
        StopSheetHeaderText.accessibilityLabel(
            for: stop,
            isCollapsed: isCollapsed,
            routeList: chips.isEmpty ? nil : routeListAccessibilityLabel
        )
    }
}

/// A stop's name over its stop code and direction: the sheet header's identity
/// block, and the map panel's stop sheet's top bar title.
struct StopSheetTitleBlock: View {
    let stop: Stop
    var nameLineLimit = 2
    var showsSubtitle = true
    /// Replaces the combined children's label; see `StopSheetHeaderText.accessibilityLabel`.
    let accessibilityLabel: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Name and stop code/direction combined into one VoiceOver element — they
        // describe one identity and should be read as a unit rather than two
        // separate focus stops.
        VStack(alignment: .leading, spacing: StopSheetHeaderMetrics.titleSubtitleSpacing) {
            Text(stop.name)
                .font(.stopPageTitle)
                .foregroundStyle(.primary)
                .lineLimit(nameLineLimit)
                .fixedSize(horizontal: false, vertical: true)

            if showsSubtitle {
                StopWheelchairBoardingMark.subtitle(StopSheetHeaderText.subtitle(for: stop), boarding: stop.wheelchairBoarding)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    // A stop code and a direction: short enough to wrap in full
                    // at accessibility sizes, where two lines hold a word or two.
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                if let wheelchairLine = StopWheelchairBoardingMark.line(for: stop.wheelchairBoarding) {
                    wheelchairLine
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        // The routes-served summary lives here rather than on the chip row below:
        // that row has to stay reachable chip-by-chip, so the one-element summary
        // VoiceOver used to read there moves onto the identity element instead.
        .accessibilityLabel(accessibilityLabel)
        // The Headings rotor's way to the stop, in the bar and in the list alike.
        .accessibilityAddTraits(.isHeader)
    }
}

/// The stop sheet header's text that isn't the stop's own data.
nonisolated enum StopSheetHeaderText {
    /// "Stop 11190 · Northbound": the stop number without the "#", and a middle
    /// dot rather than a dash (#1754). A non-numeric code keeps the core
    /// formatter's quoting.
    static func subtitle(for stop: Stop) -> String {
        let code = stop.code.isNumeric
            ? String(
                format: OBALoc("stop_header.stop_code_fmt", value: "Stop %@", comment: "The stop number in the stop sheet header's subtitle, followed by \" · \" and the direction. %@ is the stop's code."),
                stop.code
            )
            : Formatters.formattedStopCode(stop: stop)
        guard let direction = Formatters.adjectiveFormOfCardinalDirection(stop.direction) else { return code }
        return "\(code) · \(direction)"
    }

    /// The header's spoken label: the name, then, unless collapsed, the subtitle,
    /// whether a wheelchair can board (in the order they are drawn), and the routes.
    static func accessibilityLabel(for stop: Stop, isCollapsed: Bool, routeList: String?) -> String {
        var parts = [stop.name]
        if !isCollapsed {
            parts.append(subtitle(for: stop))
            if let wheelchairBoarding = Formatters.wheelchairBoardingText(stop.wheelchairBoarding) {
                parts.append(wheelchairBoarding)
            }
            if let routeList {
                parts.append(routeList)
            }
        }
        return parts.joined(separator: ", ")
    }
}

/// How a route chip draws for its selection state (#1754). No accent colour:
/// selected is a slightly darker fill, a label-coloured outline and heavier text;
/// beside a selected chip the others dim their text, not the whole chip.
///
/// Dimmed text is `label` at 70%, which stays above 4.5:1 on
/// `secondarySystemFill` over the sheet in both appearances.
struct RouteChipAppearance: Equatable {
    let isSelected: Bool
    let isDimmed: Bool

    var strokeWidth: CGFloat { isSelected ? 1.5 : 0 }
    var fontWeight: Font.Weight { isSelected ? .bold : .semibold }
    var textOpacity: Double { isDimmed ? 0.7 : 1 }
    var fill: UIColor { isSelected ? .systemFill : .secondarySystemFill }
}

/// One header chip. Membership and ordering are unchanged from before this
/// feature — `stop.routes`, deduped by short name, alphabetical — so the sheet
/// and the pushed stop page keep showing the same header for the same stop, and
/// the VoiceOver summary built from `stop.routes` keeps matching what is drawn.
///
/// Carries every route ID sharing its short name, because today's dedupe is by
/// string: two `RouteID`s with short name "40" collapse to one badge, and the tap
/// has to resolve to whichever of them the map is actually drawing.
struct RouteChip: Identifiable, Hashable {
    let shortName: String
    let routeIDs: [RouteID]
    var id: String { shortName }

    static func chips(for routes: [Route]) -> [RouteChip] {
        let labeledRoutes = routes.compactMap { route -> (label: String, id: RouteID)? in
            guard let label = String.nilifyBlankValue(route.displayName) else { return nil }
            return (label, route.id)
        }
        let routeIDsByLabel = Dictionary(grouping: labeledRoutes, by: \.label).mapValues { $0.map(\.id) }
        return chips(
            forRouteShortNames: labeledRoutes.map(\.label),
            routeIDsByShortName: routeIDsByLabel
        )
    }

    static func chips(
        forRouteShortNames shortNames: [String],
        routeIDsByShortName: [String: [RouteID]]
    ) -> [RouteChip] {
        let unique = Set(shortNames.filter { !$0.isEmpty })
        return unique
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { RouteChip(shortName: $0, routeIDs: routeIDsByShortName[$0] ?? []) }
    }

    /// The route this chip's tap should act on: the first of its IDs the map drew
    /// with a live vehicle.
    func focusableRouteID(in focus: StopMapFocus) -> RouteID? {
        routeIDs.first { focus.isFocusable(routeID: $0) }
    }

    func isInteractive(in focus: StopMapFocus) -> Bool {
        focusableRouteID(in: focus) != nil
    }

    func drawnRoute(in focus: StopMapFocus) -> StopRouteFocusModel.DrawnRoute? {
        routeIDs.lazy.compactMap { focus.drawnRoute(for: $0) }.first
    }

    func toggleFocus(in focus: StopMapFocus) {
        guard let routeID = focusableRouteID(in: focus) else { return }
        focus.toggleFocus(routeID: routeID)
    }
}

/// The sheet's dismissal control, drawn like the system's own sheet close button (a filled circle
/// with a secondary glyph) rather than in the page's tint, so it reads as chrome and not as an
/// action on the stop. Shared by the real header and its stop-unknown stand-in — every state of
/// the sheet has to offer a way out, since there is no navigation bar behind it.
struct StopSheetCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: StopSheetHeaderMetrics.closeButtonSize, height: StopSheetHeaderMetrics.closeButtonSize)
                .background(Color(uiColor: .secondarySystemFill), in: Circle())
                // 44pt hit area around the 30pt glyph. A negative inset grows the
                // shape past the frame, so `collapsedHeight(for:)` — which is sized
                // off `closeButtonSize` — and the header's layout are unchanged.
                .contentShape(Circle().inset(by: -7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Strings.close)
    }
}

/// The sheet header shown while `Stop` is still unknown — a stop opened by bare ID (Recents, deep
/// links) has no model until the first fetch returns.
///
/// With `showsSkeleton` it is a pulsing stand-in mirroring the real header's block order, so the
/// sheet opens with its final shape instead of jumping when the name arrives. Without it — a first
/// fetch that failed — only the close button remains: a loading skeleton above an error message
/// reads as two contradictory states, but the rider still needs a way out of a stop that will
/// never resolve.
struct StopPageSheetHeaderPlaceholderView: View {
    /// `false` once a first fetch has failed; the centered error row below owns the screen.
    var showsSkeleton = true
    let onClose: () -> Void
    /// See `StopPageSheetHeaderView.showsCloseButton`. Suppressed on the map
    /// sheet, whose top bar carries Close even while the stop is unknown.
    var showsCloseButton = true
    /// `true` at the sheet's `.tip` detent. Trims the skeleton to its name line so the strip
    /// costs the same height the real collapsed header does.
    var isCollapsed = false

    @ScaledMetric(relativeTo: .title2) private var nameLineHeight: CGFloat = 24
    @ScaledMetric(relativeTo: .subheadline) private var subtitleLineHeight: CGFloat = 20

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if showsSkeleton {
                skeleton
            } else {
                Spacer(minLength: 0)
            }

            if showsCloseButton {
                StopSheetCloseButton(action: onClose)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, StopSheetHeaderMetrics.topPadding)
        .padding(.bottom, isCollapsed ? StopSheetHeaderMetrics.collapsedBottomPadding : StopSheetHeaderMetrics.expandedBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider() }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: StopSheetHeaderMetrics.blockSpacing) {
            // Name and subtitle are one block in the real header, closer together
            // than the blocks are to each other.
            VStack(alignment: .leading, spacing: StopSheetHeaderMetrics.titleSubtitleSpacing) {
                skeletonLine(width: 220, height: nameLineHeight)
                if !isCollapsed {
                    HStack(spacing: 8) {
                        skeletonLine(width: 96, height: subtitleLineHeight)
                        skeletonLine(width: 130, height: subtitleLineHeight)
                    }
                }
            }
            if !isCollapsed {
                HStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { _ in
                        skeletonLine(width: 34, height: subtitleLineHeight)
                    }
                }
            }
        }
        // Pulses so the header reads as actively loading, not stalled. Static under Reduce
        // Motion, per the global constraints.
        .opacity(reduceMotion ? 1 : (pulsing ? 0.4 : 1))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true) // decorative; the loading row below announces progress
    }

    private func skeletonLine(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color(uiColor: .secondarySystemFill))
            .frame(width: width, height: height)
    }
}

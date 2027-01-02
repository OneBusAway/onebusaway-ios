//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// `Strings.removeAlarm` doesn't exist yet (only `Strings.addAlarm` does); this
/// row needs both add/remove wording for the alarm toggle, so it's defined
/// locally rather than added to the shared `Strings` catalog.
private let removeAlarmTitle = OBALoc("stop_page.row.remove_alarm", value: "Remove Alarm", comment: "Swipe/context menu action that cancels an existing arrival alarm.")

/// One departure row, used by chronological mode and (compact) by grouped
/// expansion. Unary root VStack; all conditional content (including the
/// accessibility-size layout branch) is interior so the List fast path holds.
struct DepartureRowView: View {
    enum Style {
        case normal
        /// Upcoming but unreachable on foot: rendered like a normal row;
        /// only the VoiceOver label calls it out (§4.2).
        case missed
        /// Already departed: dim only (§4.2).
        case past
    }

    /// How the rider would reach the stop, and how long it takes.
    struct MissedTravel: Equatable {
        let pill: StopDirectionsPill
        let minutes: Int
    }

    let departure: ArrivalDeparture
    let status: DepartureStatus
    let hasAlarm: Bool
    let canAlarm: Bool
    let onAlarmToggle: () -> Void
    var style: Style = .normal
    /// True when this row is the rider's inbound transfer trip and should
    /// read as visually selected (background tint is applied by the list).
    var isTransferHighlight: Bool = false
    /// Whether the headsign stops at two lines below the accessibility sizes
    /// (it never does at them). Report a Problem turns this off: there a tap
    /// opens a report form, not the trip, so the row is the only place the
    /// rider can read the full destination.
    var clampsHeadsign: Bool = true
    /// The map sheet's shorter row. The corrected time stands alone (the delay
    /// beside it already says it moved), the countdown is captioned only where
    /// the vehicle departs rather than arrives, and a missed row says how far
    /// the stop is, since the sheet has no walk divider. VoiceOver reads the
    /// same label either way.
    var isCondensed: Bool = false
    /// The trip to the stop that a `.missed` departure leaves too soon for.
    /// Drawn only in a condensed row.
    var missedTravel: MissedTravel?
    let onTap: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.obaFormatters) private var formatters
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    /// The bell's drawn circle: the HIG's 28pt minimum for a control. Its hit
    /// region is padded out to 44pt in `alarmCircleButton`.
    @ScaledMetric(relativeTo: .body) private var alarmCircleSize: CGFloat = 28
    @ScaledMetric(relativeTo: .title2) private var countdownColumnMinWidth: CGFloat = 62
    /// How far the bell's circle may overhang the headsign's line above and
    /// below, so a 28pt circle sits on a 22pt line without making it taller.
    /// A point more than the difference: the line is a fraction over 22pt.
    private static let alarmCircleOverhang: CGFloat = 4
    @AppStorage(UserDefaultsStore.stopUIReducedColorsKey) private var reducedColors = false
    @AppStorage(UserDefaultsStore.stopTripCompactModeKey) private var compactMode = false

    /// How far the row fades. Past rows fade furthest, to say "gone"; missed
    /// rows (upcoming, but sooner than the walk to the stop) fade less, so the
    /// walk divider's glass capsule is what draws the eye. Increase Contrast
    /// keeps the cue and the legibility: at 0.55, secondary text falls well
    /// under 4.5:1.
    private var rowOpacity: Double {
        let increased = colorSchemeContrast == .increased
        switch style {
        case .past: return increased ? 0.8 : 0.55
        // A condensed row fades only its badge and headsign; see `identityOpacity`.
        case .missed: return isCondensed ? 1 : (increased ? 0.85 : 0.7)
        case .normal: return 1.0
        }
    }

    /// A condensed missed row fades its badge and headsign alone. The headsign
    /// is label-coloured, so it stays above 4.5:1 at 0.6; the small grey and
    /// status-coloured text would not, and keeps its full strength. The fade is
    /// never the only cue: `missedTravelLabel` says why.
    private var identityOpacity: Double {
        guard isCondensed, style == .missed else { return 1 }
        return colorSchemeContrast == .increased ? 0.8 : 0.6
    }

    private var showsAlarmAffordance: Bool { canAlarm || hasAlarm }

    /// Up to `.xLarge` the bell sits at the end of the headsign's line. From
    /// `.xxLarge` the headsign needs that width more than the row needs the
    /// height (it is already clamped to two lines, and at these sizes the bell
    /// would cost it a word), so the bell goes back under the countdown.
    private var bellSharesHeadsignLine: Bool { dynamicTypeSize < .xxLarge }

    private var timeDisplay: DepartureTimeDisplay {
        DepartureTimeDisplay(arrivalDeparture: departure, formatters: formatters)
    }

    var body: some View {
        // Unary root; the accessibility-size branch is interior so the List
        // fast path holds. At accessibility sizes the row "stacks" (the guide's
        // committed layout): badge + countdown share the first line as glance
        // tokens, destination + status flow below — nothing is dropped.
        VStack(alignment: .leading, spacing: StopTripSpacing.stack(compactMode)) {
            if dynamicTypeSize.isAccessibilitySize {
                // On a narrow phone the largest sizes don't fit all three, and
                // the countdown was the one cut, to "•••". The bell moves down.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center) {
                        routeBadge
                        Spacer(minLength: 8)
                        alarmCircleButton
                        countdown
                    }
                    VStack(alignment: .trailing, spacing: 8) {
                        HStack(alignment: .center) {
                            routeBadge
                            Spacer(minLength: 8)
                            countdown
                        }
                        alarmCircleButton
                    }
                }
                headsignText
                timeText
                statusText
                if let missedTravel = shownMissedTravel {
                    missedTravelLabel(missedTravel, text: missedTravel.pill.text(minutes: missedTravel.minutes))
                        .font(.footnote.weight(.semibold))
                }
                if let occupancy = shownOccupancy {
                    OccupancyBadge(occupancy: occupancy)
                }
            } else {
                HStack(alignment: .center, spacing: StopTripSpacing.hStack(compactMode)) {
                    routeBadge
                    VStack(alignment: .leading, spacing: StopTripSpacing.stack(compactMode)) {
                        // The bell shares the headsign's line, not the countdown's
                        // column. Stacked under the countdown it made that column
                        // the tallest thing in the row, and every row paid ~38pt
                        // for it whether or not its text needed the room. Beside
                        // the headsign it costs the headsign some width and the
                        // time-and-status line below, which is the one that runs
                        // long ("8:24 AM 8:26 AM · 2 min late"), none.
                        HStack(alignment: .center, spacing: 8) {
                            headsignText
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if bellSharesHeadsignLine {
                                alarmCircleButton
                                    // The circle is taller than a line of headline
                                    // text; let it overhang rather than set the height.
                                    .padding(.vertical, -Self.alarmCircleOverhang)
                            }
                        }
                        detailLines
                    }
                    // The text takes every point the badge and the countdown
                    // leave. A `Spacer` here cost a second round of the stack's
                    // spacing, which is width the status line can use.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .center, spacing: 4) {
                        VStack(spacing: 1) {
                            countdown
                            if let missedTravel = shownMissedTravel {
                                missedTravelLabel(missedTravel, text: missedTravel.pill.shortText(minutes: missedTravel.minutes))
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        if !bellSharesHeadsignLine {
                            alarmCircleButton
                        }
                    }
                    // A floor as wide as a two-digit countdown, so "7m" and
                    // "14m" rows start their bells and end their text on the
                    // same line down the list. Three digits still grow it.
                    .frame(minWidth: countdownColumnMinWidth)
                }
            }
        }
        .opacity(rowOpacity)
        .overlay(alignment: .leading) {
            if isTransferHighlight {
                // `brandTint`, not `brand`: on the highlighted row `brand` is
                // 2.4:1 in light mode, short of the 3:1 a visual cue needs.
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(uiColor: ThemeColors.shared.brandTint))
                    .frame(width: 4)
                    .padding(.vertical, 4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .tapRowAccessibility(label: accessibilityText, action: onTap)
        .accessibilityIdentifier("departure_row")
        .accessibilityActions {
            if showsAlarmAffordance {
                Button(hasAlarm ? removeAlarmTitle : Strings.addAlarm) {
                    onAlarmToggle()
                }
            }
        }
    }

    // MARK: - Shared pieces (both layouts)

    private var routeBadge: some View {
        RouteBadgeView(
            routeShortName: departure.routeDisplayName,
            routeColor: Color(uiColor: departure.route?.color ?? ThemeColors.shared.brand),
            routeTextColor: departure.route?.textColor.map { Color(uiColor: $0) },
            reducedColors: reducedColors
        )
        .opacity(identityOpacity)
    }

    /// Clamped to two lines (the guide's "clamp + tap" choice): capping row
    /// height keeps more departures visible, and tapping the row opens the trip
    /// panel with the full name. Not at accessibility sizes, where two lines
    /// hold only a word or two and every destination would end the same way.
    /// `clampsHeadsign` turns the clamp off where a tap leads somewhere else.
    private var headsignText: some View {
        Text(departure.tripHeadsign ?? departure.routeDisplayName)
            .font(.stopRowTitle)
            .opacity(identityOpacity)
            .lineLimit(clampsHeadsign && !dynamicTypeSize.isAccessibilitySize ? 2 : nil)
    }

    /// "8:26 AM · 2 min late" on one line, exactly as wide as its text.
    private var timeAndStatusLine: some View {
        HStack(spacing: 6) {
            timeText
            dotSeparator
            statusText
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    /// The time over the status: where the two don't fit on a line (larger
    /// text, a long translation), so neither is ever cut to "2 min ea…".
    private var timeOverStatus: some View {
        VStack(alignment: .leading, spacing: 0) {
            timeText
            statusText
        }
    }

    /// Time and status on one line where they fit, with occupancy beside them
    /// when that fits too. Whatever doesn't fit takes a line of its own:
    /// nothing is dropped or truncated, the row just grows.
    private var detailLines: some View {
        ViewThatFits(in: .horizontal) {
            if let occupancy = shownOccupancy {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    timeAndStatusLine
                    dotSeparator
                    OccupancyBadge(occupancy: occupancy)
                        // As wide as its label, so this option only "fits" when
                        // the whole line does.
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            withOccupancyBelow(timeAndStatusLine)
            withOccupancyBelow(timeOverStatus)
        }
    }

    @ViewBuilder
    private func withOccupancyBelow(_ lines: some View) -> some View {
        if let occupancy = shownOccupancy {
            VStack(alignment: .leading, spacing: StopTripSpacing.stack(compactMode)) {
                lines
                OccupancyBadge(occupancy: occupancy)
            }
        } else {
            lines
        }
    }

    /// Occupancy is shown for real-time departures that report one (§4.1).
    private var shownOccupancy: ArrivalDeparture.OccupancyStatus? {
        guard status.showsOccupancy, let occupancy = departure.occupancyStatus, occupancy != .unknown else { return nil }
        return occupancy
    }

    private var timeText: some View {
        Group {
            if isCondensed {
                Text(timeDisplay.expectedTimeText)
            } else {
                DepartureTimeText(display: timeDisplay)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private var shownMissedTravel: MissedTravel? {
        isCondensed && style == .missed ? missedTravel : nil
    }

    /// A walking figure and "6 min" under the countdown: the departure leaves
    /// sooner than that. Hidden from VoiceOver, whose label for a missed row
    /// says so in words.
    private func missedTravelLabel(_ travel: MissedTravel, text: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: travel.pill.systemImage)
            Text(text)
        }
        .foregroundStyle(.primary)
        .accessibilityHidden(true)
    }

    /// Whether the countdown carries its "Arrives" or "Departs" caption. A
    /// condensed row keeps the one that changes what the rider does (#447): at a
    /// terminal or layover the time is when the vehicle leaves.
    static func showsCaption(isCondensed: Bool, style: Style, status: ArrivalDepartureStatus) -> Bool {
        !isCondensed || style == .past || status == .departing
    }

    private var dotSeparator: some View {
        Text(verbatim: "·").font(.footnote).foregroundStyle(.tertiary)
    }

    private var statusText: some View {
        Text(status.label)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color(uiColor: status.color))
    }

    @ViewBuilder
    private var alarmCircleButton: some View {
        if showsAlarmAffordance {
            Image(systemName: hasAlarm ? "bell.fill" : "bell")
                .accessibilityIdentifier("departure_alarm_bell")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(hasAlarm ? Color.white : Color.secondary)
                .frame(width: alarmCircleSize, height: alarmCircleSize)
                .background(hasAlarm ? Color(uiColor: ThemeColors.shared.departureOnTimeFill) : Color.clear, in: Circle())
                .overlay(Circle().strokeBorder(Color(uiColor: .separator), lineWidth: hasAlarm ? 0 : 1.5))
                // A 44pt target around the smaller circle (HIG: 44pt default). A
                // negative inset grows the shape past the frame, so layout is
                // unchanged. The List clips hit-testing to the row, so on a
                // one-line headsign the top few points of that target fall to
                // the row's inset and stop there. `min`: once text size scales the circle past 44pt,
                // the shape is the circle, never smaller.
                .contentShape(Circle().inset(by: min(0, (alarmCircleSize - GlassCircleMetrics.minimumTouchTarget) / 2)))
                // Use onTapGesture, not Button: inner gestures beat the outer
                // .onTapGesture(perform: onTap) on the row VStack, so tapping the
                // bell fires only the alarm action and never also expands the row.
                // A Button here creates two competing UIGestureRecognizers that enter
                // an infinite resolution loop, pegging the CPU at 100%.
                .onTapGesture { onAlarmToggle() }
        }
    }

    private var countdown: some View {
        CountdownView(
            minutes: departure.arrivalDepartureMinutes,
            isRealTime: status.isRealTime,
            color: style == .past ? Color(uiColor: .tertiaryLabel) : Color(uiColor: status.color),
            caption: Self.showsCaption(isCondensed: isCondensed, style: style, status: departure.arrivalDepartureStatus)
                ? formatters.arrivalDepartureCaption(for: departure.arrivalDepartureStatus, temporalState: departure.temporalState)
                : nil
        )
    }

    private var accessibilityText: String {
        var extras: [String] = []

        if isTransferHighlight {
            extras.append(OBALoc("stop_page.row.a11y_transfer_trip", value: "your transfer trip", comment: "VoiceOver clause appended to a departure row that matches the rider's inbound transfer trip."))
        }

        if style == .missed {
            extras.append(Strings.likelyMissedOnFoot)
        }

        if hasAlarm {
            extras.append(StopPageAccessibilityCopy.alarmSet)
        }

        return DepartureAccessibility.label(
            identity: baseAccessibilityText,
            departure: departure,
            status: status,
            timeDisplay: timeDisplay,
            extraClauses: extras
        )
    }

    private var baseAccessibilityText: String {
        switch style {
        case .past:
            let fmt = OBALoc("stop_page.row.a11y_past_fmt", value: "Route %@ to %@, departed %d minutes ago, %@", comment: "VoiceOver label for a departure row that has already departed: route, headsign, minutes ago, status.")
            // localizedStringWithFormat so the stringsdict plural categories resolve
            // against the rider's locale rather than the root rule.
            return String.localizedStringWithFormat(fmt, departure.routeDisplayName, departure.tripHeadsign ?? "", abs(departure.arrivalDepartureMinutes), status.accessibilityStatusDescription)
        case .normal, .missed:
            return StopPageAccessibilityCopy.upcomingIdentity(
                routeShortName: departure.routeDisplayName,
                headsign: departure.tripHeadsign ?? "",
                minutes: departure.arrivalDepartureMinutes,
                arrivalDepartureStatus: departure.arrivalDepartureStatus,
                adherence: status.accessibilityStatusDescription
            )
        }
    }
}

/// Long-press context-menu actions for a departure row (Alarm / Schedule /
/// Save).
struct DepartureRowActions {
    let canAlarm: Bool
    let hasAlarm: Bool
    let onAlarmToggle: () -> Void
    let onSchedule: () -> Void
    let onBookmark: () -> Void
    let onShowTrip: () -> Void
    let onShareTrip: () -> Void
    /// Lazily builds the long-press preview (a `TripMapHostPreview`, which embeds
    /// the trip map host). Built by the hosting VC so `Application`/UIKit stay out of
    /// the view layer; `AnyView` is acceptable here because it lives inside the
    /// context menu's lazily-evaluated preview closure, not the row structure.
    let makePreview: () -> AnyView
}

extension View {
    /// THE contract for every tap-driven row on this page: one VoiceOver element
    /// with `label` that activates like the tap. `.isButton` only changes the
    /// spoken trait, and the row's tap lives on `.onTapGesture`, which assistive
    /// tech cannot reach, so without an explicit default action VoiceOver
    /// announces "button" and activating does nothing. A default
    /// `.accessibilityAction` touches only the accessibility layer, so it avoids
    /// the nested-Button gesture conflict called out on `alarmCircleButton`.
    ///
    /// `.updatesFrequently` so a focused row re-speaks its changing countdown.
    /// VoiceOver re-reads only the focused element, so this isn't chatty.
    func tapRowAccessibility(label: String, action: @escaping () -> Void) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits([.isButton, .updatesFrequently])
            .accessibilityAction { action() }
    }

    func departureRowActions(_ actions: DepartureRowActions) -> some View {
        self
            .contextMenu(menuItems: {
                Button(action: actions.onShowTrip) {
                    Label(OBALoc("stop_page.row.show_trip", value: "Show Trip Details", comment: "Context menu action opening the full trip screen"), systemImage: "bus")
                }
                if actions.canAlarm {
                    Button(action: actions.onAlarmToggle) {
                        Label(actions.hasAlarm ? removeAlarmTitle : Strings.addAlarm, systemImage: "bell")
                    }
                }
                Button(action: actions.onSchedule) {
                    Label(Strings.schedules, systemImage: "calendar")
                }
                Button(action: actions.onBookmark) {
                    Label(Strings.addBookmark, systemImage: "bookmark")
                }
                Button(action: actions.onShareTrip) {
                    Label(Strings.shareTrip, systemImage: "square.and.arrow.up")
                }
            }, preview: {
                actions.makePreview()
            })
    }
}

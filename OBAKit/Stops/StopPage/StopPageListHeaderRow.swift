//
//  StopPageListHeaderRow.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The Time / Route switch shown in the list header row. Factored out so
/// `StopPageView` stays a thin composition — the mode change side effects
/// (collapse accordions, persist) live in the caller's `onChange`.
///
/// A custom capsule control rather than a segmented `Picker`: taller segments and
/// a Liquid Glass backdrop on iOS 26+ (an ultra-thin-material capsule stands
/// in on earlier versions). The selected pill slides between segments via
/// `matchedGeometryEffect`; the caller's `withAnimation` drives it.
///
/// Sized to its content, not to the row: the design puts it at the trailing end
/// of a row it shares with the Past toggle. `StopPageListHeaderRow` owns that
/// layout.
///
/// Labels are one-word nouns per the HIG's guidance for segmented controls
/// ("Use nouns or noun phrases for segment labels", and keep content a similar
/// size in each segment) — which "Chronological" and "By route" were not.
struct StopPageModeToggle: View {
    let mode: StopSort
    let onChange: (StopSort) -> Void

    @Namespace private var selectionNamespace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// At accessibility sizes the two segments stack as full-width rows (the
    /// guide's layout) instead of splitting one line — each label gets the
    /// whole row's width, so neither truncates.
    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        let layout = isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 2))
            : AnyLayout(HStackLayout(spacing: 2))
        layout {
            segment(.time, title: Self.title(for: .time))
            segment(.route, title: Self.title(for: .route))
        }
        // Sideways only: the rim's top and bottom are inside each segment, so
        // they count toward its touch target. See `segment(_:title:)`.
        .padding(.horizontal, 3)
        .modifier(GlassContainerBackground(usesCapsule: !isAccessibilitySize))
        .frame(maxWidth: isAccessibilitySize ? .infinity : nil)
    }

    /// "Time" or "Route". Shared with the map sheet's `StopSheetSortControl`.
    static func title(for mode: StopSort) -> String {
        switch mode {
        case .time: OBALoc("stop_page.mode.time", value: "Time", comment: "Stop page mode toggle: flat time-sorted list")
        case .route: OBALoc("stop_page.mode.route", value: "Route", comment: "Stop page mode toggle: grouped by route")
        }
    }

    /// Text only (#1754): the words already say what each segment does, and the
    /// icons were one more shape in a busy header.
    private func segment(_ value: StopSort, title: String) -> some View {
        Button {
            if mode != value { onChange(value) }
        } label: {
            Text(title)
                .font(.subheadline.weight(mode == value ? .bold : .semibold))
                .foregroundStyle(mode == value ? Color.primary : Color.secondary)
                // One line beside the Past control; at accessibility sizes the
                // segment has the row to itself, and wraps rather than truncating.
                .lineLimit(isAccessibilitySize ? nil : 1)
                // The label reports its full width no matter what the row proposes,
                // so a segment can never answer a tight proposal by truncating to
                // "Ro…". When the row genuinely can't hold both controls side by
                // side, `StopPageListHeaderRow`'s `ViewThatFits` stacks them
                // instead — a wider row rather than a clipped word.
                //
                // Only where that fallback exists. The accessibility branch bypasses
                // `ViewThatFits` entirely, and the segments there already get the
                // whole row's width from the `maxWidth: .infinity` below, so
                // fixing the size would buy nothing and would stop an over-long
                // localization from wrapping.
                .fixedSize(horizontal: !isAccessibilitySize, vertical: false)
                // A floor rather than a fixed width, so the two segments come out
                // near-equal (the HIG's "keep segment size consistent") without
                // clipping a longer localization of either noun.
                .frame(minWidth: isAccessibilitySize ? nil : 76, maxWidth: isAccessibilitySize ? .infinity : nil, minHeight: Self.pillHeight)
                .padding(.horizontal, isAccessibilitySize ? 0 : 6)
                .background {
                    if mode == value {
                        selectionShape
                            .fill(Color(uiColor: .systemBackground))
                            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                            .matchedGeometryEffect(id: "selectedSegment", in: selectionNamespace)
                    }
                }
                // The container's rim above and below the pill, inside the segment
                // rather than around the whole toggle, so a tap there selects it:
                // a 38pt pill becomes a 44pt target (HIG) without the toggle growing
                // past 44pt.
                .padding(.vertical, Self.rimWidth)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(mode == value ? [.isButton, .isSelected] : [.isButton])
    }

    /// The container's inset around the selected pill.
    static let rimWidth: CGFloat = 3
    /// The selected pill's height: with the rim above and below it, the HIG's
    /// 44pt minimum touch target.
    static let pillHeight = GlassCircleMetrics.minimumTouchTarget - 2 * rimWidth

    /// Capsule segments inside the capsule container; rounded rectangles when
    /// the segments stack (a capsule around a multi-line label reads poorly).
    private var selectionShape: AnyShape {
        isAccessibilitySize
            ? AnyShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            : AnyShape(Capsule())
    }
}

/// The row above the departure list: the Past disclosure on the leading edge, the
/// mode toggle on the trailing one.
///
/// The two used to sit on separate rows, with the toggle spanning the full width
/// and the Past control tucked into a section header beside an "Arrivals &
/// Departures" title. That title is gone: it names the one thing the sheet is
/// unambiguously showing, and the sheet's vertical budget is the scarce resource
/// here.
struct StopPageListHeaderRow: View {
    let mode: StopSort
    /// Zero in grouped mode, which has no past partition — the leading half of
    /// the row is then simply empty.
    let pastCount: Int
    let showPast: Bool
    let onTogglePast: () -> Void
    let onChangeMode: (StopSort) -> Void
    /// False on the map sheet, whose header has the sort menu. There the row
    /// appears only when every departure has left, for its Past control.
    var showsModeToggle = true

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        Group {
            // Stacked at accessibility sizes: the toggle already goes full-width and
            // two-line there, so keeping the Past control beside it would leave it a
            // sliver.
            if isAccessibilitySize {
                stacked
            } else {
                // Neither control may truncate (both are one-word-ish tokens that
                // stop meaning anything clipped), so when the two can't share a
                // line — a long localization, a narrow device, a large-but-not-yet-
                // accessibility type size — they get a line each instead.
                ViewThatFits(in: .horizontal) {
                    sideBySide
                    stacked
                }
            }
        }
        .padding(.vertical, 2)
        // The visible "Arrivals & Departures" title was dropped to save vertical
        // space, which left VoiceOver's Headings rotor with no anchor for the list
        // itself. `.contain` keeps the Past and mode controls individually
        // focusable while naming the group they belong to.
        //
        // Whether the header trait on a *container* also surfaces in the Headings
        // rotor is unverified — containers aren't focusable elements, so it may
        // not. If a device check says it doesn't, the anchor has to be a real
        // element: a visually hidden `Text` heading above this row.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.departuresHeading)
        .accessibilityAddTraits(.isHeader)
    }

    /// Shared with `StopPageView`'s Departures rotor: the heading and the rotor
    /// name the same list, so they must not drift in translation.
    static let departuresHeading = OBALoc("stop_page.departures_heading", value: "Departures", comment: "VoiceOver-only heading that anchors the departures list in the Headings rotor, and the title of the rotor itself; not shown on screen.")

    private var sideBySide: some View {
        HStack(spacing: 12) {
            if pastCount > 0 {
                pastButton
            }
            Spacer(minLength: 0)
            if showsModeToggle {
                StopPageModeToggle(mode: mode, onChange: onChangeMode)
            }
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 8) {
            if pastCount > 0 {
                pastButton
            }
            if showsModeToggle {
                StopPageModeToggle(mode: mode, onChange: onChangeMode)
            }
        }
    }

    /// The Past button's visible title: "3 earlier", or "Hide past" while the
    /// past departures show.
    static func pastToggleTitle(count: Int, showPast: Bool) -> String {
        showPast
            ? OBALoc("stop_page.past_toggle_hide", value: "Hide past", comment: "Button hiding recently departed trips")
            : CountPlural.format(OBALoc("stop_page.past_toggle_earlier_fmt", value: "%d earlier", comment: "Button on the stop page revealing recently departed trips. %d is the count. Plural forms live in Localizable.stringsdict; this value is only the not-found fallback."), count: count)
    }

    /// A neutral capsule with a chevron, not bare text: as a label alone it read
    /// as a section heading, and nothing said it would open anything. Label
    /// colour on the header's neutral fill (#1754): colour in this header is kept
    /// for data, and this is a control.
    ///
    /// The chevron leads and points up while the earlier departures are hidden,
    /// since they appear above the upcoming ones; it flips once they show.
    private var pastButton: some View {
        Button(action: togglePastAndAnnounce) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.up")
                    .font(.caption2.weight(.bold))
                    .rotationEffect(.degrees(showPast ? 180 : 0))
                    .accessibilityHidden(true) // decorative; the label carries the state
                Text(Self.pastToggleTitle(count: pastCount, showPast: showPast))
                    .font(.subheadline.weight(.semibold))
                    // Same reason as the toggle's segments: the count and the verb
                    // are the whole message, so the row grows or wraps rather than
                    // clipping either. At accessibility sizes the button has a line
                    // of its own, and wraps within it rather than running off the
                    // screen.
                    .lineLimit(isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: !isAccessibilitySize, vertical: false)
            }
            .foregroundStyle(Color(uiColor: .label))
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(Color(uiColor: .secondarySystemFill), in: Capsule())
            // A 44pt target (HIG) around the 34pt capsule, which keeps its size.
            .frame(minHeight: GlassCircleMetrics.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The visible "3 earlier" is a glanceable token; spoken aloud it needs to
        // say what activating actually does.
        .accessibilityLabel(Self.pastToggleActionTitle(count: pastCount, showPast: showPast))
    }

    /// "Show 3 past departures" / "Hide past departures": what the Past control
    /// does, in full. Its spoken label here, and its title in the map sheet's
    /// `StopSheetSortControl`.
    static func pastToggleActionTitle(count: Int, showPast: Bool) -> String {
        showPast
            ? OBALoc("stop_page.past_toggle_hide_a11y", value: "Hide past departures", comment: "VoiceOver label for the button hiding recently departed trips")
            : CountPlural.format(OBALoc("stop_page.past_toggle_show_a11y_fmt", value: "Show %d past departures", comment: "VoiceOver label for the button revealing recently departed trips. %d is the count. Plural forms live in Localizable.stringsdict; the value above is only the not-found fallback."), count: count)
    }

    /// Toggling the disclosure inserts or removes rows well below this button,
    /// which VoiceOver has no reason to re-read — so say what just happened.
    /// Announced here rather than by the callers because this row is where both
    /// the count and the direction are already known.
    private func togglePastAndAnnounce() {
        onTogglePast()
        Self.announcePastToggle(count: pastCount, wasShowing: showPast)
    }

    static func announcePastToggle(count: Int, wasShowing showPast: Bool) {
        let message = showPast
            ? OBALoc("stop_page.a11y.past_hidden", value: "Past departures hidden", comment: "VoiceOver announcement when the Past disclosure is closed.")
            : CountPlural.format(OBALoc("stop_page.a11y.past_shown_fmt", value: "Showing %d past departures", comment: "VoiceOver announcement when the Past disclosure is opened. %d is the count. Plural forms live in Localizable.stringsdict; the value above is only the not-found fallback."), count: count)
        AccessibilityNotification.Announcement(message).post()
    }
}

/// The toggle's backdrop: real Liquid Glass on iOS 26+, an ultra-thin-material
/// shape with a hairline rim on earlier versions. Capsule by default; a
/// rounded rectangle when the segments stack at accessibility sizes.
///
/// Internal rather than file-private: `StopPageFooterSection`'s "Load more"
/// capsule deliberately echoes this same backdrop.
struct GlassContainerBackground: ViewModifier {
    let usesCapsule: Bool

    private var shape: AnyShape {
        usesCapsule ? AnyShape(Capsule()) : AnyShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5))
        }
    }
}

//
//  StopPageHeaderView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The full-bleed dark map header: an always-dark snapshot background under a
/// dark scrim, with the identity block bottom-left in white — the "last
/// updated" status line, stop name, the code/direction subtitle with inline
/// route chips (wrapping onto as many lines as needed, never truncated), and
/// the travel pills — a walk estimate and a bike estimate, each at the user's
/// respective speed and always shown regardless of Bike Mode (§4.5). What
/// tapping one does is up to `StopDirectionsPill`.
///
/// A plain-value view: it never touches `StopViewModel`. The map snapshot is
/// produced by a `snapshotLoader` closure supplied by the hosting VC, so the
/// view stays UIKit-free. Per the standing amendment, the snapshot size is
/// derived from the card's laid-out width (via `onGeometryChange`) rather than
/// `UIScreen.main`.
struct StopPageHeaderView: View {
    let stop: Stop
    /// Walk time at the user's walking speed — always shown, independent of Bike Mode.
    let walkTime: WalkTimeInfo?
    /// Bike time at the user's cycling speed — always shown, independent of Bike Mode.
    let bikeTime: WalkTimeInfo?
    /// The "Updated: …" line; empty hides it.
    let statusText: String
    let snapshotLoader: (CGSize) async -> UIImage?
    /// What the walk and bike chips do (VC-owned); see `StopDirectionsPill`.
    let pillDirections: StopPillDirections

    @State private var snapshot: UIImage?
    @State private var cardWidth: CGFloat = 0

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Minimum card height; the card grows beyond it when the identity block
    /// needs more room (wrapped chips, Dynamic Type). Scales with Dynamic Type
    /// so the stop name has room at larger text sizes (standing amendment).
    @ScaledMetric(relativeTo: .title2) private var cardHeight: CGFloat = 170

    private var subtitle: String {
        Formatters.formattedCodeAndDirection(stop: stop)
    }

    /// Sorted, de-duplicated route short names for the chips row. Mirrors
    /// `Formatters.formattedRoutes`' filtering (some agencies omit short names).
    private var routeChipNames: [String] {
        var seen = Set<String>()
        return stop.routes
            .map(\.shortName)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                if !statusText.isEmpty {
                    HeaderStatusLine(statusText: statusText)
                }
                Text(stop.name)
                    .font(.stopPageTitle)
                    .foregroundStyle(.white)
                    // No limit at accessibility sizes, where two lines hold a word
                    // or two: this card scrolls with the list, so a long name only
                    // makes it taller.
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                // At accessibility sizes the subtitle takes a line of its own, where
                // it wraps: `FlowLayout` never wraps a `Text`, so in the flow below it
                // ran off the card, cut off mid-word.
                if dynamicTypeSize.isAccessibilitySize {
                    subtitleText
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Subtitle + chips flow together and wrap onto as many lines as
                // the routes need — chips are never compressed or dropped.
                FlowLayout(hSpacing: 4, vSpacing: 4) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        subtitleText
                            .padding(.trailing, 4)
                    }
                    // Its own item, not appended to the subtitle: `FlowLayout` never wraps
                    // a `Text`, so at large sizes the subtitle runs off the card and would
                    // take the symbol with it.
                    if StopWheelchairBoardingMark(stop.wheelchairBoarding) == .symbol {
                        Image(systemName: StopWheelchairBoardingMark.symbolName)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.trailing, 4)
                    }
                    ForEach(routeChipNames, id: \.self) { name in
                        routeChip(name)
                    }
                }
                // Under the chips rather than in the flow, for the same reason: these
                // words must not be cut off at large text sizes.
                if let wheelchairLine = StopWheelchairBoardingMark.line(for: stop.wheelchairBoarding) {
                    wheelchairLine
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // One combined VoiceOver element for the identity text; the walk
            // button below stays separate so it remains individually
            // focusable and activatable.
            .accessibilityElement(children: .combine)
            // What the map pin says (name, direction, "Routes: …", stop ID), so the
            // Headings rotor lists the stop by name. The "Updated: …" line is the
            // value: it changes every few seconds, and as the start of the label
            // it read before the stop's name.
            .accessibilityLabel(Formatters.formattedAccessibilityLabel(stop: stop))
            .accessibilityValue(statusText)
            // The screen's title: mark it a heading so it anchors VoiceOver's
            // Headings rotor for quick top-of-page navigation.
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("stop_page_header")
            // Two independent estimates: the walk chip (tappable, opens walking
            // directions) and the bike chip. Both are always shown when
            // available — Bike Mode only affects the arrival split, not these.
            // FlowLayout, not HStack: the subtitle/route chips above never
            // compress or drop at accessibility sizes, and two side-by-side
            // pills with no wrap would be the one thing on this card that does.
            //
            // `FlowLayout` sizes subviews with an unspecified proposal, which a
            // `Button` answers with a greedy height — that is what once stretched
            // the sheet header's walk pill down the whole sheet (5a95d4fe), and
            // neither `.buttonStyle(.plain)` nor `.fixedSize()` on the `Button`
            // held. So nothing in this row is a `Button`; see `StopTravelPill`.
            if walkTime != nil || bikeTime != nil {
                FlowLayout(hSpacing: 8, vSpacing: 8) {
                    // Each mode gets its own solid fill (walk: on-time green, bike:
                    // blue) so the two estimates read as distinct at a glance.
                    if let walkTime {
                        travelChip(.walk, walkTime, fill: ThemeColors.shared.departureOnTimeFill)
                    }
                    if let bikeTime {
                        travelChip(.bike, bikeTime, fill: ThemeColors.shared.blue)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: cardHeight, alignment: .bottomLeading)
        // The snapshot is a background so the identity block drives the card's
        // height — it can grow past `cardHeight` instead of clipping content.
        .background {
            ZStack {
                if let snapshot {
                    Image(uiImage: snapshot)
                        .resizable()
                        .scaledToFill()
                        .accessibilityHidden(true) // decorative map backdrop
                } else {
                    Color.black
                }
                // Dark scrim so the white identity block reads over any map
                // content, heaviest behind the text.
                LinearGradient(
                    colors: [.black.opacity(0.35), .black.opacity(0.45), .black.opacity(0.7)],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        .clipped()
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            cardWidth = newWidth
        }
        .task(id: cardWidth) {
            // MapSnapshotter needs concrete dimensions; commit to the laid-out
            // card size once it's known. Keep the first snapshot on later
            // width changes (scaledToFill adapts) rather than re-rendering.
            guard cardWidth > 0, snapshot == nil else { return }
            snapshot = await snapshotLoader(CGSize(width: cardWidth, height: cardHeight))
        }
    }

    private var subtitleText: some View {
        Text(subtitle)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white.opacity(0.75))
    }

    private func routeChip(_ name: String) -> some View {
        Text(name)
            .font(.caption2.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            // A route's short name: a token, never wrapped. The chips flow onto
            // more lines instead.
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func travelChip(_ pill: StopDirectionsPill, _ info: WalkTimeInfo, fill: UIColor) -> some View {
        StopTravelPill(
            pill: pill, info: info,
            font: .footnote.weight(.heavy), foreground: .white, fill: Color(uiColor: fill),
            horizontalPadding: 12, verticalPadding: 6,
            directions: pillDirections
        )
    }
}
/// Skeleton stand-in for the header card, shown while `Stop` is still unknown
/// (a stop opened by bare ID — Recents, deep links — has no model until the
/// first fetch returns). Mirrors the real card's dark backdrop, minimum
/// height, and bottom-leading identity block so the page opens with its full
/// shape instead of decapitated.
struct StopPageHeaderPlaceholderView: View {
    @ScaledMetric(relativeTo: .title2) private var cardHeight: CGFloat = 170
    @ScaledMetric(relativeTo: .title2) private var nameLineHeight: CGFloat = 22
    @ScaledMetric(relativeTo: .footnote) private var chipLineHeight: CGFloat = 18

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            skeletonLine(width: 210, height: nameLineHeight)
            HStack(spacing: 4) {
                skeletonLine(width: 110, height: chipLineHeight)
                ForEach(0..<3, id: \.self) { _ in
                    skeletonLine(width: 30, height: chipLineHeight)
                }
            }
        }
        // Pulses the skeleton lines so the card reads as actively loading,
        // not stalled. Static under Reduce Motion, per the global constraints.
        .opacity(reduceMotion ? 1 : (pulsing ? 0.4 : 1))
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: cardHeight, alignment: .bottomLeading)
        // A fixed dark gray rather than the real card's pre-snapshot black:
        // in dark mode the page background is black, and a black card there
        // has no visible edges — the skeleton lines just float in space.
        .background {
            ZStack {
                Color(white: 0.14)
                LinearGradient(
                    colors: [.black.opacity(0.35), .black.opacity(0.45), .black.opacity(0.7)],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        .clipped()
        .accessibilityHidden(true) // decorative; the loading row below announces progress
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
    }

    private func skeletonLine(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.white.opacity(0.22))
            .frame(width: width, height: height)
    }
}

/// The "Updated: …" line atop the header's identity block, with a pulsing
/// on-time dot. The pulse is gated on Reduce Motion (static when reduced),
/// per the global constraints.
private struct HeaderStatusLine: View {
    let statusText: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false
    /// Grows with the status text beside it.
    @ScaledMetric(relativeTo: .caption) private var dotSize: CGFloat = 7

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color(uiColor: ThemeColors.shared.departureOnTime))
                .frame(width: dotSize, height: dotSize)
                .opacity(reduceMotion ? 1 : (pulsing ? 1 : 0.35))
            Text(statusText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
    }
}

// MARK: - Preview

#Preview {
    let json = """
    {
        "code": "2255",
        "direction": "N",
        "id": "1_2255",
        "lat": 47.6543,
        "lon": -122.3133,
        "locationType": 0,
        "name": "E Pine St & 15th Ave",
        "routeIds": ["1_102574", "1_100169", "1_102581"],
        "routes": [
            {"agencyId": "1", "id": "1_102574", "shortName": "11", "type": 3},
            {"agencyId": "1", "id": "1_100169", "shortName": "43", "type": 3},
            {"agencyId": "1", "id": "1_102581", "shortName": "49", "type": 3}
        ],
        "wheelchairBoarding": "unknown"
    }
    """
    // swiftlint:disable force_try
    let stop = try! JSONDecoder().decode(Stop.self, from: Data(json.utf8))
    // swiftlint:enable force_try

    VStack(spacing: 8) {
        StopPageHeaderView(
            stop: stop,
            walkTime: WalkTimeInfo(walkMinutes: 7, distance: 520),
            bikeTime: WalkTimeInfo(walkMinutes: 3, distance: 520),
            statusText: "Updated: 2 min ago",
            snapshotLoader: { _ in nil },
            pillDirections: .none
        )
        StopPageHeaderView(
            stop: stop,
            walkTime: nil,
            bikeTime: nil,
            statusText: "",
            snapshotLoader: { _ in nil },
            pillDirections: .none
        )
        StopPageHeaderPlaceholderView()
    }
}

/// Minimal leading-aligned wrapping layout: subviews flow left-to-right at
/// their ideal sizes and break onto new lines as needed, so chips wrap instead
/// of compressing or truncating. Shared by the header's subtitle + route chips,
/// its walk/bike travel-pill row, the sheet header's pills + chips row, and the
/// grouped card's upcoming-trip chips at accessibility sizes.
///
/// Subviews are sized with an unspecified proposal, which a `Button` answers with
/// a greedy height — so callers put `Text`-shaped tappable views in here, never
/// a `Button` (see `StopTravelPill`).
struct FlowLayout: Layout {
    var hSpacing: CGFloat = 4
    var vSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + vSpacing
                lineHeight = 0
            }
            x += size.width + hSpacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - hSpacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + vSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: .unspecified)
            x += size.width + hSpacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

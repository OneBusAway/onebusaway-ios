//
//  TripLiveActivitySmallCardView.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import SwiftUI

/// Route and minutes on the first line, then the headsign and how the bus is
/// running — what the rider glances at on their wrist or CarPlay (`.small`
/// supplemental Live Activity family).
public struct TripLiveActivitySmallCardView: View {
    public let staticData: TripAttributes.StaticData
    public let contentState: TripAttributes.ContentState
    /// From `ActivityViewContext.isStale` — ActivityKit flips this after `staleDate`.
    public let isStale: Bool
    /// Optional fixed clock used by unit tests; production callers leave this `nil`.
    public let now: Date?

    private let presenter = TripActivityPresenter()

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    public init(
        staticData: TripAttributes.StaticData,
        contentState: TripAttributes.ContentState,
        isStale: Bool = false,
        now: Date? = nil
    ) {
        self.staticData = staticData
        self.contentState = contentState
        self.isStale = isStale
        self.now = now
    }

    struct DisplayState {
        let trailingState: TripActivityPresenter.DynamicIslandTrailingState
        let statusText: String?
        let statusColor: Color
    }

    func displayState(at effectiveNow: Date) -> DisplayState {
        let primaryColor = presenter.primaryColor(for: contentState, now: effectiveNow)
        return DisplayState(
            trailingState: presenter.trailingState(for: contentState, now: effectiveNow),
            statusText: isStale ? nil : presenter.statusText(for: contentState, now: effectiveNow),
            statusColor: Color(uiColor: primaryColor)
        )
    }

    public var body: some View {
        let effectiveNow = now ?? Date()
        let state = displayState(at: effectiveNow)

        VStack(alignment: .leading, spacing: 2) {
            // Dim arrival content only; the warning stays full opacity (#1376).
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(staticData.routeDisplayName)
                        .font(.system(.headline, design: .rounded, weight: .heavy))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    switch state.trailingState {
                    case .countdown(let primary):
                        CountdownView(
                            departure: primary.departureDate,
                            isRealTime: primary.scheduleStatus != .unknown,
                            color: Color(uiColor: presenter.color(for: primary)),
                            isLiveActivity: true
                        )
                    case .fallback(let text, _):
                        Text(verbatim: text)
                            .font(.system(.title2, design: .rounded, weight: .heavy))
                            .monospacedDigit()
                            .foregroundStyle(state.statusColor)
                            .lineLimit(1)
                    }
                }
                Text(staticData.routeHeadsign)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .opacity(LiveActivityStaleChrome.contentOpacity(isStale: isStale))

            if let statusText = state.statusText {
                Text(statusText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(state.statusColor)
                    .lineLimit(1)
            } else {
                Label(LiveActivityStaleChrome.warningText, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LiveActivityStaleChrome.warningColor)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // Speaks the same route/headsign/fallback contract as the Dynamic Island.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(
            staticData: staticData,
            contentState: contentState,
            isStale: isStale,
            isLuminanceReduced: isLuminanceReduced,
            now: effectiveNow,
            presenter: presenter
        ))
        .accessibilityAddTraits(.updatesFrequently)
    }

    static func accessibilitySegments(
        staticData: TripAttributes.StaticData,
        contentState: TripAttributes.ContentState,
        isStale: Bool,
        now: Date,
        presenter: TripActivityPresenter = TripActivityPresenter()
    ) -> [TripActivityPresenter.SpokenSegment] {
        presenter.dynamicIslandAccessibilitySegments(
            staticData: staticData,
            contentState: contentState,
            isStale: isStale,
            now: now
        )
    }

    /// Splices ticking spoken countdowns and fallback status text between the
    /// static segments so the `.small` card speaks the same words as the Dynamic Island.
    public static func accessibilityLabel(
        staticData: TripAttributes.StaticData,
        contentState: TripAttributes.ContentState,
        isStale: Bool,
        isLuminanceReduced: Bool,
        now: Date,
        presenter: TripActivityPresenter = TripActivityPresenter()
    ) -> Text {
        let segments = accessibilitySegments(
            staticData: staticData,
            contentState: contentState,
            isStale: isStale,
            now: now,
            presenter: presenter
        )
        return TripActivityPresenter.spokenText(segments, isLuminanceReduced: isLuminanceReduced)
    }
}

#endif // os(iOS)

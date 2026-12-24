//
//  MarqueeText.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// A single line of text that scrolls when it is wider than the space it is given, and sits
/// still when it fits. With Reduce Motion on it never scrolls: it wraps to show all of it, or
/// where `wrapsWhenStill` is `false` keeps to one line and truncates.
struct MarqueeText: View {
    let text: String
    let textStyle: Font.TextStyle
    /// Whether text that may not scroll wraps instead. `false` where there is room for one line
    /// only, so a second line isn't clipped.
    var wrapsWhenStill = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var availableWidth: CGFloat = 0
    @State private var scrollStart = Date.now

    private var motion: MarqueeMotion {
        MarqueeMotion(textWidth: textWidth, availableWidth: availableWidth, reduceMotion: reduceMotion)
    }

    var body: some View {
        let lineLimit = motion.lineLimit(wrapsWhenStill: wrapsWhenStill)
        // Sized to the space offered, never wider, so a long title can't push the row apart.
        // It is what shows when the text fits or Reduce Motion is on.
        Text(text)
            .font(.system(textStyle))
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: lineLimit == nil)
            .opacity(motion.scrolls ? 0 : 1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            .background(alignment: .leading) {
                // The text's own width, to compare with the space it was given.
                Text(text)
                    .font(.system(textStyle))
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if motion.scrolls {
                    scrollingText
                }
            }
            .onChange(of: text) { scrollStart = .now }
            .onChange(of: motion.scrolls) { scrollStart = .now }
            // Read once, as the whole text, however it is drawn.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
    }

    /// Two copies a gap apart, so the second slides in as the first leaves, then back home.
    /// They are drawn rather than laid out: `Text` copies, even hidden, stretch the title's
    /// accessibility frame to their full width, off screen.
    private var scrollingText: some View {
        TimelineView(.animation) { context in
            let offset = motion.offset(after: context.date.timeIntervalSince(scrollStart))
            Canvas { canvas, size in
                let line = canvas.resolve(Text(text).font(.system(textStyle)))
                let start = CGPoint(x: -offset, y: size.height / 2)
                canvas.draw(line, at: start, anchor: .leading)
                canvas.draw(line, at: CGPoint(x: start.x + motion.textWidth + MarqueeMotion.gap, y: start.y), anchor: .leading)
            }
            .mask { fade(leading: offset > 0) }
        }
        .accessibilityHidden(true)
    }

    /// Fades the text out at the trailing edge, and at the leading edge once it has moved.
    private func fade(leading: Bool) -> some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [leading ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: MarqueeMotion.gap)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: MarqueeMotion.gap)
        }
    }
}

/// When `MarqueeText` scrolls and how far it has gone, apart from the view so it can be tested.
/// The timing is MarqueeLabel's defaults, which the trip page's title used before.
struct MarqueeMotion: Equatable {
    /// Between the end of the text and its next copy, and the width of the fades.
    static let gap = ThemeMetrics.padding
    /// How long the text rests at home before each pass.
    static let pause: TimeInterval = 1
    /// How long one pass takes, whatever the text's length.
    static let passDuration: TimeInterval = 7

    let textWidth: CGFloat
    let availableWidth: CGFloat
    let reduceMotion: Bool

    /// Only text wider than its space scrolls, and none with Reduce Motion on. Nothing scrolls
    /// before the space has been measured.
    var scrolls: Bool {
        !reduceMotion && availableWidth > 0 && textWidth > availableWidth
    }

    /// How many lines the text may take. One, which fits, scrolls or truncates, unless Reduce
    /// Motion is on and it is allowed to wrap: then there is no limit.
    func lineLimit(wrapsWhenStill: Bool) -> Int? {
        reduceMotion && wrapsWhenStill ? nil : 1
    }

    /// How far left the text has moved `elapsed` seconds after it began to scroll. It rests for
    /// `pause`, then over `passDuration` moves one copy and the gap, which puts the next copy
    /// where the first began, and starts again.
    func offset(after elapsed: TimeInterval) -> CGFloat {
        guard scrolls, elapsed > 0 else { return 0 }
        let intoPass = elapsed.truncatingRemainder(dividingBy: Self.pause + Self.passDuration) - Self.pause
        guard intoPass > 0 else { return 0 }
        return (textWidth + Self.gap) * CGFloat(intoPass / Self.passDuration)
    }
}

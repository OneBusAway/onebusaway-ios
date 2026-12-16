//
//  TransitAlertViewModel.swift
//  OBAKit
//
//  Created by Alan Chu on 1/16/21.
//

import OBAKitCore
import Foundation
import UIKit

/// Resolved, sanitized content model for rendering a `TransitAlertViewModel` natively.
struct TransitAlertDetailContent {
    let title: String
    let body: String
    let destinationURL: URL?

    init(alert: TransitAlertViewModel, locale: Locale = .current) {
        self.title = alert.title(forLocale: locale) ?? Strings.serviceAlert
        self.body = alert.body(forLocale: locale) ?? OBALoc(
            "transit_alert.no_additional_details.body",
            value: "No additional details available.",
            comment: "A notice when a transit alert doesn't have body text."
        )
        if let url = alert.url(forLocale: locale), Self.isValidAlertURL(url) {
            self.destinationURL = url
        } else {
            self.destinationURL = nil
        }
    }

    /// Returns `true` when `url` has an `http` or `https` scheme (case-insensitive).
    static func isValidAlertURL(_ url: URL) -> Bool {
        url.isHTTPOrHTTPS
    }

    /// Builds an attributed string for the alert body using inline Markdown parsing
    /// and plain-text link detection, while stripping any non-HTTP/HTTPS links and
    /// scaling fonts for the given `traitCollection`.
    func attributedBody(
        compatibleWith traitCollection: UITraitCollection = .current,
        textColor: UIColor = .label,
        linkColor: UIColor = .accentColor
    ) -> NSAttributedString {
        let baseFont = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        return Self.attributedBody(
            from: body,
            baseFont: baseFont,
            textColor: textColor,
            linkColor: linkColor
        )
    }

    static func attributedBody(
        from rawBody: String,
        baseFont: UIFont,
        textColor: UIColor = .label,
        linkColor: UIColor = .accentColor
    ) -> NSAttributedString {
        var parsed = (try? AttributedString(
            markdown: rawBody,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        )) ?? AttributedString(rawBody)

        for run in parsed.runs where run.link.map({ !isValidAlertURL($0) }) == true {
            parsed[run.range].link = nil
        }

        let mutable = NSMutableAttributedString(string: String(parsed.characters))
        let fullRange = NSRange(location: 0, length: mutable.length)
        mutable.addAttributes([
            .font: baseFont,
            .foregroundColor: textColor
        ], range: fullRange)

        applyMarkdownAttributes(from: parsed, to: mutable, baseFont: baseFont, linkColor: linkColor)
        applyDetectedHTTPLinks(to: mutable, linkColor: linkColor)
        return mutable
    }

    private static func applyMarkdownAttributes(
        from parsed: AttributedString,
        to mutable: NSMutableAttributedString,
        baseFont: UIFont,
        linkColor: UIColor
    ) {
        for run in parsed.runs {
            let range = NSRange(run.range, in: parsed)
            guard range.location != NSNotFound, range.length > 0 else { continue }

            let traits = symbolicTraits(for: run.inlinePresentationIntent)
            if !traits.isEmpty {
                mutable.addAttribute(.font, value: baseFont.withTraits(traits: traits), range: range)
            }

            if let link = run.link, isValidAlertURL(link) {
                mutable.addAttributes([
                    .link: link,
                    .foregroundColor: linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ], range: range)
            }
        }
    }

    private static func symbolicTraits(for intent: InlinePresentationIntent?) -> UIFontDescriptor.SymbolicTraits {
        guard let intent else { return [] }
        var traits: UIFontDescriptor.SymbolicTraits = []
        if intent.contains(.stronglyEmphasized) {
            traits.insert(.traitBold)
        }
        if intent.contains(.emphasized) {
            traits.insert(.traitItalic)
        }
        return traits
    }

    private static func applyDetectedHTTPLinks(to mutable: NSMutableAttributedString, linkColor: UIColor) {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return
        }
        let matches = detector.matches(in: mutable.string, options: [], range: NSRange(location: 0, length: mutable.length))
        for match in matches {
            guard let url = match.url,
                  isValidAlertURL(url),
                  match.range.location != NSNotFound,
                  match.range.length > 0 else {
                continue
            }
            var effectiveRange = NSRange(location: 0, length: 0)
            guard mutable.attribute(.link, at: match.range.location, effectiveRange: &effectiveRange) == nil else {
                continue
            }
            mutable.addAttributes([
                .link: url,
                .foregroundColor: linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: match.range)
        }
    }
}

nonisolated struct TransitAlertDataListViewModel: OBAListViewItem {
    let transitAlert: TransitAlertViewModel

    let id: UUID = UUID()
    let title: String
    let body: String
    let localizedURL: URL?

    let isUnread: Bool

    /// Truncated summary for UILabel performance. Agencies often provide long
    /// summaries, which causes poor UI performance for us. See #264 & #266.
    var subtitle: String { return String(body.prefix(256)) }
    var onSelectAction: OBAListViewAction<TransitAlertDataListViewModel>?

    var configuration: OBAListViewItemConfiguration {
        var config = OBAListRowConfiguration(
            text: .string(title),
            secondaryText: .string(subtitle),
            appearance: .subtitle,
            accessoryType: .disclosureIndicator)

        if isUnread {
            config.image = Icons.unreadAlert.applyingSymbolConfiguration(.init(textStyle: .body))
        } else {
            config.image = Icons.readAlert.applyingSymbolConfiguration(.init(textStyle: .body))
        }
        config.textConfig.numberOfLines = 2
        config.secondaryTextConfig.numberOfLines = 3

        config.textConfig.accessibilityNumberOfLines = 5
        config.secondaryTextConfig.accessibilityNumberOfLines = 8

        return .custom(config)
    }

    init<TA: TransitAlertViewModel>(
        _ transitAlert: TA,
        isUnread: Bool = false,
        forLocale locale: Locale,
        onSelectAction: OBAListViewAction<TransitAlertDataListViewModel>? = nil)
    where TA: Hashable {
        self.transitAlert = transitAlert
        self.title = transitAlert.title(forLocale: locale) ?? ""
        self.body = transitAlert.body(forLocale: locale) ?? ""
        self.localizedURL = transitAlert.url(forLocale: locale)
        self.isUnread = isUnread
        self.onSelectAction = onSelectAction
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(title)
        hasher.combine(body)
        hasher.combine(localizedURL)
        hasher.combine(isUnread)
    }

    static func == (lhs: TransitAlertDataListViewModel, rhs: TransitAlertDataListViewModel) -> Bool {
        return lhs.id == rhs.id &&
            lhs.title == rhs.title &&
            lhs.body == rhs.body &&
            lhs.localizedURL == rhs.localizedURL &&
            lhs.isUnread == rhs.isUnread
    }
}

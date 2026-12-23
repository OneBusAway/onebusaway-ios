//
//  TransitAlertViewModel.swift
//  OBAKit
//
//  Created by Alan Chu on 1/16/21.
//

import OBAKitCore
import Foundation
import SwiftUI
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

    /// The body for SwiftUI `Text`: inline Markdown, then every plain `http` or
    /// `https` address made a link. HTML stays literal text, and a link with any
    /// other scheme is dropped. No font is set, so the text follows Dynamic Type.
    /// Links are underlined, so they don't rely on color alone.
    var attributedBody: AttributedString {
        Self.attributedBody(from: body)
    }

    static func attributedBody(from rawBody: String) -> AttributedString {
        var parsed = (try? AttributedString(
            markdown: rawBody,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        )) ?? AttributedString(rawBody)

        for run in parsed.runs where run.link.map({ !isValidAlertURL($0) }) == true {
            parsed[run.range].link = nil
        }

        addDetectedHTTPLinks(to: &parsed)

        for run in parsed.runs where run.link != nil {
            parsed[run.range].swiftUI.underlineStyle = .single
        }
        return parsed
    }

    private static func addDetectedHTTPLinks(to text: inout AttributedString) {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return
        }
        let string = String(text.characters)
        let matches = detector.matches(in: string, options: [], range: NSRange(string.startIndex..., in: string))
        for match in matches {
            guard
                let url = match.url,
                isValidAlertURL(url),
                let range = Range(match.range, in: text),
                !text[range].runs.contains(where: { $0.link != nil })
            else {
                continue
            }
            text[range].link = url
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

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
    let spokenTitle: String?
    let spokenBody: String?
    let destinationURL: URL?

    init(alert: TransitAlertViewModel, locale: Locale = .current) {
        self.spokenTitle = alert.spokenTitle(forLocale: locale)
        self.spokenBody = alert.spokenBody(forLocale: locale)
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

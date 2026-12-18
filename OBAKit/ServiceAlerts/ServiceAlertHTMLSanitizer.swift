//
//  ServiceAlertHTMLSanitizer.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore
import SwiftUI

/// A labeled section of structured metadata displayed beneath a service alert's body.
struct ServiceAlertDetailSection: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let items: [String]
}

/// Resolved, sanitized native content model for `ServiceAlertDetailView`.
struct ServiceAlertDetailContent: Equatable, Sendable {
    let title: String
    let createdAtText: String
    let body: AttributedString?
    let learnMoreURL: URL?
    let sections: [ServiceAlertDetailSection]

    init(
        title: String,
        createdAtText: String,
        body: AttributedString?,
        learnMoreURL: URL?,
        sections: [ServiceAlertDetailSection]
    ) {
        self.title = title
        self.createdAtText = createdAtText
        self.body = body
        self.learnMoreURL = learnMoreURL
        self.sections = sections
    }

    @MainActor
    init(serviceAlert: ServiceAlert, formatters: Formatters) {
        let sanitizedTitle = ServiceAlertHTMLSanitizer.sanitizeToPlainText(serviceAlert.summary?.value ?? "")
        self.title = sanitizedTitle.isEmpty ? Strings.serviceAlert : sanitizedTitle
        self.createdAtText = formatters.shortDateTimeFormatter.string(from: serviceAlert.createdAt)
        self.body = Self.sanitizedBody(from: serviceAlert.situationDescription?.value)
        self.learnMoreURL = (serviceAlert.urlString?.value).flatMap { ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: $0) }
        self.sections = Self.buildSections(for: serviceAlert, formatters: formatters)
    }

    private static func sanitizedBody(from rawDescription: String?) -> AttributedString? {
        guard let rawDescription else { return nil }
        let attributed = ServiceAlertHTMLSanitizer.sanitizeToAttributedString(rawDescription)
        let isBlank = String(attributed.characters)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        return isBlank ? nil : attributed
    }

    private struct SectionSpec {
        let id: String
        let key: String
        let defaultValue: String
        let comment: String
        let items: [String]
    }

    @MainActor
    private static func buildSections(
        for serviceAlert: ServiceAlert,
        formatters: Formatters
    ) -> [ServiceAlertDetailSection] {
        let activeWindows = serviceAlert.activeWindows
            .map(\.interval)
            .sorted()
            .compactMap { formatters.formattedDateRange($0) }

        let specs = [
            SectionSpec(
                id: "in_effect",
                key: "service_alert_controller.in_effect",
                defaultValue: "In Effect",
                comment: "As in 'this is in effect/occurring' from/to",
                items: activeWindows
            ),
            SectionSpec(
                id: "affected_agencies",
                key: "service_alert_controller.affected_agencies",
                defaultValue: "Affected Agencies",
                comment: "The transit agencies affected by this service alert.",
                items: sanitizedSortedItems(serviceAlert.affectedAgencies.map(\.name))
            ),
            SectionSpec(
                id: "affected_routes",
                key: "service_alert_controller.affected_routes",
                defaultValue: "Affected Routes",
                comment: "The routes affected by this service alert.",
                items: sanitizedSortedItems(serviceAlert.affectedRoutes.map(\.shortName))
            ),
            SectionSpec(
                id: "affected_stops",
                key: "service_alert_controller.affected_stops",
                defaultValue: "Affected Stops",
                comment: "The stops affected by this service alert.",
                items: sanitizedSortedItems(serviceAlert.affectedStops.map { Formatters.formattedTitle(stop: $0) })
            ),
            SectionSpec(
                id: "affected_trips",
                key: "service_alert_controller.affected_trips",
                defaultValue: "Affected Trips",
                comment: "The trips affected by this service alert.",
                items: sanitizedSortedItems(serviceAlert.affectedTrips.map(\.routeHeadsign))
            )
        ]

        return specs.compactMap { spec in
            guard !spec.items.isEmpty else { return nil }
            return ServiceAlertDetailSection(
                id: spec.id,
                title: OBALoc(spec.key, value: spec.defaultValue, comment: spec.comment),
                items: spec.items
            )
        }
    }

    private static func sanitizedSortedItems(_ rawItems: [String]) -> [String] {
        rawItems
            .map { ServiceAlertHTMLSanitizer.sanitizeToPlainText($0) }
            .filter { !$0.isEmpty }
            .sorted()
    }
}

/// Pure-Swift HTML sanitizer and `AttributedString` builder for untrusted
/// transit agency alert text without browser engine or `NSHTMLReader` usage.
nonisolated enum ServiceAlertHTMLSanitizer {

    /// URL schemes permitted inside service alert content.
    static let allowedLinkSchemes: Set<String> = ["http", "https", "mailto", "tel"]

    private static let droppedBlockTags: Set<String> = [
        "script", "style", "iframe", "object", "applet",
        "svg", "math", "noscript", "template", "textarea", "select", "title"
    ]

    private static let ignoredVoidTags: Set<String> = [
        "img", "embed", "input", "meta", "link", "base", "source", "track",
        "param", "area", "wbr", "frame", "frameset"
    ]

    private static let doubleBreakBlockTags: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "ul", "ol"
    ]

    private static let singleBreakBlockTags: Set<String> = [
        "div", "section", "article", "header", "footer", "tr"
    ]

    private static let headingTags: Set<String> = [
        "h1", "h2", "h3", "h4", "h5", "h6"
    ]

    private static let namedEntities: [String: String] = [
        "amp": "&",
        "lt": "<",
        "gt": ">",
        "quot": "\"",
        "apos": "'",
        "nbsp": " ",
        "ndash": "–",
        "mdash": "—",
        "lsquo": "‘",
        "rsquo": "’",
        "ldquo": "“",
        "rdquo": "”",
        "bull": "•",
        "hellip": "…",
        "copy": "©",
        "reg": "®",
        "trade": "™",
        "deg": "°",
        "times": "×",
        "divide": "÷",
        "plusmn": "±",
        "laquo": "«",
        "raquo": "»",
        "lsaquo": "‹",
        "rsaquo": "›",
        "sbquo": "‚",
        "bdquo": "„",
        "middot": "·",
        "sect": "§",
        "para": "¶",
        "euro": "€",
        "pound": "£",
        "yen": "¥",
        "cent": "¢"
    ]

    // MARK: - Public API

    /// Returns `true` when `url` uses one of the safe allowlisted schemes
    /// (`http`, `https`, `mailto`, `tel`), is not blocked as an external URL,
    /// and carries a non-empty target.
    static func isAllowedLinkURL(_ url: URL) -> Bool {
        guard !url.isBlockedExternalURL,
              let scheme = url.scheme?.lowercased(),
              allowedLinkSchemes.contains(scheme) else {
            return false
        }

        switch scheme {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return false }
            return true
        case "mailto", "tel":
            let remainder = url.absoluteString.dropFirst(scheme.count + 1)
            return !remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return false
        }
    }

    /// Parses and validates an untrusted URL string (decoding HTML entities and
    /// stripping ASCII control characters used in scheme-smuggling payloads).
    static func sanitizedLinkURL(from rawValue: String) -> URL? {
        let decoded = decodeHTMLEntities(rawValue)
        // Strip ASCII control characters (e.g. \n, \t, \r, \0) that browsers
        // ignore inside schemes like `java\nscript:`.
        let strippedScalars = decoded.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
        }
        let cleaned = String(String.UnicodeScalarView(strippedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty, let url = URL(string: cleaned), isAllowedLinkURL(url) else {
            return nil
        }
        return url
    }

    /// Strips HTML tags, dangerous blocks, and entities into plain text.
    static func sanitizeToPlainText(_ rawHTML: String) -> String {
        let attributed = parseHTML(rawHTML, linkColor: nil, detectBareLinks: false)
        return String(attributed.characters)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Sanitizes untrusted HTML/text into an `AttributedString` preserving safe
    /// formatting and `http`/`https`/`mailto`/`tel` links.
    static func sanitizeToAttributedString(_ rawHTML: String, linkColor: Color? = nil) -> AttributedString {
        parseHTML(rawHTML, linkColor: linkColor, detectBareLinks: true)
    }

    // MARK: - HTML Tokenizer

    private static func parseHTML(
        _ rawHTML: String,
        linkColor: Color?,
        detectBareLinks: Bool
    ) -> AttributedString {
        let normalized = rawHTML
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\0", with: "")

        var builder = AttributedHTMLBuilder(linkColor: linkColor)
        var droppedElement: String?
        var index = normalized.startIndex
        let endIndex = normalized.endIndex

        while index < endIndex {
            guard let ltIndex = normalized[index..<endIndex].firstIndex(of: "<") else {
                if droppedElement == nil {
                    builder.appendText(decodeHTMLEntities(String(normalized[index..<endIndex])))
                }
                break
            }

            if ltIndex > index && droppedElement == nil {
                builder.appendText(decodeHTMLEntities(String(normalized[index..<ltIndex])))
            }

            index = consumeAngleBracket(
                at: ltIndex,
                in: normalized,
                droppedElement: &droppedElement,
                builder: &builder
            )
        }

        builder.trimTrailingNewlines()
        var attributed = builder.result
        if detectBareLinks {
            applyDetectedLinks(to: &attributed, linkColor: linkColor)
        }
        return attributed
    }

    private static func consumeAngleBracket(
        at ltIndex: String.Index,
        in input: String,
        droppedElement: inout String?,
        builder: inout AttributedHTMLBuilder
    ) -> String.Index {
        if let specialEnd = consumeCommentOrCDATA(at: ltIndex, in: input, isDropped: droppedElement != nil, builder: &builder) {
            return specialEnd
        }

        let endIndex = input.endIndex
        let afterLT = input.index(after: ltIndex)
        guard afterLT < endIndex else {
            emitLiteral("<", isDropped: droppedElement != nil, builder: &builder)
            return endIndex
        }

        let firstChar = input[afterLT]
        if firstChar == "!" || firstChar == "?" {
            return consumeDeclaration(from: afterLT, in: input, isDropped: droppedElement != nil, builder: &builder)
        }

        guard firstChar == "/" || (firstChar.isASCII && firstChar.isLetter) else {
            emitLiteral("<", isDropped: droppedElement != nil, builder: &builder)
            return afterLT
        }

        switch scanTag(from: afterLT, in: input) {
        case .malformedNestedLT:
            emitLiteral("<", isDropped: droppedElement != nil, builder: &builder)
            return afterLT
        case .unclosed(let tagName, let isClosing):
            // Fail closed if an unclosed dangerous element (e.g. `<script>...`) opens.
            if !isClosing && droppedBlockTags.contains(tagName) {
                return endIndex
            }
            emitLiteral("<", isDropped: droppedElement != nil, builder: &builder)
            return afterLT
        case .parsed(let tag, let nextIndex):
            handleParsedTag(tag, droppedElement: &droppedElement, builder: &builder)
            return nextIndex
        }
    }

    private static func consumeCommentOrCDATA(
        at ltIndex: String.Index,
        in input: String,
        isDropped: Bool,
        builder: inout AttributedHTMLBuilder
    ) -> String.Index? {
        let endIndex = input.endIndex
        let remaining = input[ltIndex..<endIndex]

        if remaining.hasPrefix("<!--") {
            let searchStart = input.index(ltIndex, offsetBy: 4, limitedBy: endIndex) ?? endIndex
            return input[searchStart..<endIndex].range(of: "-->")?.upperBound ?? endIndex
        }

        if remaining.hasPrefix("<![CDATA[") {
            let contentStart = input.index(ltIndex, offsetBy: 9, limitedBy: endIndex) ?? endIndex
            let closeRange = input[contentStart..<endIndex].range(of: "]]>")
            let textEnd = closeRange?.lowerBound ?? endIndex
            if !isDropped {
                builder.appendText(String(input[contentStart..<textEnd]))
            }
            return closeRange?.upperBound ?? endIndex
        }

        return nil
    }

    private static func consumeDeclaration(
        from afterLT: String.Index,
        in input: String,
        isDropped: Bool,
        builder: inout AttributedHTMLBuilder
    ) -> String.Index {
        if let gtIndex = input[afterLT..<input.endIndex].firstIndex(of: ">") {
            return input.index(after: gtIndex)
        }
        emitLiteral("<", isDropped: isDropped, builder: &builder)
        return afterLT
    }

    private static func emitLiteral(_ text: String, isDropped: Bool, builder: inout AttributedHTMLBuilder) {
        if !isDropped {
            builder.appendText(text)
        }
    }

    private struct ParsedTag {
        let name: String
        let isClosing: Bool
        let isSelfClosing: Bool
        let rawAttributes: String
    }

    private enum TagScanResult {
        case parsed(ParsedTag, nextIndex: String.Index)
        case unclosed(tagName: String, isClosing: Bool)
        case malformedNestedLT
    }

    private static func scanTag(from afterLT: String.Index, in input: String) -> TagScanResult {
        let endIndex = input.endIndex
        var cursor = afterLT
        var quote: Character?

        while cursor < endIndex {
            let ch = input[cursor]
            if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "<" {
                return .malformedNestedLT
            } else if ch == ">" {
                let rawTag = String(input[afterLT..<cursor])
                return .parsed(parseTagHeader(rawTag), nextIndex: input.index(after: cursor))
            }
            cursor = input.index(after: cursor)
        }

        let preview = parseTagHeader(String(input[afterLT..<endIndex]))
        return .unclosed(tagName: preview.name, isClosing: preview.isClosing)
    }

    private static func parseTagHeader(_ rawTag: String) -> ParsedTag {
        var slice = rawTag[...]
        let isClosing = slice.first == "/"
        if isClosing {
            slice = slice.dropFirst()
        }

        var isSelfClosing = false
        if !isClosing, slice.last == "/" {
            isSelfClosing = true
            slice = slice.dropLast()
        }

        let nameEnd = slice.firstIndex(where: { $0.isWhitespace || $0 == "/" }) ?? slice.endIndex
        return ParsedTag(
            name: String(slice[..<nameEnd]).lowercased(),
            isClosing: isClosing,
            isSelfClosing: isSelfClosing,
            rawAttributes: String(slice[nameEnd...])
        )
    }

    private static func handleParsedTag(
        _ tag: ParsedTag,
        droppedElement: inout String?,
        builder: inout AttributedHTMLBuilder
    ) {
        if let activeDrop = droppedElement {
            if tag.isClosing && tag.name == activeDrop {
                droppedElement = nil
            }
            return
        }

        if !tag.isClosing && droppedBlockTags.contains(tag.name) {
            if !tag.isSelfClosing {
                droppedElement = tag.name
            }
            return
        }

        guard !ignoredVoidTags.contains(tag.name) else { return }
        applyTag(tag, builder: &builder)
    }

    private static func applyTag(_ tag: ParsedTag, builder: inout AttributedHTMLBuilder) {
        switch tag.name {
        case "br":
            if !tag.isClosing { builder.appendLineBreak() }
        case "hr":
            builder.requestNewlines(2)
        case "a":
            if tag.isClosing {
                builder.popLink()
            } else if !tag.isSelfClosing {
                let url = extractHrefAttribute(from: tag.rawAttributes).flatMap { sanitizedLinkURL(from: $0) }
                builder.pushLink(url)
            }
        case "b", "strong":
            builder.adjustBold(tag.isClosing ? -1 : 1)
        case "i", "em":
            builder.adjustItalic(tag.isClosing ? -1 : 1)
        case "u":
            builder.adjustUnderline(tag.isClosing ? -1 : 1)
        case "code":
            builder.adjustCode(tag.isClosing ? -1 : 1)
        case "li":
            builder.requestNewlines(1)
            if !tag.isClosing { builder.appendBullet() }
        default:
            if headingTags.contains(tag.name) {
                builder.adjustHeading(tag.isClosing ? -1 : 1)
            }
            if doubleBreakBlockTags.contains(tag.name) {
                builder.requestNewlines(2)
            } else if singleBreakBlockTags.contains(tag.name) {
                builder.requestNewlines(1)
            }
        }
    }

    // MARK: - Attribute & Entity Helpers

    private static func extractHrefAttribute(from rawAttributes: String) -> String? {
        var index = rawAttributes.startIndex
        let end = rawAttributes.endIndex

        while index < end {
            skipWhitespace(in: rawAttributes, from: &index)
            guard index < end else { break }

            let attrName = readAttributeName(in: rawAttributes, from: &index)
            skipWhitespace(in: rawAttributes, from: &index)
            guard index < end && rawAttributes[index] == "=" else { continue }
            index = rawAttributes.index(after: index)

            skipWhitespace(in: rawAttributes, from: &index)
            guard index < end else { break }

            let value = readAttributeValue(in: rawAttributes, from: &index)
            if attrName == "href" {
                return value
            }
        }

        return nil
    }

    private static func skipWhitespace(in text: String, from index: inout String.Index) {
        while index < text.endIndex && text[index].isWhitespace {
            index = text.index(after: index)
        }
    }

    private static func readAttributeName(in text: String, from index: inout String.Index) -> String {
        let start = index
        while index < text.endIndex && !text[index].isWhitespace && text[index] != "=" {
            index = text.index(after: index)
        }
        return String(text[start..<index]).lowercased()
    }

    private static func readAttributeValue(in text: String, from index: inout String.Index) -> String {
        let end = text.endIndex
        let delimiter = text[index]
        if delimiter == "\"" || delimiter == "'" {
            let valueStart = text.index(after: index)
            if let closeIdx = text[valueStart..<end].firstIndex(of: delimiter) {
                index = text.index(after: closeIdx)
                return String(text[valueStart..<closeIdx])
            }
            index = end
            return String(text[valueStart..<end])
        }

        let valueStart = index
        while index < end && !text[index].isWhitespace {
            index = text.index(after: index)
        }
        return String(text[valueStart..<index])
    }

    static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }

        var output = String()
        output.reserveCapacity(text.count)
        var index = text.startIndex
        let end = text.endIndex

        while index < end {
            guard let ampIndex = text[index..<end].firstIndex(of: "&") else {
                output.append(contentsOf: text[index..<end])
                break
            }
            output.append(contentsOf: text[index..<ampIndex])

            let entityStart = text.index(after: ampIndex)
            let searchLimit = text.index(entityStart, offsetBy: 12, limitedBy: end) ?? end
            if let semiIndex = text[entityStart..<searchLimit].firstIndex(of: ";") {
                let token = String(text[entityStart..<semiIndex])
                if !token.isEmpty,
                   !token.contains(where: { $0.isWhitespace || $0 == "&" || $0 == "<" }),
                   let decoded = decodeEntityToken(token) {
                    output.append(decoded)
                    index = text.index(after: semiIndex)
                    continue
                }
            }

            output.append("&")
            index = entityStart
        }

        return output
    }

    private static func decodeEntityToken(_ token: String) -> String? {
        if let named = namedEntities[token] ?? namedEntities[token.lowercased()] {
            return named
        }

        let codePoint: UInt32?
        if token.hasPrefix("#x") || token.hasPrefix("#X") {
            codePoint = UInt32(token.dropFirst(2), radix: 16)
        } else if token.hasPrefix("#") {
            codePoint = UInt32(token.dropFirst(1), radix: 10)
        } else {
            codePoint = nil
        }

        guard let point = codePoint,
              point > 0,
              point != 0x7F,
              point == 0x09 || point == 0x0A || point >= 0x20,
              let scalar = UnicodeScalar(point) else {
            return nil
        }

        return point == 0x00A0 ? " " : String(scalar)
    }

    // MARK: - Bare Link Detection

    private static func applyDetectedLinks(to attributed: inout AttributedString, linkColor: Color?) {
        let plainText = String(attributed.characters)
        guard !plainText.isEmpty,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return
        }

        let nsLength = (plainText as NSString).length
        let matches = detector.matches(in: plainText, options: [], range: NSRange(location: 0, length: nsLength))

        for match in matches {
            guard let url = match.url,
                  isAllowedLinkURL(url),
                  let stringRange = Range(match.range, in: plainText) else {
                continue
            }

            let lowerOffset = plainText.distance(from: plainText.startIndex, to: stringRange.lowerBound)
            let upperOffset = plainText.distance(from: plainText.startIndex, to: stringRange.upperBound)
            guard lowerOffset < upperOffset else { continue }

            let start = attributed.characters.index(attributed.startIndex, offsetBy: lowerOffset)
            let end = attributed.characters.index(attributed.startIndex, offsetBy: upperOffset)
            let attrRange = start..<end

            guard attributed[attrRange].runs.allSatisfy({ $0.link == nil }) else {
                continue
            }

            attributed[attrRange].link = url
            attributed[attrRange].swiftUI.underlineStyle = .single
            if let linkColor {
                attributed[attrRange].swiftUI.foregroundColor = linkColor
            }
        }
    }
}

// MARK: - AttributedHTMLBuilder

private nonisolated struct AttributedHTMLBuilder {
    private(set) var result = AttributedString()
    private let linkColor: Color?

    private var pendingNewlines = 0
    private var hasEmittedContent = false
    private var boldDepth = 0
    private var italicDepth = 0
    private var underlineDepth = 0
    private var codeDepth = 0
    private var headingDepth = 0
    private var linkStack: [URL?] = []

    init(linkColor: Color?) {
        self.linkColor = linkColor
    }

    mutating func adjustBold(_ delta: Int) { boldDepth = max(0, boldDepth + delta) }
    mutating func adjustItalic(_ delta: Int) { italicDepth = max(0, italicDepth + delta) }
    mutating func adjustUnderline(_ delta: Int) { underlineDepth = max(0, underlineDepth + delta) }
    mutating func adjustCode(_ delta: Int) { codeDepth = max(0, codeDepth + delta) }
    mutating func adjustHeading(_ delta: Int) { headingDepth = max(0, headingDepth + delta) }

    mutating func pushLink(_ url: URL?) { linkStack.append(url) }
    mutating func popLink() {
        if !linkStack.isEmpty {
            linkStack.removeLast()
        }
    }

    mutating func requestNewlines(_ count: Int) {
        guard hasEmittedContent else { return }
        pendingNewlines = max(pendingNewlines, count)
    }

    mutating func appendLineBreak() {
        guard hasEmittedContent else { return }
        pendingNewlines = min(2, pendingNewlines + 1)
    }

    mutating func appendBullet() {
        flushPendingNewlines()
        var bullet = AttributedString("• ")
        if let activeLink = linkStack.last ?? nil {
            bullet.link = activeLink
            bullet.swiftUI.underlineStyle = .single
            if let linkColor {
                bullet.swiftUI.foregroundColor = linkColor
            }
        }
        result.append(bullet)
        hasEmittedContent = true
    }

    mutating func appendText(_ text: String) {
        guard let content = prepareText(text) else { return }
        let segment = makeStyledSegment(content)
        result.append(segment)
        hasEmittedContent = true
    }

    mutating func trimTrailingNewlines() {
        while let last = result.characters.last, last == "\n" {
            let beforeEnd = result.characters.index(before: result.endIndex)
            result.removeSubrange(beforeEnd..<result.endIndex)
        }
    }

    private mutating func prepareText(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }
        var content = text

        if pendingNewlines > 0 {
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            while content.first == "\n" {
                content.removeFirst()
            }
            flushPendingNewlines()
        } else if !hasEmittedContent {
            while content.first == "\n" {
                content.removeFirst()
            }
            guard !content.isEmpty else { return nil }
        }

        return content
    }

    private func makeStyledSegment(_ content: String) -> AttributedString {
        var segment = AttributedString(content)
        var intent: InlinePresentationIntent = []
        if boldDepth > 0 || headingDepth > 0 { intent.insert(.stronglyEmphasized) }
        if italicDepth > 0 { intent.insert(.emphasized) }
        if codeDepth > 0 { intent.insert(.code) }
        if !intent.isEmpty { segment.inlinePresentationIntent = intent }

        if underlineDepth > 0 {
            segment.swiftUI.underlineStyle = .single
        }

        if let activeLink = linkStack.last ?? nil {
            segment.link = activeLink
            segment.swiftUI.underlineStyle = .single
            if let linkColor {
                segment.swiftUI.foregroundColor = linkColor
            }
        }

        return segment
    }

    private mutating func flushPendingNewlines() {
        guard pendingNewlines > 0 else { return }
        result.append(AttributedString(String(repeating: "\n", count: pendingNewlines)))
        pendingNewlines = 0
    }
}

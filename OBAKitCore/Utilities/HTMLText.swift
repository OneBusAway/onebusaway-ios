//
//  HTMLText.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Turns the HTML some agencies put in their service alerts into plain text.
///
/// Nothing is rendered as HTML: tags are dropped, and only what they mean for
/// plain text is kept, such as a line break or the address of a link. Text
/// without a tag or an entity comes back unchanged.
enum HTMLText {
    /// `raw` as plain text that keeps its lines, or `nil` if only markup was in it.
    static func plainText(from raw: String) -> String? {
        nonEmpty(decodingEntities(in: strippingTags(from: raw)))
    }

    /// `raw` as plain text for a title, or `nil` if only markup was in it. A line
    /// break that a tag makes becomes a space.
    static func singleLine(from raw: String) -> String? {
        let stripped = strippingTags(from: raw)
        guard stripped != raw else {
            return nonEmpty(decodingEntities(in: raw))
        }
        let words = decodingEntities(in: stripped).components(separatedBy: .whitespacesAndNewlines)
        return nonEmpty(words.filter { !$0.isEmpty }.joined(separator: " "))
    }

    private static func nonEmpty(_ text: String) -> String? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    // MARK: - Tags

    // The patterns stop at the next tag, and start only at the beginning of a run
    // of spaces, so the time they take on broken HTML grows with its length and
    // not with the square of it.

    private static let attributes = "(?:\\s(?:\"[^\"]*\"|'[^']*'|[^\"'<>])*)?"

    /// A link to a web page, up to its label.
    private static let webLink = "(?s)<a\\s[^<>]*?href=([\"'])(https?://[^\"'<>]+)\\1[^<>]*>"

    /// What each kind of tag becomes, in the order the replacements are made.
    private static let tagReplacements: [(pattern: String, replacement: String)] = [
        // Never meant to be read.
        ("(?s)<!--(?:(?!<!--).)*?-->|<!\\[CDATA\\[|\\]\\]>|<!DOCTYPE[^<>]*>", ""),
        ("(?s)<(script|style)\(attributes)>(?:(?!<\\1).)*?</\\1\\s*>", ""),
        // A link keeps its address, once if the address is also its label.
        ("\(webLink)\\s*\\2\\s*</a\\s*>", "$2"),
        ("\(webLink)((?:(?!<a\\s).)*?)</a\\s*>", "$3 ($2)"),
        // A feed that writes "<br />" often starts a new line after it too.
        ("<br\(attributes)/?>[ \\t]*(?:\\r\\n|\\n|\\r)?", "\n"),
        ("(?<!\\s)\\s*<li\(attributes)>\\s*", "\n• "),
        // One new line for "</div><div>", which are next to each other.
        ("</?(?:div|tr|hr)\(attributes)/?>(?:\\s*</?(?:div|tr|hr)\(attributes)/?>)*", "\n"),
        ("</?(?:p|h[1-6]|ul|ol|table|blockquote)\(attributes)>", "\n\n"),
        ("</t[dh]\\s*>", " "),
        // Every other tag styles the words it is around. A "<" without a letter
        // after it, as in "walk <5 min", isn't a tag.
        ("</?[A-Za-z][A-Za-z0-9:-]*\(attributes)/?>", "")
    ]

    private static func strippingTags(from raw: String) -> String {
        guard raw.contains("<") else { return raw }

        let stripped = tagReplacements.reduce(raw) { text, tag in
            text.replacingOccurrences(of: tag.pattern, with: tag.replacement, options: [.regularExpression, .caseInsensitive])
        }
        guard stripped != raw else { return raw }

        return stripped
            .replacingOccurrences(of: "(?<![ \\t])[ \\t]*(?:\\r\\n|\\n|\\r)[ \\t]*", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Entities

    static func decodingEntities(in text: String) -> String {
        guard text.contains("&") else { return text }

        let namedEntities: [Substring: String] = [
            "amp": "&",
            "lt": "<",
            "gt": ">",
            "quot": "\"",
            "apos": "'",
            "nbsp": " ",
            "ndash": "–",
            "mdash": "—",
            "hellip": "…",
            "bull": "•",
            "lsquo": "‘",
            "rsquo": "’",
            "ldquo": "“",
            "rdquo": "”"
        ]

        var result = ""
        result.reserveCapacity(text.count)
        var cursor = text.startIndex

        while let ampIndex = text[cursor...].firstIndex(of: "&") {
            result.append(contentsOf: text[cursor..<ampIndex])

            let searchStart = text.index(after: ampIndex)
            let searchEnd = text.index(ampIndex, offsetBy: 12, limitedBy: text.endIndex) ?? text.endIndex
            if let semiIndex = text[searchStart..<searchEnd].firstIndex(of: ";") {
                let entity = text[searchStart..<semiIndex]
                if let replacement = namedEntities[entity] {
                    result.append(replacement)
                    cursor = text.index(after: semiIndex)
                    continue
                }
                if entity.hasPrefix("#") {
                    let digits = entity.dropFirst()
                    let scalarValue: UInt32? = if digits.hasPrefix("x") || digits.hasPrefix("X") {
                        UInt32(digits.dropFirst(), radix: 16)
                    } else {
                        UInt32(digits, radix: 10)
                    }
                    if let scalarValue, scalarValue > 0, let scalar = UnicodeScalar(scalarValue) {
                        result.append(Character(scalar))
                        cursor = text.index(after: semiIndex)
                        continue
                    }
                }
            }

            result.append("&")
            cursor = searchStart
        }

        result.append(contentsOf: text[cursor...])
        return result
    }
}

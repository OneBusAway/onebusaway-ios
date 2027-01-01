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

    /// One step through a tag: a whole quoted value, or else one character. Text
    /// inside a value, as in `title="not href=https://…"`, is then never read as an
    /// attribute.
    private static let attributeStep: String = {
        let quoted = "\\s*(?:\"[^\"<>]*\"|'[^'<>]*')"
        return "(?:[^<>=]|=\(quoted)|=(?!\(quoted)))"
    }()

    /// A link to a web page, up to its label. Without quotes, the address ends at a
    /// space or at the end of the tag. The first address is the only one tried, so
    /// that a tag with many of them is read once.
    private static let webLink = "(?s)(?><a(?=\\s[^<>]*>)\(attributeStep)*?\\shref\\s*=\\s*([\"']?)"
        + "(https?://[^\\s\"'<>][^\"'<>]*?)\\1(?:(?<=[\"'])|(?=[\\s>]))[^<>]*>)"

    /// What each kind of tag becomes, in the order the replacements are made.
    private static let tagReplacements: [(pattern: String, replacement: String)] = [
        // Never meant to be read.
        ("(?s)<!--(?:(?!<!--).)*?-->|<!\\[CDATA\\[|\\]\\]>|<!DOCTYPE[^<>]*>", ""),
        ("(?s)<(script|style)\(attributes)>(?:(?!<\\1[\\s>]).)*?</\\1\\s*>", ""),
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

    /// The names of the characters U+00A1 to U+00FF, in order: the accented letters
    /// and the punctuation of Spanish, French and other Western European languages.
    private static let latin1Names = """
        iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr \
        deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest \
        Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml \
        ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig \
        agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml \
        eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
        """

    private static let namedEntities: [Substring: String] = {
        var entities: [Substring: String] = [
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
        for (name, codePoint) in zip(latin1Names.split(separator: " "), UInt8(0xA1)...UInt8.max) {
            entities[name] = String(UnicodeScalar(codePoint))
        }
        return entities
    }()

    static func decodingEntities(in text: String) -> String {
        guard text.contains("&") else { return text }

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

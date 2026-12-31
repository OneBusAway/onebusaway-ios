//
//  HTMLTextTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// Tests for `HTMLText`, which turns the HTML in agencies' alerts into plain text.
@Suite(.serialized)
struct HTMLTextTests {

    @Test(arguments: [
        ("Line one<br />Line two", "Line one\nLine two"),
        ("Line one<br>\r\nLine two", "Line one\nLine two"),
        ("Line one<BR>Line two", "Line one\nLine two"),
        ("Late:<br /><br />Trip 1 <br /><br />Trip 2", "Late:\n\nTrip 1\n\nTrip 2"),
        ("<p>First.</p>\n<p>Second.</p>", "First.\n\nSecond."),
        ("<div>One</div><div>Two</div>", "One\nTwo"),
        ("<h2>Closed</h2><ul>\n  <li>Pine St</li>\n  <li>5th Ave</li>\n</ul>", "Closed\n\n• Pine St\n• 5th Ave"),
        ("<table><tr><td>Route</td><td>5</td></tr><tr><td>Route</td><td>6</td></tr></table>", "Route 5\nRoute 6")
    ])
    func `Tags that break a line start a new one`(html: String, expected: String) {
        #expect(HTMLText.plainText(from: html) == expected)
    }

    @Test func `Tags that style words leave only the words`() {
        #expect(HTMLText.plainText(from: "Use <b>Bay 3</b>, <span class=\"a>b\">not</span> Bay <em>4</em>.") == "Use Bay 3, not Bay 4.")
    }

    @Test(arguments: [
        ("See <a class=\"x\" href=\"https://example.com/a?b=1&amp;c=2\" target='_blank'>the <b>notice</b></a>.", "See the notice (https://example.com/a?b=1&c=2)."),
        ("See <a href='https://example.com/a'>https://example.com/a</a>.", "See https://example.com/a."),
        ("See <a target=_blank href = https://example.com/a>the notice</a>.", "See the notice (https://example.com/a)."),
        ("See <a href=https://example.com/a target=_blank>the notice</a>.", "See the notice (https://example.com/a)."),
        ("See <a href=\"https://example.com/my map.pdf\"class=\"x\">the map</a>.", "See the map (https://example.com/my map.pdf)."),
        ("See <a data-href=\"https://example.com/old\" href=\"https://example.com/a\">the notice</a>.", "See the notice (https://example.com/a)."),
        ("See <a href=\"https://example.com/a\" title=\"not href=https://example.com/b\">the notice</a>.", "See the notice (https://example.com/a)."),
        ("See <a title=\"not href=https://example.com/b\" href=\"https://example.com/a\">the notice</a>.", "See the notice (https://example.com/a)."),
        ("See <a title = 'not href=\"https://example.com/b\"' href=https://example.com/a>the notice</a>.", "See the notice (https://example.com/a)."),
        ("See <a title=don't href=\"https://example.com/a\">the notice</a>.", "See the notice (https://example.com/a)."),
        ("Call <a href=\"tel:5551234\">555-1234</a>", "Call 555-1234"),
        ("Tap <a href=\"javascript:alert(1)\">here</a>", "Tap here")
    ])
    func `Only a web link keeps its address, and only once`(html: String, expected: String) {
        #expect(HTMLText.plainText(from: html) == expected)
    }

    @Test func `A link with thousands of addresses keeps the first, without a long wait`() {
        let addresses = (1...4_000).map { "href=\"https://example.com/\($0)\"" }.joined(separator: " ")
        let duration = ContinuousClock().measure {
            #expect(HTMLText.plainText(from: "<a \(addresses)>notice</a>") == "notice (https://example.com/1)")
            #expect(HTMLText.plainText(from: "<a \(addresses)>notice") == "notice")
            #expect(HTMLText.plainText(from: "<a \(addresses)") == "<a \(addresses)")
        }
        #expect(duration < .seconds(5))
    }

    @Test func `Scripts, styles and comments are dropped with what is in them`() {
        let html = "<style>p { color: red }</style><!-- draft --><script>steal(\"<scripture\", document.cookie)</script>Detour<img src=x onerror=\"f('>')\">"
        #expect(HTMLText.plainText(from: html) == "Detour")
    }

    @Test func `Entities are decoded after the tags are gone`() {
        #expect(HTMLText.plainText(from: "5th &amp; Pine&nbsp;&#8212; walk &lt;b&gt;") == "5th & Pine — walk <b>")
        #expect(HTMLText.singleLine(from: "5th &amp; Pine") == "5th & Pine")
    }

    @Test func `Accented letters and Spanish punctuation are decoded by name`() {
        let html = "&iexcl;Atenci&oacute;n! &iquest;Ma&ntilde;ana? &Aacute;rea de la Estaci&oacute;n, 5&ordf; Av."
        #expect(HTMLText.plainText(from: html) == "¡Atención! ¿Mañana? Área de la Estación, 5ª Av.")
        #expect(HTMLText.singleLine(from: "Cr&egrave;me br&ucirc;l&eacute;e, stra&szlig;e, &yuml;") == "Crème brûlée, straße, ÿ")
    }

    @Test func `A name that isn't an entity is left as it was`() {
        #expect(HTMLText.plainText(from: "&EACUTE; &foo; R&D; 5th & Pine; ok") == "&EACUTE; &foo; R&D; 5th & Pine; ok")
    }

    @Test(arguments: [
        "Walk <5 min to 5th & Pine, buses every >10 min",
        "Two  spaces, <5 min and\r\n\r\n\r\n\r\nblank lines ",
        "See <https://example.com>"
    ])
    func `Text without HTML is left exactly as it was`(text: String) {
        #expect(HTMLText.plainText(from: text) == text)
        #expect(HTMLText.singleLine(from: text) == text)
    }

    @Test func `A title stays on one line`() {
        #expect(HTMLText.singleLine(from: "<p>Route 929<br/>Reduced service</p>") == "Route 929 Reduced service")
    }

    @Test(arguments: ["<br />", "<p>&nbsp;</p>", "<!-- -->", ""])
    func `Markup without text is nil`(html: String) {
        #expect(HTMLText.plainText(from: html) == nil)
        #expect(HTMLText.singleLine(from: html) == nil)
    }
}

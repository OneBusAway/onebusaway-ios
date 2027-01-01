//
//  ReadableElement.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// One element of a stored list, or `nil` when it can't be read. Decoding a list
/// of these keeps one bad element from losing the others.
struct ReadableElement<Element: Decodable>: Decodable {
    let element: Element?

    init(from decoder: Decoder) throws {
        do {
            element = try Element(from: decoder)
        } catch {
            Logger.error("Skipping a stored \(Element.self) that can't be read: \(error)")
            element = nil
        }
    }
}

//
//  SafariSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import SafariServices

/// In-app browser for SwiftUI sheets, matching the UIKit path's
/// `SFSafariViewController` presentation.
struct SafariSheetView: UIViewControllerRepresentable {
    let url: URL

    /// A plain controller for anything but a web link, which `SFSafariViewController`
    /// would trap on. `MapItemViewModel.openURL` only opens a web link here; see
    /// `makeUIViewController` for any other.
    static func makeViewController(for url: URL) -> UIViewController {
        guard url.isHTTPOrHTTPS else { return UIViewController() }
        return SFSafariViewController(url: url)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        if !url.isHTTPOrHTTPS {
            // The plain controller would show as a blank sheet, so close it. On the
            // next main-actor turn: not from inside `makeUIViewController`.
            Logger.error("SafariSheetView was given a link that isn't a web link: \(url.scheme ?? "none")")
            let dismiss = context.environment.dismiss
            Task { @MainActor in dismiss() }
        }
        return Self.makeViewController(for: url)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) { }
}

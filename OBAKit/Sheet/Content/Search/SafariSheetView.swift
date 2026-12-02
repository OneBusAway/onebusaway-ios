//
//  SafariSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import SafariServices

/// In-app browser for SwiftUI sheets, matching the UIKit path's
/// `SFSafariViewController` presentation.
struct SafariSheetView: UIViewControllerRepresentable {
    let url: URL

    static func makeViewController(for url: URL) -> UIViewController {
        guard url.isHTTPOrHTTPS else { return UIViewController() }
        return SFSafariViewController(url: url)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        Self.makeViewController(for: url)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) { }
}

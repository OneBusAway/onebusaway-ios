//
//  CreditsViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import WebKit
import OBAKitCore

/// One third-party dependency credit entry.
struct CreditEntry: Identifiable, Hashable {
    let title: String
    let licenseText: String

    var id: String { title }

    static func loadEntries(application: Application) -> [CreditEntry] {
        let creditsPath = Bundle.module.path(forResource: "OBAKit_Credits", ofType: "plist")!
        let dict = (try? Dictionary<String, Any>(plistPath: creditsPath)) ?? [:] // swiftlint:disable:this syntactic_sugar
        let merged = dict.merging(application.credits) { _, new in new }
        return merged.keys.localizedStandardSorted().compactMap { key in
            guard let text = merged[key] as? String else { return nil }
            return CreditEntry(title: key, licenseText: text)
        }
    }
}

/// The classic layout's list of third party credits.
///
/// The list is `MoreCreditsView`, the screen the map panel's More sheet shows.
/// This controller pushes a tapped library's license.
final class CreditsViewController: UIHostingController<MoreCreditsView>, AppContext {
    let application: Application

    init(application: Application) {
        self.application = application
        weak var weakSelf: CreditsViewController?
        super.init(rootView: MoreCreditsView(application: application, onSelect: { entry in
            weakSelf?.navigateTo(entry: entry)
        }))
        weakSelf = self

        title = OBALoc("credits_controller.title", value: "Credits", comment: "Title of the Credits controller")
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // The grouped colour, so the list's cards keep their edges.
        view.backgroundColor = .systemGroupedBackground
    }

    // MARK: - Actions

    private func navigateTo(entry: CreditEntry) {
        let viewer = CreditViewerController(title: entry.title, licenseText: entry.licenseText)
        application.viewRouter.navigate(to: viewer, from: self)
    }
}

class CreditViewerController: UIViewController {
    private let licenseText: String
    private let webView = DocumentWebView()

    init(title: String, licenseText: String) {
        self.licenseText = licenseText
        super.init(nibName: nil, bundle: nil)

        self.title = title

        navigationItem.largeTitleDisplayMode = .never
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        webView.frame = view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.isOpaque = false
        webView.backgroundColor = ThemeColors.shared.systemBackground
        view.addSubview(webView)

        // License text is plain text: escape it so `<name@example.com>` is not swallowed as a tag.
        let escaped = licenseText
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "<br>")
        let mungedCredits = "<code>\(escaped)</code>"
        webView.setPageContent(mungedCredits)
    }

    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

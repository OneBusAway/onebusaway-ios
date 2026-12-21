//
//  AddBookmarkViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

protocol BookmarkEditorDelegate: NSObjectProtocol {
    func bookmarkEditorCancelled(_ viewController: UIViewController)
    func bookmarkEditor(_ viewController: UIViewController, editedBookmark bookmark: Bookmark, isNewBookmark: Bool)
}

/// The entry-point view controller for creating a new bookmark: the whole
/// stop, or one of the trips at it.
///
/// The list is `AddBookmarkView`, fed by `AddBookmarkModel`. Cancel stays a
/// UIKit bar button, and a pick pushes `EditBookmarkViewController`.
///
/// - Note: This controller expects to be presented modally.
@MainActor
class AddBookmarkViewController: UIHostingController<AddBookmarkView>, AppContext {
    let application: Application
    let model: AddBookmarkModel
    private weak var delegate: BookmarkEditorDelegate?

    /// This is the default initializer for `AddBookmarkViewController`.
    /// - Parameter application: The application object
    /// - Parameter stop: The `Stop` object for which a bookmark will be added.
    /// - Parameter preloadedArrivals: Arrivals already fetched by a parent screen (e.g. `StopViewModel`).
    ///   When provided, the network call is skipped.
    /// - Parameter delegate: The `BookmarkEditorDelegate` receives callbacks when this controller (and its children) are dismissed.
    ///
    /// Initialize the view controller, wrap it with a navigation controller, and then modally present it to use.
    public init(application: Application, stop: Stop, preloadedArrivals: [ArrivalDeparture]? = nil, delegate: BookmarkEditorDelegate?) {
        let model = AddBookmarkModel(application: application, stop: stop, preloadedArrivals: preloadedArrivals)
        self.application = application
        self.model = model
        self.delegate = delegate

        super.init(rootView: AddBookmarkView(model: model))

        // Weak: the model outlives a pick in the hosted view, and a strong
        // capture would keep this controller alive through its own rows (#2160).
        model.onSelectStop = { [weak self] in
            self?.showStopBookmarkEditor()
        }
        model.onSelectTrip = { [weak self] arrivalDeparture in
            self?.showTripBookmarkEditor(arrivalDeparture)
        }

        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))

        title = Strings.addBookmark
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - UIViewController

    override func viewDidLoad() {
        super.viewDidLoad()
        model.load()
    }

    // MARK: - Navigation

    private func showStopBookmarkEditor() {
        let editStopController = EditBookmarkViewController(application: application, stop: model.stop, bookmark: nil, delegate: delegate)
        navigationController?.pushViewController(editStopController, animated: true)
    }

    private func showTripBookmarkEditor(_ arrivalDeparture: ArrivalDeparture) {
        let editController = EditBookmarkViewController(application: application, arrivalDeparture: arrivalDeparture, bookmark: nil, delegate: delegate)
        navigationController?.pushViewController(editController, animated: true)
    }

    // MARK: - Actions

    @objc func cancel() {
        delegate?.bookmarkEditorCancelled(self)
    }
}

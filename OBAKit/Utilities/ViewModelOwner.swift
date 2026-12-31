//
//  ViewModelOwner.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine

/// Keeps an `@Observable` view model for as long as its view lasts. Held in a
/// `@StateObject`, this and the model in it are built once, when the view is
/// first drawn. A `@State` set in the view's `init` builds another model each
/// time the view is initialized, only to drop it, and draws the view again.
final class ViewModelOwner<ViewModel: AnyObject>: ObservableObject {
    let viewModel: ViewModel

    init(_ viewModel: ViewModel) {
        self.viewModel = viewModel
    }
}

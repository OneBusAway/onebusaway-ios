//
//  SettingsSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Native SwiftUI destination for `AppSheetRoute.settings`.
///
/// Hosts `SettingsView` in a `NavigationStack` with a Done toolbar button,
/// native share sheet support, error alert handling, and coordinated dismissal
/// when switching to the classic tab bar layout.
struct SettingsSheetView: View {
    let application: Application
    var onClose: () -> Void

    @State private var viewModel: SettingsViewModel
    @State private var presenter: SettingsSheetPresenter

    init(application: Application, onClose: @escaping () -> Void = {}) {
        self.application = application
        self.onClose = onClose

        let vm = SettingsViewModel(application: application)
        let sheetPresenter = SettingsSheetPresenter()

        vm.showErrorToast = { [weak application] message in
            application?.showNotice(message)
        }
        vm.share = { [weak sheetPresenter] result in
            if case .failure(let error) = result {
                sheetPresenter?.shareError = error
            }
        }
        vm.dismissSettings = { [weak sheetPresenter] completion in
            guard let sheetPresenter else {
                onClose()
                completion()
                return
            }
            sheetPresenter.dismissSettings(onClose: onClose, completion: completion)
        }

        _viewModel = State(initialValue: vm)
        _presenter = State(initialValue: sheetPresenter)
    }

    var body: some View {
        NavigationStack {
            SettingsView(viewModel: viewModel, usesNativeShareLink: true)
                .navigationTitle(Text(Strings.settings))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        SheetDismissButton(.done) {
                            onClose()
                        }
                    }
                }
        }
        .errorAlert(error: $presenter.shareError)
        .onAppear {
            presenter.isOnScreen = true
        }
        .onDisappear {
            presenter.drainCompletions()
        }
    }

    /// Exposes the underlying `SettingsViewModel` for tests verifying sheet dismissal wiring.
    var settingsViewModel: SettingsViewModel { viewModel }

    /// Exposes whether `.onAppear` has installed the presenter on screen for dismissal tests.
    var isOnScreenForTesting: Bool { presenter.isOnScreen }
}

/// Tracks on-screen state and pending `dismissSettings` completions so
/// `reloadRootUserInterface()` waits until Settings leaves the screen.
@MainActor
@Observable
private final class SettingsSheetPresenter {
    var shareError: Error?
    @ObservationIgnored var isOnScreen = false
    @ObservationIgnored private var pendingCompletions: [() -> Void] = []

    func dismissSettings(onClose: () -> Void, completion: @escaping () -> Void) {
        guard isOnScreen else {
            onClose()
            completion()
            return
        }

        let isAlreadyClosing = !pendingCompletions.isEmpty
        pendingCompletions.append(completion)
        guard !isAlreadyClosing else { return }
        onClose()
    }

    func drainCompletions() {
        isOnScreen = false
        let completions = pendingCompletions
        pendingCompletions.removeAll()
        completions.forEach { $0() }
    }
}

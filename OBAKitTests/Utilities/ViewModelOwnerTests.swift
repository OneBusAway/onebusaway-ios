//
//  ViewModelOwnerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import Testing
import UIKit
@testable import OBAKit

@Suite(.serialized)
@MainActor
final class ViewModelOwnerTests {

    private final class Model {}

    private final class Log {
        var models: [Model] = []
        var drawn: [Int] = []
    }

    /// Holds its model as the sheets' list screens do.
    private struct Screen: View {
        let round: Int
        let log: Log
        @StateObject private var viewModelOwner: ViewModelOwner<Model>

        init(round: Int, log: Log, viewModel: @autoclosure @escaping () -> Model) {
            self.round = round
            self.log = log
            _viewModelOwner = StateObject(wrappedValue: ViewModelOwner(viewModel()))
        }

        var body: some View {
            let _ = log.drawn.append(round)
            Text(verbatim: "\(ObjectIdentifier(viewModelOwner.viewModel))")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `A view made again keeps the model it built first`() async throws {
        let log = Log()
        func screen(_ round: Int) -> Screen {
            func build() -> Model {
                let model = Model()
                log.models.append(model)
                return model
            }
            return Screen(round: round, log: log, viewModel: build())
        }
        let host = UIHostingController(rootView: screen(0))
        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        for round in 0..<4 {
            host.rootView = screen(round)
            await poll(until: {
                host.view.setNeedsLayout()
                window.layoutIfNeeded()
                return log.drawn.last == round
            }, "The view was never drawn for round \(round)")
        }

        #expect(log.models.count == 1)
    }
}

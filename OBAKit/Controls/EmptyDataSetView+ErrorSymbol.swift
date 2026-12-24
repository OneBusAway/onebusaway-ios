//
//  EmptyDataSetView+ErrorSymbol.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore

extension EmptyDataSetView {
    /// The SF Symbol name for an empty state that shows `error`, or `nil` when
    /// there isn't a relevant one.
    nonisolated static func symbolName(for error: Error) -> String? {
        guard let apiError = error as? APIError else { return nil }

        let symbolName: String
        switch apiError {
        case .networkFailure, .cellularDataRestricted:
            symbolName = "wifi.slash"
        case .captivePortal:
            symbolName = "wifi.exclamationmark"
        case .noResponseBody, .requestFailure, .invalidContentType:
            symbolName = "bolt.horizontal.circle"
        case .requestNotFound:
            symbolName = "questionmark.square.dashed"
        case .serverError, .serverUnavailable, .rateLimited:
            symbolName = "server.rack"
        case .invalidResponseData:
            symbolName = "exclamationmark.triangle"
        case .surveyServiceNotConfigured:
            symbolName = "doc.text.magnifyingglass"
        case .noRegionSelected:
            symbolName = "location.slash"
        case .tlsError:
            symbolName = "lock.shield"
        }
        return symbolName
    }
}

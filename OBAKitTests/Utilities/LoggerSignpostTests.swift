//
//  LoggerSignpostTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct LoggerSignpostTests {

    @Test func `Synchronous signpost measure returns value and propagates errors`() {
        let result = Logger.Signpost.measure("SyncUnitTest") { 42 }
        #expect(result == 42)

        struct SampleError: Error {}
        #expect(throws: SampleError.self) {
            try Logger.Signpost.measure("SyncErrorTest") {
                throw SampleError()
            }
        }
    }

    @Test func `Asynchronous signpost measureAsync completes and supports early cancellation`() async throws {
        let value = await Logger.Signpost.measureAsync("AsyncUnitTest") {
            "ok"
        }
        #expect(value == "ok")

        let task = Task {
            try await Logger.Signpost.measureAsync("AsyncCancelledTest") {
                try Task.checkCancellation()
                return true
            }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test func `Logger redacts credentials and query strings in public logs`() {
        let raw = "Failed https://user:secret@api.example.org/stops?key=abc&lat=47.6&lon=-122.3"
        let redacted = Logger.redactingSensitiveURLParts(in: raw)
        #expect(!redacted.contains("secret"))
        #expect(!redacted.contains("key=abc"))
        #expect(redacted.contains("https://api.example.org/stops"))
    }
}

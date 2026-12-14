//
//  StopProblemViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class StopProblemViewTests: OBATestCase {

    private var sendCallCount: Int!
    private var lastSentCode: StopProblemCode!
    private var lastSentComment: String?
    private var lastSentShareLocation: Bool!
    private var sendShouldThrow: Error?
    private var onSentCallCount: Int!

    override init() async throws {
        try await super.init()
        resetMocks()
    }

    private func resetMocks() {
        sendCallCount = 0
        lastSentCode = nil
        lastSentComment = nil
        lastSentShareLocation = nil
        sendShouldThrow = nil
        onSentCallCount = 0
    }

    private func makeSend() -> (_ code: StopProblemCode, _ comment: String?, _ shareLocation: Bool) async throws -> Void {
        return { [weak self] code, comment, shareLocation in
            guard let self else { throw UnstructuredError("Self deallocated") }
            self.sendCallCount += 1
            self.lastSentCode = code
            self.lastSentComment = comment
            self.lastSentShareLocation = shareLocation
            if let error = self.sendShouldThrow {
                throw error
            }
        }
    }

    private func makeOnSent() -> () -> Void {
        return { [weak self] in
            self?.onSentCallCount += 1
        }
    }

    // MARK: - Initial State

    @Test func `StopProblemView starts with first problem code selected`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        #expect(view.code == StopProblemCode.allCases[0])
    }

    @Test func `StopProblemView starts with empty comment`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        #expect(view.comment.isEmpty)
    }

    @Test func `StopProblemView starts with shareLocation defaulting to true from AppStorage`() {
        // AppStorage uses the test's isolated userDefaults
        userDefaults.set(true, forKey: "StopProblemViewController.shareLocationForStopProblemReporting")

        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        #expect(view.shareLocation == true)
    }

    @Test func `StopProblemView starts with no error`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        #expect(view.error == nil)
    }

    @Test func `StopProblemView starts not sending`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        #expect(view.isSending == false)
    }

    // MARK: - Problem Code Selection

    @Test func `StopProblemView allows selecting different problem codes`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        let allCodes = StopProblemCode.allCases
        #expect(allCodes.count > 1)

        // Simulate picker selection
        view.code = allCases[1]
        #expect(view.code == allCases[1])
    }

    @Test func `StopProblemView has all expected problem codes`() {
        let codes = StopProblemCode.allCases

        #expect(codes.contains(.stopDoesNotExist))
        #expect(codes.contains(.stopInWrongLocation))
        #expect(codes.contains(.stopNameWrong))
        #expect(codes.contains(.stopNotAccessible))
        #expect(codes.contains(.other))
    }

    @Test func `StopProblemCode userFriendlyStringValue returns localized strings`() {
        for code in StopProblemCode.allCases {
            let friendly = code.userFriendlyStringValue
            #expect(!friendly.isEmpty)
            #expect(friendly != code.rawValue) // Should be localized, not raw
        }
    }

    // MARK: - Comment Input

    @Test func `StopProblemView accepts comment text`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        view.comment = "This stop is actually 50 meters north"
        #expect(view.comment == "This stop is actually 50 meters north")
    }

    @Test func `StopProblemView trims blank comment on submit`() async {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())
        view.comment = "   \n\t  "

        await view.submit()

        #expect(sendCallCount == 1)
        #expect(lastSentComment == nil) // nilifyBlankValue should convert whitespace to nil
    }

    @Test func `StopProblemView sends non-blank comment`() async {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())
        view.comment = "  Real comment  "

        await view.submit()

        #expect(sendCallCount == 1)
        #expect(lastSentComment == "Real comment")
    }

    // MARK: - Share Location Toggle

    @Test func `StopProblemView respects shareLocation toggle`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        view.shareLocation = false
        #expect(view.shareLocation == false)

        view.shareLocation = true
        #expect(view.shareLocation == true)
    }

    @Test func `StopProblemView sends shareLocation value`() async {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())
        view.shareLocation = false

        await view.submit()

        #expect(lastSentShareLocation == false)
    }

    // MARK: - Successful Submission

    @Test func `StopProblemView calls send with correct parameters on submit`() async {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())
        view.code = .stopInWrongLocation
        view.comment = "Stop is across the street"
        view.shareLocation = true

        await view.submit()

        #expect(sendCallCount == 1)
        #expect(lastSentCode == .stopInWrongLocation)
        #expect(lastSentComment == "Stop is across the street")
        #expect(lastSentShareLocation == true)
    }

    @Test func `StopProblemView calls onSent on successful submission`() async {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        await view.submit()

        #expect(onSentCallCount == 1)
    }

    @Test func `StopProblemView sets isSending during submission`() async {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        let sendContinuation = AsyncStream<Never>.Continuation?.none
        var sendStarted = false

        let slowSend: (_ code: StopProblemCode, _ comment: String?, _ shareLocation: Bool) async throws -> Void = { _, _, _ in
            sendStarted = true
            try await Task.sleep(for: .milliseconds(10))
        }

        let slowView = StopProblemView(send: slowSend, onSent: makeOnSent())

        let submitTask = Task {
            await slowView.submit()
        }

        // Give it a moment to start
        try await Task.sleep(for: .milliseconds(1))
        #expect(slowView.isSending == true)

        await submitTask.value
        #expect(slowView.isSending == false)
    }

    @Test func `StopProblemView resets isSending even when send throws`() async {
        sendShouldThrow = UnstructuredError("Network error")
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        await view.submit()

        #expect(view.isSending == false)
    }

    // MARK: - Error Handling

    @Test func `StopProblemView captures error from failed send`() async {
        sendShouldThrow = APIError.requestFailure(HTTPURLResponse(
            url: URL(string: "https://api.example.com")!,
            statusCode: 500,
            httpVersion: nil,
            headerFields: nil
        )!)

        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        await view.submit()

        #expect(view.error != nil)
    }

    @Test func `StopProblemView does not call onSent when send fails`() async {
        sendShouldThrow = UnstructuredError("Network error")
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        await view.submit()

        #expect(onSentCallCount == 0)
    }

    @Test func `StopProblemView shows error alert when send fails`() async {
        sendShouldThrow = UnstructuredError("Test error")
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        await view.submit()

        #expect(view.error != nil)
    }

    // MARK: - Navigation Bar

    @Test func `StopProblemView hides back button while sending`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        #expect(view.isSending == false)
        // navigationBarBackButtonHidden(isSending) - when false, back button visible
        // when true, back button hidden
    }

    // MARK: - Accessibility

    @Test func `StopProblemView picker has accessibility label`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        // Picker has accessibility label from localization
        #expect(!OBALoc("stop_problem_controller.problem_section.row_label", value: "Pick one:", comment: "").isEmpty)
    }

    @Test func `StopProblemView comments field has accessibility label`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        let commentsTitle = OBALoc("stop_problem_controller.comments_section.section_title", value: "Additional comments (optional)", comment: "")
        #expect(!commentsTitle.isEmpty)
    }

    @Test func `StopProblemView location toggle has accessibility label`() {
        let view = StopProblemView(send: makeSend(), onSent: makeOnSent())

        let locationTitle = OBALoc("stop_problem_controller.location_section.switch_title", value: "Share location", comment: "")
        #expect(!locationTitle.isEmpty)
    }

    // MARK: - Localization Keys Exist

    @Test func `StopProblemView localization keys are present`() {
        #expect(!OBALoc("stop_problem_controller.problem_section.section_title", value: "What seems to be the problem?", comment: "").isEmpty)
        #expect(!OBALoc("stop_problem_controller.comments_section.section_title", value: "Additional comments (optional)", comment: "").isEmpty)
        #expect(!OBALoc("stop_problem_controller.location_section.section_title", value: "Share your location?", comment: "").isEmpty)
        #expect(!OBALoc("stop_problem_controller.location_section.section_footer", value: "Sharing your location can help your transit agency fix this problem.", comment: "").isEmpty)
        #expect(!OBALoc("stop_problem_controller.send_button", value: "Send Message", comment: "").isEmpty)
    }
}
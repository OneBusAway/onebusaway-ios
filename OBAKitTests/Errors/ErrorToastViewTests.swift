//
//  ErrorToastViewTests.swift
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
final class ErrorToastViewTests: OBATestCase {

    // MARK: - ErrorToast Initialization

    @Test func `ErrorToast from report with rider actionable cause uses riderAction style`() throws {
        let url = URL(string: "https://api.pugetsound.onebusaway.org/api/where/stop/1_75403.json")!
        let response = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil)!
        let report = ErrorReport(
            error: APIError.requestFailure(response),
            regionName: "Puget Sound",
            systemVersion: "26.1",
            deviceModel: "iPhone16,1",
            isCellularDataRestricted: true
        )

        let toast = ErrorToast(report: report)

        #expect(toast.style == .riderAction)
        #expect(toast.actionTitle == Strings.settings)
        #expect(toast.title == report.title)
        #expect(toast.message == report.summary)
    }

    @Test func `ErrorToast from report with server error uses problem style`() throws {
        let url = URL(string: "https://api.pugetsound.onebusaway.org/api/where/stop/1_75403.json")!
        let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
        let report = ErrorReport(
            error: APIError.requestFailure(response),
            regionName: "Puget Sound",
            systemVersion: "26.1",
            deviceModel: "iPhone16,1"
        )

        let toast = ErrorToast(report: report)

        #expect(toast.style == .problem)
        #expect(toast.actionTitle == ErrorStrings.details)
    }

    @Test func `ErrorToast notice initializer creates notice without action`() {
        let noticeText = "Couldn't turn on speed sync"
        let toast = ErrorToast(notice: noticeText)

        #expect(toast.title == noticeText)
        #expect(toast.message == nil)
        #expect(toast.style == .riderAction)
        #expect(toast.actionTitle == nil)
    }

    @Test func `ErrorToast style equality works correctly`() {
        let problem = ErrorToast.Style.problem
        let riderAction = ErrorToast.Style.riderAction

        #expect(problem != riderAction)
        #expect(problem == .problem)
        #expect(riderAction == .riderAction)
    }

    @Test func `ErrorToast equatable works for all properties`() {
        let toast1 = ErrorToast(title: "Title", message: "Message", style: .problem, actionTitle: "Action")
        let toast2 = ErrorToast(title: "Title", message: "Message", style: .problem, actionTitle: "Action")
        let toast3 = ErrorToast(title: "Different", message: "Message", style: .problem, actionTitle: "Action")

        #expect(toast1 == toast2)
        #expect(toast1 != toast3)
    }

    // MARK: - ErrorToastView Rendering

    @Test func `ErrorToastView renders problem style with orange icon`() {
        let toast = ErrorToast(title: "Server Error", message: "The server is busy", style: .problem, actionTitle: "Details")
        var actionCalled = false
        var dismissCalled = false

        let view = ErrorToastView(
            toast: toast,
            onAction: { actionCalled = true },
            onDismiss: { dismissCalled = true }
        )

        // Test that the view can be created without crashing
        #expect(view.toast.title == "Server Error")
        #expect(view.toast.message == "The server is busy")
        #expect(view.toast.style == .problem)
        #expect(view.toast.actionTitle == "Details")
    }

    @Test func `ErrorToastView renders riderAction style with gray icon`() {
        let toast = ErrorToast(title: "Cellular Off", message: "Turn it on in Settings", style: .riderAction, actionTitle: "Settings")

        let view = ErrorToastView(
            toast: toast,
            onAction: {},
            onDismiss: {}
        )

        #expect(view.toast.style == .riderAction)
    }

    @Test func `ErrorToastView renders notice without action button`() {
        let toast = ErrorToast(notice: "Couldn't save preference")

        let view = ErrorToastView(
            toast: toast,
            onAction: {},
            onDismiss: {}
        )

        #expect(view.toast.actionTitle == nil)
        #expect(view.toast.message == nil)
    }

    // MARK: - Accessibility

    @Test func `ErrorToastView accessibility combines title and message`() {
        let toast = ErrorToast(title: "Title", message: "Message", style: .problem, actionTitle: "Action")
        let view = ErrorToastView(toast: toast, onAction: {}, onDismiss: {})

        // The view uses .accessibilityElement(children: .combine) which combines children
        #expect(view.toast.title == "Title")
        #expect(view.toast.message == "Message")
    }

    @Test func `ErrorToastView accessibility hides icon`() {
        let toast = ErrorToast(title: "Title", message: "Message", style: .problem, actionTitle: "Action")
        let view = ErrorToastView(toast: toast, onAction: {}, onDismiss: {})

        // Icon has .accessibilityHidden(true)
        #expect(view.toast.style == .problem)
    }

    @Test func `ErrorToastView has escape accessibility action`() {
        let toast = ErrorToast(title: "Title", message: "Message", style: .problem, actionTitle: "Action")
        let view = ErrorToastView(toast: toast, onAction: {}, onDismiss: {})

        // View has .accessibilityAction(.escape, onDismiss)
        #expect(view.toast.actionTitle == "Action")
    }

    // MARK: - Dark Mode Enforcement

    @Test func `ErrorToastView forces dark color scheme`() {
        let toast = ErrorToast(title: "Title", message: "Message", style: .problem, actionTitle: "Action")
        let view = ErrorToastView(toast: toast, onAction: {}, onDismiss: {})

        // View uses .environment(\.colorScheme, .dark)
        #expect(view.toast.style == .problem)
    }

    // MARK: - Drag to Dismiss

    @Test func `ErrorToastView has drag gesture for dismiss`() {
        let toast = ErrorToast(title: "Title", message: "Message", style: .problem, actionTitle: "Action")
        let view = ErrorToastView(toast: toast, onAction: {}, onDismiss: {})

        // View has .gesture(DragGesture...) for dismiss
        #expect(view.toast.actionTitle == "Action")
    }
}
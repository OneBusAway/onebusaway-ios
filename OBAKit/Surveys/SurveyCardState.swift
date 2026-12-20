//
//  SurveyCardState.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// What the stop page's survey card asks, and the answer its Next button sends.
///
/// The card shows only the survey's hero question (the one at position 1).
/// `StopViewModel.submitHeroAnswer` sends the answer, and the full survey
/// screen asks any questions after it.
struct SurveyCardState {

    /// The answer area under the question.
    enum Kind: Equatable {
        /// Option rows: radio buttons, or checkboxes when `allowsMultiple`.
        case choices(options: [String], allowsMultiple: Bool)
        /// A text field.
        case text(isRequired: Bool)
        /// Nothing to answer: the question is a statement.
        case label
        /// No Next button: a button that opens the survey's web page instead.
        case external(buttonTitle: String)
        /// The survey has no hero question. The card shows a general prompt,
        /// and only Dismiss does anything.
        case noHero
    }

    /// The most checkbox options the card shows. A checkbox hero with more
    /// options shows only the first ones, to keep the card short.
    static let maxCheckboxOptions = 3

    /// The question, or the default prompt when there's no hero question.
    let prompt: String
    let kind: Kind

    /// The options picked, by index into the options `kind` shows.
    private(set) var selection: Set<Int> = []

    /// What has been typed into a `.text` card's field.
    var text = ""

    init(survey: Survey) {
        guard let hero = survey.heroQuestion else {
            prompt = OBALoc("survey_cell.default_prompt", value: "Take survey to help improve transit", comment: "Default prompt when no hero question exists")
            kind = .noHero
            return
        }

        prompt = hero.content.displayText

        switch hero.content.type {
        case .radio:
            kind = .choices(options: hero.content.options ?? [], allowsMultiple: false)
        case .checkbox:
            let options = Array((hero.content.options ?? []).prefix(Self.maxCheckboxOptions))
            kind = .choices(options: options, allowsMultiple: true)
        case .text:
            kind = .text(isRequired: hero.required)
        case .label:
            kind = .label
        case .externalSurvey:
            kind = .external(buttonTitle: hero.content.externalSurveyButtonLabel.localizedTitle)
        }
    }

    func isSelected(_ index: Int) -> Bool {
        selection.contains(index)
    }

    /// A tap on the option at `index`. A radio option replaces the current
    /// pick; a checkbox option toggles.
    mutating func choose(_ index: Int) {
        guard case let .choices(options, allowsMultiple) = kind, options.indices.contains(index) else { return }

        if !allowsMultiple {
            selection = [index]
        } else if selection.contains(index) {
            selection.remove(index)
        } else {
            selection.insert(index)
        }
    }

    /// The answer Next sends, or `nil` while Next can't be tapped.
    ///
    /// - A radio question answers with the option's title.
    /// - A checkbox question answers with a JSON array of titles, in the order
    ///   the survey lists them, the same encoding as `SurveyViewModel`'s.
    /// - Blank text isn't an answer, but an optional text question can go on
    ///   without one, as in `SurveyViewModel`'s validation.
    /// - A label answers with an empty string, since it asks nothing.
    var pendingAnswer: String? {
        switch kind {
        case let .choices(options, allowsMultiple):
            let titles = selection.sorted().map { options[$0] }
            guard !titles.isEmpty else { return nil }
            guard allowsMultiple else { return titles.first }
            do {
                return try SurveyService.formatCheckboxAnswer(titles)
            } catch {
                Logger.error("Survey card could not encode its checkbox answer: \(error)")
                return nil
            }
        case let .text(isRequired):
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
            return isRequired ? nil : ""
        case .label:
            return ""
        case .external, .noHero:
            return nil
        }
    }

    var isNextEnabled: Bool {
        pendingAnswer != nil
    }
}

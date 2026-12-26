//
//  OnDemandAvailability.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// What a rider can do with a service right now (spec 2.5): its rider-facing
/// status, chosen in a fixed order.
public enum OnDemandStatus: Equatable, Sendable {
    /// Running and bookable now; `until` is nil for a continuous service.
    case openNow(until: Date?)
    /// The service starts running at this instant.
    case opensAt(Date)
    /// The booking window (not the service) opens at this instant.
    case bookingOpens(Date)
    case bookBy(deadline: Date, travelDate: ServiceDate)
    case closed
    case unknown
}

/// Hours, booking tier, status, tags and sort tier for one service at `now`,
/// in the agency's time zone (spec 2.5, 2.6). A pure value: surfaces render
/// it and never re-derive any field.
public struct OnDemandAvailability: Equatable, Sendable {

    public enum BookingTier: Int, Comparable, Sendable {
        case realTime = 0
        case sameDay = 1
        case advance = 2

        public static func < (lhs: BookingTier, rhs: BookingTier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Tag: Equatable, Sendable {
        case noNoticeNeeded
        case sameDayBooking
        case advanceBooking
        case eligibilityRequired
    }

    public static let openNowTier = 1
    public static let sameDayTier = 2
    public static let advanceTier = 3
    public static let eligibilityTier = 4
    public static let unknownTier = 5

    /// How far ahead the next run start and booking tier look, in days.
    static let lookaheadDays = 400

    public let runningNow: Bool
    public let runningUntil: Date?
    public let nextRunStart: Date?
    public let bookingTier: BookingTier?
    public let bookableNow: Bool
    public let nextBookableServiceDate: ServiceDate?
    public let status: OnDemandStatus
    public let tags: [Tag]
    public let usabilityTier: Int
    public let nextChangeInstant: Date?
    /// The evaluator's booking line (the summary's resolution). The bar's
    /// tier-3 title reads it: `book_by` for `.bookBy`, `booking_opens` for
    /// `.opensAt` (spec 2.8 with ruling F1).
    public let bookingResolution: OnDemandBookingResolution
    /// The explainable typed eligibility reason for this service at `now`.
    public let eligibilityReason: OnDemandEligibilityReason

    public init(
        runningNow: Bool,
        runningUntil: Date?,
        nextRunStart: Date?,
        bookingTier: BookingTier?,
        bookableNow: Bool,
        nextBookableServiceDate: ServiceDate?,
        status: OnDemandStatus,
        tags: [Tag],
        usabilityTier: Int,
        nextChangeInstant: Date?,
        bookingResolution: OnDemandBookingResolution = .unknown,
        eligibilityReason: OnDemandEligibilityReason = .unavailable(.unresolvedBookingRule)
    ) {
        self.runningNow = runningNow
        self.runningUntil = runningUntil
        self.nextRunStart = nextRunStart
        self.bookingTier = bookingTier
        self.bookableNow = bookableNow
        self.nextBookableServiceDate = nextBookableServiceDate
        self.status = status
        self.tags = tags
        self.usabilityTier = usabilityTier
        self.nextChangeInstant = nextChangeInstant
        self.bookingResolution = bookingResolution
        self.eligibilityReason = eligibilityReason
    }

    /// Every field null or false: the agency time zone is unknown.
    public static let unknown = OnDemandAvailability(
        runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
        nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: unknownTier, nextChangeInstant: nil,
        bookingResolution: .unknown,
        eligibilityReason: .unavailable(.missingTimeZone)
    )

    // MARK: - Evaluation

    /// A rule's pickup window on one service date.
    private struct Window {
        let rule: AvailabilityRule
        let date: ServiceDate
        let start: Date
        let end: Date
    }

    public static func evaluate(service: OnDemandService, timeZone: TimeZone?, now: Date) -> OnDemandAvailability {
        guard let timeZone else { return .unknown }
        let evaluator = BookingDeadlineEvaluator(timeZone: timeZone, calendars: service.calendars)
        let today = evaluator.serviceDate(for: now)
        let yesterday = evaluator.adding(days: -1, to: today)
        let tomorrow = evaluator.adding(days: 1, to: today)

        // Windows pass 24:00 (`yesterday`), and on spring-forward DST eves
        // `anchor(tomorrow)` falls one hour before local midnight (`tomorrow`).
        let containing = windows(of: service, on: [yesterday, today, tomorrow], evaluator: evaluator).filter { $0.start <= now && now < $0.end }
        let runningNow = !containing.isEmpty
        let openContaining = containing.filter { isOpen(rule: $0.rule, on: $0.date, service: service, evaluator: evaluator, now: now) }
        let bookableNow = !openContaining.isEmpty
        let runningUntil = runningNow
            ? runningUntilInstant(
                openContaining.isEmpty ? containing : openContaining,
                requireOpen: bookableNow,
                service: service,
                evaluator: evaluator,
                now: now
            )
            : nil
        let nextRunStart = runningNow ? nil : nextWindowStart(after: now, service: service, evaluator: evaluator, today: today)
        let bookable = service.rules.compactMap { rule in
            nextBookableServiceDate(rule: rule, service: service, evaluator: evaluator, yesterday: yesterday, now: now)
                .map { (rule: rule, date: $0.date, cutoff: $0.cutoff) }
        }
        let nextBookable = bookable.map(\.date).min()
        let firstActiveDate = firstDateWithService(service: service, evaluator: evaluator, from: today)
        let bookingTier = bookingTier(
            service: service,
            evaluator: evaluator,
            openContaining: openContaining,
            bookable: bookable,
            nextBookable: nextBookable,
            firstActiveDate: firstActiveDate,
            today: today,
            now: now
        )
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        // A rule whose calendars the references do not carry has no service
        // days the evaluator can vouch for: unknown, not closed (spec §6.3).
        let hasUsableCalendar = service.rules.contains { evaluator.hasUsableCalendar($0) }
        // `nextRunStart` stays nil while running (spec 2.5), but a running
        // service past its cutoff still opens again at the first future window
        // that can open for booking (even if it starts before the current
        // running period ends, e.g. an overlapping or adjacent rule).
        let isRunningPastCutoff = runningNow && !bookableNow
        let nextOpening = isRunningPastCutoff
            ? nextWindowStart(after: now, service: service, evaluator: evaluator, today: today) { window in
                canOpenInFuture(window, service: service, evaluator: evaluator, now: now)
            }
            : nextRunStart
        let status = status(
            bookingTier: bookingTier, resolution: outcome.resolution, runningNow: runningNow, bookableNow: bookableNow,
            runningUntil: runningUntil, nextOpening: nextOpening, hasUsableCalendar: hasUsableCalendar
        )
        let tags = tags(bookingTier: bookingTier, eligibility: service.eligibility)
        // `usabilityTier` depends on `today`, so the agency-zone midnight
        // rollover always counts as a next change, even for a continuous
        // service with no other boundary ahead of it (ruling: spec §2.5).
        let nextMidnight = startOfDay(evaluator.adding(days: 1, to: today), evaluator: evaluator)
        // Each valid rule's cutoff is added here too: the booking resolution
        // drops all of them when another rule's booking rule is unresolved.
        let bookingCutoffs = bookable.map(\.cutoff)
        let nextChange = ([runningUntil, nextRunStart, nextOpening, outcome.nextChangeInstant, nextMidnight] + bookingCutoffs)
            .compactMap { $0 }.filter { $0 > now }.min()
        // With nothing left to book, explain the service day running now
        // (yesterday's, after midnight) rather than today.
        let targetDate = nextBookable ?? containing.map(\.date).max() ?? today
        let eligibilityReason = evaluateEligibility(service: service, timeZone: timeZone, travelDate: targetDate, now: now)

        return OnDemandAvailability(
            runningNow: runningNow,
            runningUntil: runningUntil,
            nextRunStart: nextRunStart,
            bookingTier: bookingTier,
            bookableNow: bookableNow,
            nextBookableServiceDate: nextBookable,
            status: status,
            tags: tags,
            usabilityTier: usabilityTier(status: status, tags: tags, nextBookableServiceDate: nextBookable, today: today),
            nextChangeInstant: nextChange,
            bookingResolution: outcome.resolution,
            eligibilityReason: eligibilityReason
        )
    }

    /// Evaluates the typed eligibility reason for one on-demand service on a given service date (defaults to today in the agency zone).
    public static func evaluateEligibility(
        service: OnDemandService,
        timeZone: TimeZone?,
        travelDate: ServiceDate? = nil,
        now: Date
    ) -> OnDemandEligibilityReason {
        OnDemandEligibilityEvaluator.evaluateService(
            service: service,
            timeZone: timeZone,
            travelDate: travelDate,
            now: now
        )
    }

    /// Spec 2.6: the first matching line wins.
    public static func usabilityTier(status: OnDemandStatus, tags: [Tag], nextBookableServiceDate: ServiceDate?, today: ServiceDate) -> Int {
        if tags.contains(.eligibilityRequired) { return eligibilityTier }
        if case .openNow = status { return openNowTier }
        switch status {
        case .closed, .unknown:
            return unknownTier
        default:
            break
        }
        guard let nextBookableServiceDate else { return unknownTier }
        return nextBookableServiceDate == today ? sameDayTier : advanceTier
    }

    // MARK: - Windows

    private static func isActive(_ rule: AvailabilityRule, on date: ServiceDate, evaluator: BookingDeadlineEvaluator) -> Bool {
        rule.calendarIDs.contains { evaluator.isActive(calendarID: $0, on: date) }
    }

    /// Whether `rule`'s window on `date` is still running at `now`. Windows
    /// pass 24:00, so yesterday's can still be running after midnight.
    static func isRunning(_ rule: AvailabilityRule, on date: ServiceDate, evaluator: BookingDeadlineEvaluator, now: Date) -> Bool {
        isActive(rule, on: date, evaluator: evaluator) && now < window(of: rule, on: date, evaluator: evaluator).end
    }

    private static func window(of rule: AvailabilityRule, on date: ServiceDate, evaluator: BookingDeadlineEvaluator) -> Window {
        // An all-day rule spans true wall-clock midnight to midnight, not
        // `anchor(date) ..< anchor(date) + 24h`: on a DST transition day
        // those two are 23h/25h apart, which would otherwise open a false
        // gap between consecutive all-day windows (ruling: spec §2.5).
        guard rule.startPickupTime == nil, rule.endPickupTime == nil else {
            return Window(
                rule: rule,
                date: date,
                start: evaluator.instant(date, rule.startPickupTime ?? .midnight),
                end: evaluator.instant(date, rule.endPickupTime ?? .endOfServiceDay)
            )
        }
        return Window(
            rule: rule,
            date: date,
            start: startOfDay(date, evaluator: evaluator),
            end: startOfDay(evaluator.adding(days: 1, to: date), evaluator: evaluator)
        )
    }

    /// True wall-clock midnight of `date` in the agency zone — distinct from
    /// `BookingDeadlineEvaluator.anchor`, which is a fixed 12-hour offset from
    /// local noon and so can land off true midnight on a DST transition day.
    private static func startOfDay(_ date: ServiceDate, evaluator: BookingDeadlineEvaluator) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = evaluator.timeZone
        return calendar.startOfDay(for: evaluator.noon(date))
    }

    private static func windows(of service: OnDemandService, on dates: [ServiceDate], evaluator: BookingDeadlineEvaluator) -> [Window] {
        dates.flatMap { date in
            service.rules.filter { isActive($0, on: date, evaluator: evaluator) }.map { window(of: $0, on: date, evaluator: evaluator) }
        }
    }

    /// The latest end reachable by chaining `containing` through overlapping or
    /// abutting windows on their service day(s), or nil when that extended end
    /// is extended by a window on a subsequent service day, so a
    /// continuous service reads "Open" rather than "until 12:00 AM".
    ///
    /// When `requireOpen` is true (service is currently bookable), only windows
    /// that are open for booking at `now` participate in the chain so an
    /// already-expired later rule cannot extend the displayed closing time past
    /// when `nextChangeInstant` actually needs to refresh.
    private static func runningUntilInstant(
        _ containing: [Window],
        requireOpen: Bool,
        service: OnDemandService,
        evaluator: BookingDeadlineEvaluator,
        now: Date
    ) -> Date? {
        guard let initial = containing.max(by: { $0.end < $1.end }) else { return nil }
        func isChainable(_ window: Window) -> Bool {
            !requireOpen || isOpen(rule: window.rule, on: window.date, service: service, evaluator: evaluator, now: now)
        }
        let serviceDates = Set(containing.map(\.date))
        let intraDayWindows = windows(of: service, on: Array(serviceDates), evaluator: evaluator)
        var latestEnd = initial.end
        var chainDate = initial.date
        var extended = true
        while extended {
            extended = false
            for window in intraDayWindows where window.start <= latestEnd && window.end > latestEnd && isChainable(window) {
                latestEnd = window.end
                if window.date > chainDate {
                    chainDate = window.date
                }
                extended = true
            }
        }
        for offset in 1...lookaheadDays {
            let date = evaluator.adding(days: offset, to: chainDate)
            // A multi-day window can reach more than one later service date.
            // Stop as soon as no window on the next date can join the run.
            let earliestPossibleStart = min(evaluator.anchor(date), startOfDay(date, evaluator: evaluator))
            guard earliestPossibleStart <= latestEnd else { break }
            if windows(of: service, on: [date], evaluator: evaluator).contains(where: {
                $0.start <= latestEnd && $0.end > latestEnd && isChainable($0)
            }) {
                return nil
            }
        }
        return latestEnd
    }

    /// The earliest window start after `now` from `today − 1` through
    /// `today + lookaheadDays` matching `predicate`. Stops once the earliest
    /// possible start on `date` (`min(anchor, startOfDay)`, since all-day rules
    /// start at wall-clock midnight while timed rules start at or after `anchor`)
    /// is at or past the best candidate: no later day can start earlier.
    private static func nextWindowStart(
        after now: Date,
        service: OnDemandService,
        evaluator: BookingDeadlineEvaluator,
        today: ServiceDate,
        matching predicate: (Window) -> Bool = { _ in true }
    ) -> Date? {
        var best: Date?
        for offset in -1...lookaheadDays {
            let date = evaluator.adding(days: offset, to: today)
            let earliestPossibleStart = min(evaluator.anchor(date), startOfDay(date, evaluator: evaluator))
            if let best, earliestPossibleStart >= best { break }
            for window in windows(of: service, on: [date], evaluator: evaluator) where window.start > now && predicate(window) {
                best = min(best ?? window.start, window.start)
            }
        }
        return best
    }

    private static func canOpenInFuture(
        _ window: Window,
        service: OnDemandService,
        evaluator: BookingDeadlineEvaluator,
        now: Date
    ) -> Bool {
        switch bookingState(for: window.rule, on: window.date, service: service, evaluator: evaluator, now: now) {
        case .open, .notYetOpen, .unknown:
            return true
        case .closedForDate:
            return false
        }
    }

    private static func firstDateWithService(service: OnDemandService, evaluator: BookingDeadlineEvaluator, from today: ServiceDate) -> ServiceDate? {
        for offset in 0...lookaheadDays {
            let date = evaluator.adding(days: offset, to: today)
            if service.rules.contains(where: { isActive($0, on: date, evaluator: evaluator) }) {
                return date
            }
        }
        return nil
    }

    // MARK: - Booking

    /// The first service date `rule` can still be booked for at `now`.
    /// `BookingDeadlineEvaluator.nextBookableServiceDate` walks from today, so
    /// yesterday's window running past 24:00 is checked here first. Without a
    /// booking rule every date evaluates open, so a date whose last pickup has
    /// passed is skipped, the same way the eligibility reason calls it too late.
    /// Returns that date with its booking cutoff, if it has one.
    private static func nextBookableServiceDate(
        rule: AvailabilityRule,
        service: OnDemandService,
        evaluator: BookingDeadlineEvaluator,
        yesterday: ServiceDate,
        now: Date
    ) -> (date: ServiceDate, cutoff: Date?)? {
        let bookingRule = service.bookingRule(id: rule.pickupBookingRuleID)
        if rule.pickupBookingRuleID != nil, bookingRule == nil { return nil }

        func isBookable(_ date: ServiceDate, _ evaluation: BookingEvaluation) -> Bool {
            evaluator.isBookable(rule: rule, bookingRule: bookingRule, travelDate: date, evaluation: evaluation, now: now)
        }

        if isRunning(rule, on: yesterday, evaluator: evaluator, now: now) {
            let evaluation = evaluator.evaluate(rule: rule, bookingRule: bookingRule, travelDate: yesterday, now: now)
            if isBookable(yesterday, evaluation) {
                return (yesterday, evaluation.cutoffInstant)
            }
        }

        var found: (date: ServiceDate, cutoff: Date?)?
        evaluator.walkServiceDates(rule: rule, bookingRule: bookingRule, now: now) { date, evaluation in
            guard isBookable(date, evaluation) else { return true }
            found = (date, evaluation.cutoffInstant)
            return false
        }
        return found
    }

    private static func bookingTier(
        service: OnDemandService,
        evaluator: BookingDeadlineEvaluator,
        openContaining: [Window],
        bookable: [(rule: AvailabilityRule, date: ServiceDate, cutoff: Date?)],
        nextBookable: ServiceDate?,
        firstActiveDate: ServiceDate?,
        today: ServiceDate,
        now: Date
    ) -> BookingTier? {
        if !openContaining.isEmpty {
            return bookingTier(for: openContaining.map(\.rule), service: service)
        }
        if let nextBookable {
            let rules = bookable.filter { $0.date == nextBookable }.map(\.rule)
            return bookingTier(for: rules, service: service)
        }
        if let nextFutureDate = firstDateWithUpcomingWindow(service: service, evaluator: evaluator, from: today, now: now) {
            let futureRules = service.rules.filter {
                isActive($0, on: nextFutureDate, evaluator: evaluator)
                    && window(of: $0, on: nextFutureDate, evaluator: evaluator).end > now
            }
            return bookingTier(for: futureRules, service: service)
        }
        return bookingTier(service: service, evaluator: evaluator, on: firstActiveDate)
    }

    private static func firstDateWithUpcomingWindow(
        service: OnDemandService,
        evaluator: BookingDeadlineEvaluator,
        from today: ServiceDate,
        now: Date
    ) -> ServiceDate? {
        for offset in 0...lookaheadDays {
            let date = evaluator.adding(days: offset, to: today)
            if service.rules.contains(where: {
                isActive($0, on: date, evaluator: evaluator)
                    && window(of: $0, on: date, evaluator: evaluator).end > now
            }) {
                return date
            }
        }
        return nil
    }

    /// The least demanding pickup booking type among `rules`. A null id counts
    /// as real-time; a dangling id is skipped.
    private static func bookingTier(for rules: [AvailabilityRule], service: OnDemandService) -> BookingTier? {
        rules
            .compactMap { rule -> BookingTier? in
                guard let id = rule.pickupBookingRuleID else { return .realTime }
                guard let bookingRule = service.bookingRule(id: id) else { return nil }
                return BookingTier(rawValue: bookingRule.bookingType)
            }
            .min()
    }

    /// The least demanding pickup booking type among the rules active on the
    /// given service date. A null id counts as real-time; a dangling id is skipped.
    private static func bookingTier(service: OnDemandService, evaluator: BookingDeadlineEvaluator, on date: ServiceDate?) -> BookingTier? {
        guard let date else { return nil }
        return bookingTier(
            for: service.rules.filter { isActive($0, on: date, evaluator: evaluator) },
            service: service
        )
    }

    private static func bookingState(
        for rule: AvailabilityRule,
        on date: ServiceDate,
        service: OnDemandService,
        evaluator: BookingDeadlineEvaluator,
        now: Date
    ) -> BookingState {
        let bookingRule = service.bookingRule(id: rule.pickupBookingRuleID)
        if rule.pickupBookingRuleID != nil, bookingRule == nil { return .unknown }
        return evaluator.evaluate(rule: rule, bookingRule: bookingRule, travelDate: date, now: now).state
    }

    private static func isOpen(rule: AvailabilityRule, on date: ServiceDate, service: OnDemandService, evaluator: BookingDeadlineEvaluator, now: Date) -> Bool {
        bookingState(for: rule, on: date, service: service, evaluator: evaluator, now: now) == .open
    }

    private static func status(
        bookingTier: BookingTier?,
        resolution: OnDemandBookingResolution,
        runningNow: Bool,
        bookableNow: Bool,
        runningUntil: Date?,
        nextOpening: Date?,
        hasUsableCalendar: Bool
    ) -> OnDemandStatus {
        if bookingTier == .advance {
            switch resolution {
            case .bookBy(let cutoff, let travelDate): return .bookBy(deadline: cutoff, travelDate: travelDate)
            case .opensAt(let open): return .bookingOpens(open)
            case .closed: return .closed
            case .noNoticeRequired, .unknown:
                if runningNow && bookableNow { return .openNow(until: runningUntil) }
                if let nextOpening, case .noNoticeRequired = resolution { return .opensAt(nextOpening) }
                return .unknown
            }
        }
        if runningNow && bookableNow { return .openNow(until: runningUntil) }
        if let nextOpening { return .opensAt(nextOpening) }
        // Empty rules, or rules with no usable calendar, promise nothing.
        guard hasUsableCalendar else { return .unknown }
        // No bookable window is running and no future window starts within the
        // lookahead: the service is closed (including past the cutoff or after
        // the final window ends on the calendars' last day).
        return .closed
    }

    private static func tags(bookingTier: BookingTier?, eligibility: OnDemandEligibility?) -> [Tag] {
        var tags: [Tag] = []
        switch bookingTier {
        case .realTime: tags.append(.noNoticeNeeded)
        case .sameDay: tags.append(.sameDayBooking)
        case .advance: tags.append(.advanceBooking)
        case nil: break
        }
        if eligibility?.requirement == .certificationRequired {
            tags.append(.eligibilityRequired)
        }
        return tags
    }
}

import Foundation

/// A civil date. UTC is only the coordinate system for date arithmetic and the picker.
/// The day on disk stays the same when the Mac moves to another time zone.
struct BillingDay: RawRepresentable, Codable, Comparable, Hashable {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    private static let iso = Date.ISO8601FormatStyle().year().month().day()
    static let bounds = BillingDay(rawValue: "0001-01-01")!.date...BillingDay(rawValue: "9999-12-31")!.date
    let date: Date

    init?(rawValue: String) {
        guard rawValue.utf8.count == 10, let date = try? Self.iso.parse(rawValue),
              Self.iso.format(date) == rawValue, Self.calendar.component(.era, from: date) == 1 else { return nil }
        self.date = date
    }

    var rawValue: String { Self.iso.format(date) }

    init(pickerDate: Date) {
        date = Self.calendar.startOfDay(for: pickerDate)
    }

    init(local instant: Date, timeZone: TimeZone = .current) {
        self.init(pickerDate: instant.addingTimeInterval(TimeInterval(timeZone.secondsFromGMT(for: instant))))
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.date < rhs.date }

    var number: Int { Self.calendar.component(.day, from: date) }
    var month: BillingDay { BillingDay(pickerDate: Self.calendar.dateInterval(of: .month, for: date)!.start) }

    func adding(_ component: Calendar.Component, _ count: Int) -> BillingDay? {
        guard let result = Self.calendar.date(byAdding: component, value: count, to: date),
              Self.bounds.contains(result) else { return nil }
        return BillingDay(pickerDate: result)
    }

    private var style: Date.FormatStyle {
        Date.FormatStyle(calendar: Self.calendar, timeZone: .gmt, capitalizationContext: .standalone)
    }

    var monthTitle: String { date.formatted(style.month(.wide).year()) }
    var shortMonthTitle: String { date.formatted(style.month(.abbreviated).year()) }
    var title: String { date.formatted(style.day().month(.abbreviated).year()) }

    func label(relativeTo today: BillingDay) -> String {
        if self == today { return String(localized: "Today") }
        if self == today.adding(.day, 1) { return String(localized: "Tomorrow") }
        if !Self.calendar.isDate(date, equalTo: today.date, toGranularity: .year) { return title }
        return date.formatted(style.day().month(.abbreviated))
    }
}

struct Subscription: Identifiable, Codable, Equatable {
    enum Interval: String, Codable, CaseIterable {
        case weekly, fortnightly, monthly, quarterly, halfYearly, yearly

        var title: String {
            switch self {
            case .weekly: String(localized: "Every week")
            case .fortnightly: String(localized: "Every 2 weeks")
            case .monthly: String(localized: "Every month")
            case .quarterly: String(localized: "Every 3 months")
            case .halfYearly: String(localized: "Every 6 months")
            case .yearly: String(localized: "Every year")
            }
        }

        var step: (Calendar.Component, Int) {
            switch self {
            case .weekly: (.day, 7)
            case .fortnightly: (.day, 14)
            case .monthly: (.month, 1)
            case .quarterly: (.month, 3)
            case .halfYearly: (.month, 6)
            case .yearly: (.month, 12)
            }
        }
    }

    enum Reminder: String, Codable, CaseIterable {
        case off, sameDay, oneDay, threeDays, oneWeek

        var title: String {
            switch self {
            case .off: String(localized: "Off")
            case .sameDay: String(localized: "On the payment date")
            case .oneDay: String(localized: "1 day before")
            case .threeDays: String(localized: "3 days before")
            case .oneWeek: String(localized: "1 week before")
            }
        }

        var daysBefore: Int? {
            switch self {
            case .off: nil
            case .sameDay: 0
            case .oneDay: 1
            case .threeDays: 3
            case .oneWeek: 7
            }
        }
    }

    var id = UUID()
    var name: String
    var amount: Decimal
    var currency: String
    var firstPayment: BillingDay
    var interval: Interval = .monthly
    var reminder: Reminder = .off
    var isPaused = false
    /// An actual charge retains its original description and price when the plan changes or is paused.
    struct Charge: Codable, Equatable {
        let day: BillingDay
        let name: String
        let amount: Decimal
        let currency: String
    }
    var charges: [Charge]?

    static func draft(on day: BillingDay) -> Self {
        Self(name: "", amount: 0, currency: Locale.current.currency?.identifier ?? "USD", firstPayment: day)
    }

    var isValid: Bool {
        guard Self.valid(name, amount, currency), BillingDay.bounds.contains(firstPayment.date) else { return false }
        guard let charges else { return true }
        return Set(charges.map(\.day)).count == charges.count
            && charges.allSatisfy { Self.valid($0.name, $0.amount, $0.currency) && BillingDay.bounds.contains($0.day.date) }
    }

    private static func valid(_ name: String, _ amount: Decimal, _ currency: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.rangeOfCharacter(from: .newlines) == nil
            && amount.isFinite && amount > 0 && amount < 1_000_000_000_000 && amount.exponent >= -4
            && currency == currency.uppercased() && Locale.Currency(currency).isISOCurrency
    }

    static func parseAmount(_ text: String) -> Decimal? {
        // Decimal(string:) alone accepts a numeric prefix and silently drops the rest.
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.wholeMatch(of: /(?:[0-9]{1,12}|[0-9]{1,3}(?:[ \u{a0}\u{202f}][0-9]{3}){1,3})(?:[.,][0-9]{1,4})?/) != nil,
              let amount = Decimal(string: value.filter { !$0.isWhitespace }.replacing(",", with: "."),
                                   locale: Locale(identifier: "en_US_POSIX")), amount > 0 else { return nil }
        return amount
    }

    static func money(_ amount: Decimal, _ currency: String, locale: Locale = .autoupdatingCurrent) -> String {
        amount.formatted(.currency(code: currency).presentation(.isoCode).precision(.fractionLength(2...4)).locale(locale))
    }

    var price: String { Self.money(amount, currency) }

    func nextPayment(from day: BillingDay) -> BillingDay? {
        guard !isPaused else { return nil }
        var due = scheduled(from: day)
        while let date = due, charges?.contains(where: { $0.day == date }) == true {
            guard let tomorrow = date.adding(.day, 1) else { return nil }
            due = scheduled(from: tomorrow)
        }
        return due
    }

    /// Always add to the original day. A February payment on the 28th must not move March's 31st.
    private func scheduled(from day: BillingDay) -> BillingDay? {
        if day <= firstPayment { return firstPayment }
        let (unit, step) = interval.step
        let calendar = BillingDay.calendar
        let distance = calendar.dateComponents([unit], from: firstPayment.date, to: day.date).value(for: unit)!
        let offset = distance / step * step
        guard let candidate = firstPayment.adding(unit, offset) else { return nil }
        return candidate >= day ? candidate : firstPayment.adding(unit, offset + step)
    }
}

struct SubscriptionPayment: Identifiable, Equatable {
    let subscription: Subscription
    let day: BillingDay
    var id: String { "\(subscription.id):\(day.rawValue)" }
    var charge: Subscription.Charge? { subscription.charges?.first { $0.day == day } }
    var name: String { charge?.name ?? subscription.name }
    var amount: Decimal { charge?.amount ?? subscription.amount }
    var currency: String { charge?.currency ?? subscription.currency }
    var price: String { Subscription.money(amount, currency) }

    private static func occurrences(of item: Subscription, from start: BillingDay) -> some Sequence<Self> {
        sequence(state: Optional(start)) { cursor in
            guard let from = cursor, let day = item.nextPayment(from: from) else { return nil }
            cursor = day.adding(.day, 1)
            return Self(subscription: item, day: day)
        }
    }

    static func inMonth(_ month: BillingDay, subscriptions: [Subscription]) -> [Self] {
        subscriptions.flatMap { item in
            let scheduled = occurrences(of: item, from: month).prefix { $0.day.month == month }
            let recorded = (item.charges ?? []).filter { $0.day.month == month }.map { Self(subscription: item, day: $0.day) }
            return recorded + scheduled
        }.sorted(by: precedes)
    }

    static func upcoming(_ subscriptions: [Subscription], from today: BillingDay, limit: Int) -> [Self] {
        let payments = subscriptions.flatMap { occurrences(of: $0, from: today).prefix(limit) }
        return Array(payments.sorted(by: precedes).prefix(limit))
    }

    private static func precedes(_ first: Self, _ second: Self) -> Bool {
        first.day == second.day
            ? first.name.localizedStandardCompare(second.name) == .orderedAscending
            : first.day < second.day
    }

    static func totals(_ payments: [Self]) -> [String: Decimal] {
        payments.reduce(into: [:]) { $0[$1.currency, default: 0] += $1.amount }
    }
}

struct SubscriptionForecast {
    struct Month: Identifiable {
        let id: BillingDay
        let payments: [SubscriptionPayment]
        let totals: [String: Decimal]
        let paid: [String: Decimal]

        init(_ day: BillingDay, subscriptions: [Subscription]) {
            id = day.month
            payments = SubscriptionPayment.inMonth(id, subscriptions: subscriptions)
            totals = SubscriptionPayment.totals(payments)
            paid = SubscriptionPayment.totals(payments.filter { $0.charge != nil })
        }
    }

    let selected: Month
    let months: [Month]
    var currencies: [String] { Set(months.flatMap { $0.totals.keys }).sorted() }

    init(showing day: BillingDay, startingAt start: BillingDay?, subscriptions: [Subscription]) {
        let current = Month(day, subscriptions: subscriptions)
        selected = current
        // Keep the buttons in place while moving within the forecast, even across New Year.
        let first = start?.month ?? current.id
        let offset = BillingDay.calendar.dateComponents([.month], from: first.date, to: current.id.date).month!
        let range = 0..<6
        let origin = range.contains(offset) ? first : current.id
        months = range.compactMap { origin.adding(.month, $0) }.map {
            $0 == current.id ? current : Month($0, subscriptions: subscriptions)
        }
    }
}

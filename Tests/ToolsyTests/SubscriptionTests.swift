import Foundation
import Testing
import UserNotifications
@testable import Toolsy

private func day(_ text: String) -> BillingDay { BillingDay(rawValue: text)! }

private func subscription(_ date: String = "2024-01-31", interval: Subscription.Interval = .monthly,
                          reminder: Subscription.Reminder = .off) -> Subscription {
    Subscription(name: "Cloud", amount: Decimal(299) / 100, currency: "USD", firstPayment: day(date), interval: interval, reminder: reminder)
}

struct SubscriptionScheduleTests {
    @Test func monthlyPaymentsStayAnchoredAcrossLeapAndShortMonths() {
        let item = subscription()
        #expect(item.nextPayment(from: day("2023-12-31")) == day("2024-01-31"))
        #expect(item.nextPayment(from: day("2024-02-01")) == day("2024-02-29"))
        #expect(item.nextPayment(from: day("2024-02-29")) == day("2024-02-29"))
        #expect(item.nextPayment(from: day("2024-03-01")) == day("2024-03-31"))
        #expect(item.nextPayment(from: day("2024-04-30")) == day("2024-04-30"))
        #expect(item.nextPayment(from: day("2125-02-28")) == day("2125-02-28"))
        #expect(subscription(interval: .quarterly).nextPayment(from: day("2024-03-01")) == day("2024-04-30"))
        #expect(subscription(interval: .halfYearly).nextPayment(from: day("2024-02-01")) == day("2024-07-31"))
        let leap = subscription("2024-02-29", interval: .yearly)
        #expect(leap.nextPayment(from: day("2025-02-01")) == day("2025-02-28"))
        #expect(leap.nextPayment(from: day("2027-03-01")) == day("2028-02-29"))
    }

    @Test func calendarCountsEveryOccurrenceAndKeepsCurrenciesSeparate() {
        let weekly = subscription("2023-12-25", interval: .weekly)
        var other = subscription("2024-01-01", interval: .fortnightly)
        other.amount = Decimal(1011) / 100
        other.currency = "RUB"
        var paused = subscription()
        paused.isPaused = true
        let items = [weekly, other, paused, subscription("2024-02-01")]
        let month = day("2024-01-01")
        let payments = SubscriptionPayment.inMonth(month, subscriptions: items)
        #expect(payments.map(\.day.number) == [1, 1, 8, 15, 15, 22, 29, 29])
        #expect(SubscriptionPayment.totals(payments) == ["USD": Decimal(1495) / 100, "RUB": Decimal(3033) / 100])
        #expect(SubscriptionPayment.upcoming(items, from: day("2024-01-02"), limit: 4).map(\.day) ==
                [day("2024-01-08"), day("2024-01-15"), day("2024-01-15"), day("2024-01-22")])
    }

    @Test func forecastKeepsTheWindowAcrossNewYearAndRestoresOriginalBillingDays() {
        let items = ["2023-12-29", "2023-12-30", "2023-12-31"].map { subscription($0) }
        let start = day("2023-12-31")
        let forecast = SubscriptionForecast(showing: day("2024-02-29"), startingAt: start, subscriptions: items)
        #expect(forecast.months.map(\.id) == ["2023-12-01", "2024-01-01", "2024-02-01",
                                             "2024-03-01", "2024-04-01", "2024-05-01"].map(day))
        #expect(forecast.selected.payments.map(\.day.number) == [29, 29, 29])
        #expect(forecast.months[3].payments.map(\.day.number) == [29, 30, 31])
        #expect(forecast.months[4].payments.map(\.day.number) == [29, 30, 30])
        #expect(forecast.months.allSatisfy { $0.totals == ["USD": Decimal(897) / 100] })
        let later = SubscriptionForecast(showing: day("2025-02-28"), startingAt: start, subscriptions: items)
        #expect(later.months.first?.id == day("2025-02-01"))
        #expect(later.selected.payments.map(\.day.number) == [28, 28, 28])
        #expect(later.months[1].payments.map(\.day.number) == [29, 30, 31])
    }

    @Test func forecastSeparatesPaidAmountsByOriginalCurrencyAndIncludesEveryOccurrence() {
        var weekly = subscription("2024-01-01", interval: .weekly)
        weekly.charges = [.init(day: day("2024-01-01"), name: "Cloud", amount: 100, currency: "RUB"),
                          .init(day: day("2024-01-08"), name: "Cloud", amount: 2, currency: "USD")]
        var paused = subscription()
        paused.isPaused = true
        paused.charges = [.init(day: day("2024-01-31"), name: "Archive", amount: 5, currency: "EUR")]
        let forecast = SubscriptionForecast(showing: day("2024-01-31"), startingAt: nil, subscriptions: [weekly, paused])
        #expect(forecast.currencies == ["EUR", "RUB", "USD"])
        #expect(forecast.selected.totals == ["EUR": 5, "RUB": 100, "USD": Decimal(1097) / 100])
        #expect(forecast.selected.paid == ["EUR": 5, "RUB": 100, "USD": 2])
        #expect(forecast.months[1].totals == ["USD": Decimal(1196) / 100])
        #expect(forecast.months[1].paid.isEmpty)
    }

    @Test func forecastDoesNotInventDataForEmptyOrPausedMonths() {
        let start = day("2024-01-01")
        var paused = subscription()
        paused.isPaused = true
        for items in [[], [paused], [subscription("2024-07-01")]] {
            let forecast = SubscriptionForecast(showing: start, startingAt: nil, subscriptions: items)
            #expect(forecast.currencies.isEmpty)
            #expect(forecast.months.allSatisfy { $0.payments.isEmpty && $0.totals.isEmpty && $0.paid.isEmpty })
        }
        let last = SubscriptionForecast(showing: day("9999-12-31"), startingAt: nil, subscriptions: [subscription("9999-12-31")])
        #expect(last.months.map(\.id) == [day("9999-12-01")])
    }

    @Test func invalidDatesAndCalendarEdges() throws {
        for text in ["2023-02-29", "2024-12-32", "2024-13-01", "2024-1-1", "0000-01-01", "10000-01-01"] {
            #expect(BillingDay(rawValue: text) == nil)
        }
        #expect(day("0001-01-01").adding(.day, -1) == nil)
        #expect(day("9999-12-31").adding(.day, 1) == nil)
        let last = subscription("9999-12-31", interval: .yearly, reminder: .oneWeek)
        #expect(SubscriptionPayment.inMonth(day("9999-12-01"), subscriptions: [last]).map(\.day) == [last.firstPayment])
        #expect(SubscriptionReminder.queue([last], from: day("9999-12-01"), limit: 48).count == 1)
        #expect(subscription("9999-01-01", interval: .yearly).nextPayment(from: day("9999-02-01")) == nil)
        let json = try JSONEncoder().encode(last)
        #expect(String(decoding: json, as: UTF8.self).contains("9999-12-31"))
        #expect(try JSONDecoder().decode(Subscription.self, from: json) == last)
    }

    @Test func decimalInputIsStrictAndAcceptsRussianSeparators() {
        for text in ["1234.50", " 1234,5 ", "1 234,50", "1\u{a0}234,50", "1\u{202f}234,50"] {
            #expect(Subscription.parseAmount(text) == 1234.5)
        }
        #expect(Subscription.parseAmount("0,0001") == Decimal(string: "0.0001"))
        for text in ["", "-1", "0", "12.3.4", "12,3 USD", "12,34.56", "1e3", "1 2", "NaN", "3,45678", "1000000000000"] {
            #expect(Subscription.parseAmount(text) == nil)
        }
        let rubles = Subscription.money(1234.50, "RUB", locale: Locale(identifier: "ru_RU"))
        #expect(rubles.contains("234,50") && rubles.contains("RUB"))
    }

    @Test func remindersObserveLocalTimeAndSkipExpiredLeadTimes() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let early = try Date("2024-03-10T12:59:00Z", strategy: .iso8601)
        #expect(BillingDay(local: early, timeZone: zone) == day("2024-03-10"))
        #expect(SubscriptionReminder.firstDay(after: early, timeZone: zone) == day("2024-03-10"))
        #expect(SubscriptionReminder.firstDay(after: early.addingTimeInterval(60), timeZone: zone) == day("2024-03-11"))
        let item = subscription("2024-03-11", reminder: .oneDay)
        let next = try #require(SubscriptionReminder(item, from: day("2024-03-11")))
        #expect(next.day == day("2024-04-10"))
        #expect(next.payment.day == day("2024-04-11"))
        let trigger = try #require(next.request.trigger as? UNCalendarNotificationTrigger)
        #expect(!trigger.repeats)
        #expect(trigger.dateComponents.day == 10 && trigger.dateComponents.month == 4)
        #expect(trigger.dateComponents.hour == 9 && trigger.dateComponents.minute == 0)
        #expect(next.request.content.threadIdentifier == "toolsy:subscriptions")
        #expect(next.request.content.body.contains("USD"))
    }

    @Test func remindersInterleaveDifferentIntervalsInDeliveryOrder() {
        var stopped = subscription("2024-02-02", reminder: .oneDay)
        stopped.isPaused = true
        let items = [subscription("2024-02-07", interval: .weekly, reminder: .sameDay),
                     subscription("2024-02-10", reminder: .oneWeek), subscription(), stopped]
        let queue = SubscriptionReminder.queue(items, from: day("2024-02-01"), limit: 6)
        #expect(queue.map(\.day) == ["2024-02-03", "2024-02-07", "2024-02-14", "2024-02-21", "2024-02-28", "2024-03-03"].map(day))
        #expect(Set(queue.map { $0.request.identifier }).count == 6)
    }

    @Test func notificationTriggerFiresAtNineLocalTimeOnTheReminderDate() throws {
        let today = BillingDay(local: .now)
        let due = try #require(today.adding(.day, 8))
        let reminder = try #require(SubscriptionReminder(subscription(due.rawValue, reminder: .oneWeek), from: today))
        let trigger = try #require(reminder.request.trigger as? UNCalendarNotificationTrigger)
        let fires = try #require(trigger.nextTriggerDate())
        let local = Calendar(identifier: .gregorian).dateComponents(in: .current, from: fires)
        #expect(local.hour == 9 && local.minute == 0)
        #expect(BillingDay(local: fires) == today.adding(.day, 1))
        #expect(SubscriptionReminder.paymentDay(for: reminder.request.identifier) == due)
    }
}

private final class SubscriptionCenter: @MainActor SubscriptionNotificationCenter {
    var status: UNAuthorizationStatus = .notDetermined
    var prompts = 0
    var duringPrompt: (() throws -> Void)?
    var fail = false
    var pending: [String: UNNotificationRequest] = [:]

    func authorizationStatus() async -> UNAuthorizationStatus { status }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        prompts += 1
        try duringPrompt?()
        status = .authorized
        return true
    }

    func add(_ request: UNNotificationRequest) async throws {
        if fail { throw CocoaError(.fileWriteUnknown) }
        pending[request.identifier] = request
    }

    func pendingNotificationRequests() async -> [UNNotificationRequest] { Array(pending.values) }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        for id in identifiers { pending[id] = nil }
    }
}

struct SubscriptionStoreTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ToolsySubscriptions-\(UUID())", directoryHint: .isDirectory)
    private var file: URL { root.appending(path: "Subscriptions.json") }

    @Test func keepsSubscriptionDataOwnerOnlyAcrossEdits() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SubscriptionStore(file: file, notificationsEnabled: false)
        var item = subscription()
        for value in [10, 11] {
            item.amount = Decimal(value)
            try store.save(item)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
        }
    }

    @Test func aRecordedChargeSurvivesEditsAndPausesWithoutBeingCountedTwice() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let store = SubscriptionStore(file: file, center: nil, now: { now })
        var plan = subscription(store.today.rawValue, reminder: .sameDay)
        try store.save(plan)
        let due = try #require(store.upcoming(1).first)
        try store.setPaid(true, for: due)
        try store.setPaid(true, for: due)
        #expect(store.upcoming(1).first?.day == store.today.adding(.month, 1))
        let queue = SubscriptionReminder.queue(store.subscriptions, from: store.today, limit: 1)
        #expect(queue.first?.day == store.today.adding(.month, 1))

        plan.name = "Cloud Plus"
        plan.amount = 580
        plan.currency = "RUB"
        try store.save(plan)
        let month = SubscriptionPayment.inMonth(store.today.month, subscriptions: store.subscriptions)
        #expect(month.count == 1)
        #expect(SubscriptionPayment.totals(month) == ["USD": Decimal(299) / 100])
        #expect(month.first?.name == "Cloud")
        #expect(store.upcoming(1).first?.currency == "RUB")
        plan.isPaused = true
        try store.save(plan)

        let again = SubscriptionStore(file: file, center: nil, now: { now })
        let recorded = try #require(SubscriptionPayment.inMonth(again.today.month, subscriptions: again.subscriptions).first)
        #expect(recorded.charge != nil && recorded.name == "Cloud")
        #expect(again.upcoming(1).isEmpty)
        try again.setPaid(false, for: recorded)
        #expect(SubscriptionPayment.inMonth(again.today.month, subscriptions: again.subscriptions).isEmpty)
        plan.isPaused = false
        try again.save(plan)
        #expect(again.upcoming(1).first?.day == store.today)
    }

    @Test func onlyAScheduledPaymentThroughTodayCanBeRecorded() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SubscriptionStore(file: file, notificationsEnabled: false)
        let plan = subscription(store.today.rawValue)
        try store.save(plan)
        let future = try #require(store.upcoming(2).last)
        #expect(throws: (any Error).self) { try store.setPaid(true, for: future) }
        let unscheduled = SubscriptionPayment(subscription: plan, day: try #require(store.today.adding(.day, -1)))
        #expect(throws: (any Error).self) { try store.setPaid(true, for: unscheduled) }
        #expect(store.subscriptions == [plan])
    }

    @Test func createsEditsPausesAndDeletesAcrossRestarts() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SubscriptionStore(file: file, notificationsEnabled: false)
        #expect(store.subscriptions.isEmpty && store.readError == nil)
        var item = subscription(reminder: .oneDay)
        try store.save(item)
        #expect(store.reminderWarning != nil)
        item.name = String(repeating: "Длинное имя ", count: 60)
        item.amount = try #require(Subscription.parseAmount("1 299,95"))
        item.isPaused = true
        try store.save(item)
        let reopened = SubscriptionStore(file: file, notificationsEnabled: false)
        #expect(reopened.subscriptions == [item])
        #expect(reopened.upcoming(3).isEmpty)
        try reopened.delete(item)
        #expect(SubscriptionStore(file: file, notificationsEnabled: false).subscriptions.isEmpty)
    }

    @Test func rejectsDamagedNewerDuplicateAndExternallyChangedFiles() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let item = subscription()
        let entry = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        for text in ["broken", #"{"version":2,"subscriptions":[]}"#, #"{"version":1,"subscriptions":[\#(entry),\#(entry)]}"#,
                     #"{"version":1,"subscriptions":[\#(entry)]}"#.replacing("2024-01-31", with: "2024-02-31")] {
            let bytes = Data(text.utf8)
            try bytes.write(to: file)
            let store = SubscriptionStore(file: file, notificationsEnabled: false)
            #expect(store.readError != nil)
            #expect(throws: CocoaError.self) { try store.save(item) }
            #expect(try Data(contentsOf: file) == bytes)
        }
        try Data(#"{"version":1,"subscriptions":[]}"#.utf8).write(to: file)
        let store = SubscriptionStore(file: file, notificationsEnabled: false)
        try store.save(item)
        try Data("external".utf8).write(to: file)
        #expect(throws: CocoaError.self) { try store.delete(item) }
        #expect(store.subscriptions == [item])
        #expect(try String(contentsOf: file, encoding: .utf8) == "external")
    }

    @Test func failedWriteDoesNotPublishTheEdit() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SubscriptionStore(file: file, notificationsEnabled: false)
        try Data("a file in the way".utf8).write(to: root)
        #expect(throws: (any Error).self) { try store.save(subscription()) }
        #expect(store.subscriptions.isEmpty)
    }

    @Test func permissionIsNotAskedAtLaunchAndEditsDuringThePromptWin() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let item = subscription(reminder: .sameDay)
        try SubscriptionStore(file: file, notificationsEnabled: false).save(item)
        let center = SubscriptionCenter()
        let store = SubscriptionStore(file: file, center: center)
        await store.refresh()?.value
        #expect(center.prompts == 0 && center.pending.isEmpty && store.reminderWarning != nil)
        center.duringPrompt = { [weak store] in try store?.delete(item) }
        await store.refresh(asking: true)?.value
        #expect(center.prompts == 1 && store.subscriptions.isEmpty)
        #expect(center.pending.isEmpty && store.reminderWarning == nil)
    }

    @Test func remindersAreReconciledWithoutTouchingOtherTopics() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let center = SubscriptionCenter()
        let other = UNNotificationRequest(identifier: "other", content: UNMutableNotificationContent(), trigger: nil)
        center.pending[other.identifier] = other
        var now = day("2024-02-01").date
        let store = SubscriptionStore(file: file, center: center, now: { now })
        await store.refresh()?.value
        #expect(center.prompts == 0 && center.pending.count == 1)
        var item = subscription(reminder: .sameDay)
        try store.save(item)
        await store.refresh()?.value
        #expect(center.prompts == 1 && center.pending.count == SubscriptionReminder.capacity + 1)
        item.name = "Updated"
        try store.save(item)
        await store.refresh()?.value
        #expect(center.pending.values.filter { $0.content.title == "Updated" }.count == SubscriptionReminder.capacity)
        let before = store.today
        now = day("2024-03-01").date
        await store.refresh()?.value
        #expect(store.today > before)
        #expect(!center.pending.keys.contains { $0.hasSuffix("2024-02-29") })
        item.isPaused = true
        try store.save(item)
        await store.refresh()?.value
        #expect(Array(center.pending.keys) == ["other"])
        item.isPaused = false
        center.status = .denied
        try store.save(item)
        await store.refresh()?.value
        #expect(store.reminderWarning != nil && center.prompts == 1)
        center.status = .authorized
        center.fail = true
        await store.refresh()?.value
        #expect(store.reminderWarning != nil && center.pending.count == 1)
        center.fail = false
        await store.refresh()?.value
        #expect(store.reminderWarning == nil && center.pending.count > 1)
        try store.delete(item)
        await store.refresh()?.value
        #expect(Array(center.pending.keys) == ["other"])
    }
}

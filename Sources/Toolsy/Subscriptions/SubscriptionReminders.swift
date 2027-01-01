import Foundation
import UserNotifications

protocol SubscriptionNotificationCenter: UserNotificationCenter {
    func pendingNotificationRequests() async -> [UNNotificationRequest]
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
}

extension UNUserNotificationCenter: SubscriptionNotificationCenter {}

struct SubscriptionReminder {
    static let thread = "toolsy:subscriptions"
    static let hour = 9
    // Notification Centre limits pending requests. Keep the nearest occurrences, refilling on each new day.
    static let capacity = 48

    let payment: SubscriptionPayment
    let day: BillingDay

    /// A notification may be opened days after delivery. Open the payment date, even across months.
    static func paymentDay(for identifier: String) -> BillingDay? {
        let prefix = thread + ":"
        guard identifier.hasPrefix(prefix) else { return nil }
        let parts = identifier.dropFirst(prefix.count).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil else { return nil }
        return BillingDay(rawValue: String(parts[1]))
    }

    init?(_ item: Subscription, from day: BillingDay) {
        guard let lead = item.reminder.daysBefore, let start = day.adding(.day, lead),
              let due = item.nextPayment(from: start), let reminder = due.adding(.day, -lead) else { return nil }
        self.day = reminder
        payment = SubscriptionPayment(subscription: item, day: due)
    }

    static func firstDay(after now: Date, timeZone: TimeZone = .current) -> BillingDay? {
        let today = BillingDay(local: now, timeZone: timeZone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.component(.hour, from: now) < hour ? today : today.adding(.day, 1)
    }

    static func queue(_ subscriptions: [Subscription], from start: BillingDay, limit: Int) -> [Self] {
        var next = subscriptions.compactMap { Self($0, from: start) }
        var reminders: [Self] = []
        while reminders.count < limit, let index = next.indices.min(by: { next[$0].day < next[$1].day }) {
            let first = next[index]
            reminders.append(first)
            if let tomorrow = first.day.adding(.day, 1), let following = Self(first.payment.subscription, from: tomorrow) {
                next[index] = following
            } else {
                next.remove(at: index)
            }
        }
        return reminders
    }

    var request: UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.threadIdentifier = Self.thread
        content.title = payment.subscription.name
        content.body = String(localized: "Payment of \(payment.subscription.price) on \(payment.day.title).")
        var components = BillingDay.calendar.dateComponents([.year, .month, .day], from: day.date)
        components.calendar = Calendar(identifier: .gregorian)
        components.hour = Self.hour
        components.minute = 0
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        return UNNotificationRequest(identifier: "\(Self.thread):\(payment.id)", content: content, trigger: trigger)
    }

    /// nil means all reminders due for scheduling were accepted. Only a user action may bring up the permission prompt.
    static func refresh(_ items: [Subscription], center: any SubscriptionNotificationCenter,
                        asking: Bool, now: () -> Date) async -> String? {
        let pending = await center.pendingNotificationRequests().filter { $0.content.threadIdentifier == thread }
        let enabled = items.filter { !$0.isPaused && $0.reminder != .off }
        guard !enabled.isEmpty else {
            if !pending.isEmpty { center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier)) }
            return nil
        }
        do {
            let allowed: Bool
            switch await center.authorizationStatus() {
            case .authorized, .provisional:
                allowed = true
            case .notDetermined where asking:
                allowed = try await center.requestAuthorization(options: [.alert])
            case .notDetermined:
                return String(localized: "Allow notifications to receive payment reminders.")
            default:
                allowed = false
            }
            guard allowed else {
                if !pending.isEmpty { center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier)) }
                return String(localized: "Toolsy may not show notifications. Allow them in System Settings → Notifications.")
            }
            guard let start = firstDay(after: now()) else { return nil }
            let plan = queue(enabled, from: start, limit: capacity + 1)
            let requests = plan.prefix(capacity).map(\.request)
            let identifiers = Set(requests.map(\.identifier))
            let obsolete = pending.map(\.identifier).filter { !identifiers.contains($0) }
            if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: obsolete) }
            var errorMessage: String?
            for request in requests {
                if let existing = pending.first(where: { $0.identifier == request.identifier }),
                   existing.trigger == request.trigger, existing.content == request.content { continue }
                do {
                    try await center.add(request)
                } catch {
                    // An unsuccessful replacement must not leave a reminder with the old amount or date.
                    center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
                    errorMessage = String(localized: "Couldn’t schedule a payment reminder. \(error.localizedDescription)")
                }
            }
            if plan.count > capacity && plan[capacity].day == start {
                return String(localized: "Too many reminders on the same day. Some payments won’t have a reminder.")
            }
            return errorMessage
        } catch {
            return String(localized: "Couldn’t request notification permission. \(error.localizedDescription)")
        }
    }
}

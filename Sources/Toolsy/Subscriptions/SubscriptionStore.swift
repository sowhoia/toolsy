import AppKit
import Observation
import System
import UserNotifications

@Observable @MainActor
final class SubscriptionStore {
    private struct Saved: Codable {
        let version: Int
        let subscriptions: [Subscription]
    }

    private(set) var subscriptions: [Subscription] = []
    private(set) var today: BillingDay
    private(set) var readError: String?
    private(set) var reminderWarning: String?

    private let file: URL
    private let center: (any SubscriptionNotificationCenter)?
    private let now: () -> Date
    private let wake = WakeSource()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var diskImage: Data?
    @ObservationIgnored private var scheduling: Task<Void, Never>?
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var shouldAsk = false

    convenience init(file: URL, notificationsEnabled: Bool) {
        // Even asking for the system centre is unsafe in a bare executable and forbidden on scratch data.
        let enabled = notificationsEnabled && Bundle.main.bundleIdentifier != nil
        self.init(file: file, center: enabled ? UNUserNotificationCenter.current() : nil)
    }

    init(file: URL, center: (any SubscriptionNotificationCenter)?, now: @escaping () -> Date = { .now }) {
        self.file = file
        self.center = center
        self.now = now
        today = BillingDay(local: now())
        load()
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func start() {
        guard observers.isEmpty else { return }
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
                     NSApplication.didBecomeActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.refresh() }
            })
        }
        _ = wake.start { [weak self] _ in self?.refresh() }
        refresh()
    }

    var canSchedule: Bool { center != nil }

    func upcoming(_ count: Int) -> [SubscriptionPayment] {
        SubscriptionPayment.upcoming(subscriptions, from: today, limit: count)
    }

    func save(_ item: Subscription) throws {
        var changed = subscriptions
        if let index = changed.firstIndex(where: { $0.id == item.id }) {
            let recorded = changed[index].charges
            changed[index] = item
            changed[index].charges = recorded
        } else {
            changed.append(item)
        }
        try write(changed)
        refresh(asking: !item.isPaused && item.reminder != .off)
    }

    private struct UnavailablePayment: LocalizedError {
        var errorDescription: String? { String(localized: "Choose a scheduled payment for today or an earlier date.") }
    }

    func setPaid(_ paid: Bool, for payment: SubscriptionPayment) throws {
        guard let index = subscriptions.firstIndex(where: { $0.id == payment.subscription.id }) else {
            throw UnavailablePayment()
        }
        var changed = subscriptions
        let item = changed[index]
        var charges = item.charges ?? []
        guard charges.contains(where: { $0.day == payment.day }) != paid else { return }
        if paid {
            guard payment.day <= today, item.nextPayment(from: payment.day) == payment.day else {
                throw UnavailablePayment()
            }
            charges.append(.init(day: payment.day, name: item.name, amount: item.amount, currency: item.currency))
        } else {
            charges.removeAll { $0.day == payment.day }
        }
        changed[index].charges = charges.isEmpty ? nil : charges
        try write(changed)
        refresh()
    }

    func delete(_ item: Subscription) throws {
        try write(subscriptions.filter { $0.id != item.id })
        refresh()
    }

    func retryLoading() {
        load()
        refresh()
    }

    /// Permission prompts and system calls can outlive an edit. Finish one pass before applying the newest state.
    @discardableResult
    func refresh(asking: Bool = false) -> Task<Void, Never>? {
        let day = BillingDay(local: now())
        if today != day { today = day }
        guard readError == nil else { return nil }
        guard let center else {
            reminderWarning = subscriptions.contains { !$0.isPaused && $0.reminder != .off }
                ? String(localized: "Payment reminders are disabled in this session.") : nil
            return nil
        }
        needsRefresh = true
        shouldAsk = shouldAsk || asking
        if let scheduling { return scheduling }
        let task = Task {
            while needsRefresh {
                let ask = shouldAsk
                shouldAsk = false
                needsRefresh = false
                let warning = await SubscriptionReminder.refresh(subscriptions, center: center, asking: ask, now: now)
                if !needsRefresh { reminderWarning = warning }
            }
            scheduling = nil
        }
        scheduling = task
        return task
    }

    // MARK: File

    private func contents() throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func load() {
        do {
            let data = try contents()
            let saved = try data.map { try JSONDecoder().decode(Saved.self, from: $0) }
            if let saved {
                guard saved.version == 1, saved.subscriptions.allSatisfy(\.isValid),
                      Set(saved.subscriptions.map(\.id)).count == saved.subscriptions.count else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            subscriptions = saved?.subscriptions ?? []
            diskImage = data
            readError = nil
        } catch {
            readError = String(localized: "Couldn’t read \(file.lastPathComponent). The file was left unchanged. \(error.localizedDescription)")
        }
    }

    /// Only publish an edit to the calendar and Notification Centre once it is safely on disk.
    private func write(_ items: [Subscription]) throws {
        guard readError == nil, items.allSatisfy(\.isValid) else { throw CocoaError(.fileReadCorruptFile) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Saved(version: 1, subscriptions: items))
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Create the replacement owner-only before writing any names, prices or charge dates.
        let temporary = folder.appending(path: ".\(UUID()).tmp").path(percentEncoded: false)
        let writer = try FileDescriptor.open(FilePath(temporary), .writeOnly,
                                             options: [.create, .exclusiveCreate, .noFollow, .closeOnExec],
                                             permissions: .ownerReadWrite)
        do {
            try writer.closeAfter { _ = try writer.writeAll(data) }
            guard try contents() == diskImage else {
                readError = String(localized: "The subscriptions file changed on disk. Reload it before making changes.")
                throw CocoaError(.fileWriteFileExists)
            }
            guard rename(temporary, file.path(percentEncoded: false)) == 0 else { throw Errno.last }
        } catch {
            unlink(temporary)
            throw error
        }
        diskImage = data
        subscriptions = items
    }
}

import Foundation
import Observation
import os
import ToolsyShared

private let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "overload")

/// Overload protection: while far more work queues than the Mac can do, the heaviest programs in the background are slowed
/// down, and brought back by itself. Off until the user switches it on, and while it is off nothing runs.
///
/// It watches only while somebody is at the Mac: unattended work may use all of it. Two numbers are read about every ten
/// seconds; only an overload, or something slowed down, makes it look at the programs. What follows is `OverloadPolicy`'s
/// decision: this class reads, asks and acts.
@Observable
final class OverloadGuard {
    enum Status: Equatable {
        case off
        /// Nothing has to give way.
        case watching
        /// These have been slowed down, the longest first, and something has been without a break since then.
        case easing(since: Date, programs: [SlowedProgram])
    }

    /// Somebody is at the Mac, protection is on and Toolsy runs.
    @ObservationIgnored private(set) var isWatching = false
    private var easingSince: Date?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let slowing: any ProcessSlowing
    @ObservationIgnored private let sensor: any LoadSensing
    @ObservationIgnored private let activity: AppActivity
    @ObservationIgnored private let interval: TimeInterval
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let askToNotify: () -> Void
    @ObservationIgnored private let notify: (_ title: String, _ body: String) -> Void
    @ObservationIgnored private var policy: OverloadPolicy
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var isSampling = false
    @ObservationIgnored private var timer: Timer?
    /// Changes whenever watching starts or ends: a check that was waiting for its sample meanwhile is void.
    @ObservationIgnored private var watch = 0

    /// `askToNotify` asks for permission to show notifications if the user never answered; `notify` shows one.
    init(settings: AppSettings, slowing: any ProcessSlowing, sensor: any LoadSensing, activity: AppActivity,
         cores: Int = ProcessInfo.processInfo.activeProcessorCount, interval: TimeInterval = 10,
         now: @escaping () -> Date = { .now },
         askToNotify: @escaping () -> Void, notify: @escaping (_ title: String, _ body: String) -> Void) {
        self.settings = settings
        self.slowing = slowing
        self.sensor = sensor
        self.activity = activity
        self.interval = interval
        self.now = now
        self.askToNotify = askToNotify
        self.notify = notify
        policy = OverloadPolicy(cores: cores)
        activity.addPresenceHandler { [weak self] _ in self?.follow() }
    }

    isolated deinit {
        timer?.invalidate()
    }

    // MARK: For the page

    var isOn: Bool { settings.overloadProtection }

    var status: Status {
        guard isOn else { return .off }
        let programs = slowing.slowed.filter { $0.reason == .overload }
        guard let easingSince, !programs.isEmpty else { return .watching }
        return .easing(since: easingSince, programs: programs)
    }

    /// Switching it off brings back at once what it has slowed down.
    func set(on: Bool) {
        settings.overloadProtection = on
        if on { askToNotify() }
        follow()
    }

    /// The programs it never slows down.
    var protected: [ProtectedProgram] { settings.neverSlowDown }

    /// “Never slow this down”: the program is left alone from now on, and brought back if the protection has slowed it down.
    /// Slowing it down by hand stays possible.
    func protect(_ id: ProcessGroup.ID, name: String) {
        if !protected.contains(where: { $0.id == id }) {
            settings.neverSlowDown.append(ProtectedProgram(id: id, name: name))
        }
        if slowing.slowed.contains(where: { $0.id == id && $0.reason == .overload }) { slowing.restore(id) }
    }

    func unprotect(_ id: ProcessGroup.ID) {
        settings.neverSlowDown.removeAll { $0.id == id }
    }

    // MARK: Watching

    func start() {
        isRunning = true
        follow()
    }

    /// For quitting: brings back what is slowed down, and rests.
    func stop() {
        isRunning = false
        follow()
    }

    /// Watches while it is wanted. Whenever that begins or ends, whatever the protection has slowed down is brought back.
    private func follow() {
        let wanted = isRunning && isOn && activity.presentSince != nil
        guard wanted != isWatching else { return }
        isWatching = wanted
        watch += 1
        timer?.invalidate()
        timer = nil
        isSampling = false
        policy.pause()
        for program in slowing.slowed where program.reason == .overload { slowing.restore(program.id) }
        if wanted {
            _ = sensor.vitals(startingOver: true)
            schedule()
        }
    }

    private func schedule() {
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAndGoOn() }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func checkAndGoOn() {
        let watch = watch
        Task { [weak self] in
            await self?.check()
            guard let self, self.watch == watch else { return }
            self.schedule()
        }
    }

    /// Looks at the Mac once, and does what follows from it.
    func check() async {
        guard isWatching, let vitals = sensor.vitals(startingOver: false) else { return }
        let watch = watch
        var sample: LoadSample?
        if policy.wantsPrograms(at: vitals) {
            sample = await sensor.sample(startingOver: !isSampling)
            guard self.watch == watch else { return }
            isSampling = true
        } else {
            isSampling = false
        }
        if let sample { slowing.follow(sample.groups) }
        let reading = OverloadPolicy.Reading(time: now(), vitals: vitals, programs: sample?.programs, slowed: slowing.slowed,
                                             neverSlowDown: Set(protected.map(\.id)))
        carry(out: policy.step(reading), in: sample?.groups ?? [], at: vitals)
        if easingSince != policy.easingSince { easingSince = policy.easingSince }
    }

    private func carry(out step: OverloadPolicy.Step, in groups: [ProcessGroup], at vitals: OverloadPolicy.Vitals) {
        guard step != OverloadPolicy.Step() else { return }
        for id in step.restore { slowing.restore(id) }
        let groups = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for group in step.slowAgain.compactMap({ groups[$0] }) { slowing.slowDown(group, because: .overload) }
        var names: [String] = []
        for id in step.slowDown {
            if let group = groups[id], slowing.slowDown(group, because: .overload) {
                names.append(group.name)
            } else {
                policy.noteRefusal(of: id)
            }
        }
        logger.notice("""
            load \(vitals.load, format: .fixed(precision: 1), privacy: .public) on \(self.policy.cores, privacy: .public) cores: \
            \(names.count, privacy: .public) of \(step.slowDown.count, privacy: .public) slowed down \
            (\(names.joined(separator: ", "))), \(step.slowAgain.count, privacy: .public) again, \
            \(step.restore.count, privacy: .public) restored
            """)
        if !names.isEmpty, policy.notifies(at: now()) {
            let notification = Self.notification(for: names)
            notify(notification.title, notification.body)
        }
    }

    /// What tells the user that programs have just been slowed down: the first three by name.
    static func notification(for names: [String]) -> (title: String, body: String) {
        let list = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? "…" : "")
        return (String(localized: "The Mac is overloaded"),
                String(localized: "Slowed down until it catches up: \(list). Toolsy brings back full speed by itself."))
    }
}

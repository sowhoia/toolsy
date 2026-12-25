import Foundation
import Observation

/// Quits the apps the user picked, one after the other, and tells what that came to: how far memory use fell, measured as
/// `MemoryOptimizer` measures it, and which apps are still open, because they ask about a document or declined.
///
/// There is one for the whole run, unlike the state of a page. An app that asks about a document can come to the front,
/// which closes the panel; the others have to be asked all the same, and the result is there when the page opens again.
@Observable
final class AppQuitting {
    enum Phase: Equatable {
        case idle
        /// Waits for this app, the `number`th of `count`.
        case quitting(String, number: Int, count: Int)
        /// All have been asked, and memory use settles.
        case measuring
        /// Shown for `MemoryOptimizer.resultLifetime` from when the page has it on screen, then back to idle.
        case finished(Result)
    }

    struct Result: Equatable {
        /// By name, in the order they were asked.
        var quit: [String]
        var stillOpen: [String]
        /// "Memory used" just before the first was asked; nil when it could not be read.
        var usedBefore: UInt64?
        /// The same once the last had quit and memory had settled.
        var usedAfter: UInt64?

        /// The fall of memory use, never negative.
        var freed: UInt64 {
            guard let usedBefore, let usedAfter, usedBefore > usedAfter else { return 0 }
            return usedBefore - usedAfter
        }
    }

    static let shared = AppQuitting()

    /// How long one app has to quit before the next is asked. One that is still open then asks about a document, or takes long.
    static let patience: Duration = .seconds(5)

    private(set) var phase: Phase = .idle
    /// The apps that are to quit and have not been waited for yet.
    private(set) var pending: Set<ProcessGroup.ID> = []
    /// The main processes of the apps that have quit, so that they leave the page before the next sample misses them.
    private(set) var ended: Set<ProcessKey> = []

    @ObservationIgnored private var queue: [ProcessGroup] = []
    @ObservationIgnored private var asked: [ProcessGroup] = []
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private let readMemory: () -> MemoryReading?
    @ObservationIgnored private let clock: any Clock<Duration>

    init(readMemory: @escaping () -> MemoryReading? = MemoryReading.read, clock: any Clock<Duration> = ContinuousClock()) {
        self.readMemory = readMemory
        self.clock = clock
    }

    var isBusy: Bool {
        switch phase {
        case .quitting, .measuring: true
        case .idle, .finished: false
        }
    }

    /// Asks `apps` to quit, as their own menus do, after those that are being asked already. For when the user has confirmed.
    func quit(_ apps: [ProcessGroup], through control: ProcessControl) {
        let new = apps.filter { !pending.contains($0.id) }
        guard let first = new.first else { return }
        pending.formUnion(new.map(\.id))
        queue += new
        guard work == nil else { return }
        stopExpiry()
        asked = []
        phase = .quitting(first.name, number: 1, count: queue.count)
        work = Task {
            await run(through: control)
            work = nil
        }
    }

    /// Takes a finished result away before its time is over.
    func dismissResult() {
        guard !isBusy else { return }
        stopExpiry()
        phase = .idle
    }

    /// For each new sample while the page is on screen: lets the time of a result begin, and looks again at the apps that
    /// were still open, which the user may have answered.
    func refresh(through control: ProcessControl) {
        guard case .finished(var result) = phase else { return }
        startExpiry()
        guard !result.stillOpen.isEmpty else { return }
        let open = asked.filter { Self.isOpen($0, control.calls) }
        guard open.count < result.stillOpen.count else { return }
        noteEnded(control.calls)
        result.stillOpen = open.map(\.name)
        result.quit = asked.filter { app in !open.contains { $0.id == app.id } }.map(\.name)
        result.usedAfter = readMemory()?.used ?? result.usedAfter
        phase = .finished(result)
    }

    private func run(through control: ProcessControl) async {
        let usedBefore = readMemory()?.used
        repeat {
            while !queue.isEmpty {
                let app = queue.removeFirst()
                asked.append(app)
                phase = .quitting(app.name, number: asked.count, count: asked.count + queue.count)
                // When it cannot be asked it has quit by itself, or is found still open below.
                if control.quit(app), let pid = app.applicationPID {
                    await control.calls.waitForExit(of: pid, within: Self.patience)
                }
                noteEnded(control.calls)
                pending.remove(app.id)
            }
            phase = .measuring
            // Nothing cancels this task, so the sleep runs to its end.
            try? await clock.sleep(for: MemoryOptimizer.settleTime)
        } while !queue.isEmpty
        let open = asked.filter { Self.isOpen($0, control.calls) }
        noteEnded(control.calls)
        show(Result(quit: asked.filter { app in !open.contains { $0.id == app.id } }.map(\.name), stillOpen: open.map(\.name),
                    usedBefore: usedBefore, usedAfter: readMemory()?.used))
    }

    /// Shows what quitting came to, until its time is over or the user puts it away.
    func show(_ result: Result) {
        phase = .finished(result)
    }

    private func stopExpiry() {
        expiry?.cancel()
        expiry = nil
    }

    private func startExpiry() {
        guard expiry == nil else { return }
        expiry = Task { [clock] in
            do {
                try await clock.sleep(for: MemoryOptimizer.resultLifetime)
            } catch {
                return  // dismissed, or apps are quit again
            }
            if case .finished = phase { phase = .idle }
        }
    }

    private func noteEnded(_ calls: any ProcessCalls) {
        ended.formUnion(asked.filter { !Self.isOpen($0, calls) }.compactMap(\.applicationKey))
    }

    private static func isOpen(_ app: ProcessGroup, _ calls: any ProcessCalls) -> Bool {
        guard let key = app.applicationKey else { return false }
        return calls.process(key.pid)?.key == key
    }
}

extension ProcessGroup {
    /// The process of its running application, which no other process shares even when the pid is given away.
    var applicationKey: ProcessKey? {
        members.first { $0.key.pid == applicationPID }?.key
    }
}

extension OptimizationMessage {
    /// What quitting apps is doing or came to, in the words of freeing memory; nil when there is nothing to tell.
    init?(quitting phase: AppQuitting.Phase, total: UInt64) {
        switch phase {
        case .idle:
            return nil
        case .quitting(let name, let number, let count):
            self.init(.working, String(localized: "Quitting “\(name)”…"),
                      detail: count > 1 ? String(localized: "\(number.formatted()) of \(count.formatted())") : nil)
        case .measuring:
            self.init(.working, String(localized: "Measuring memory use…"))
        case .finished(let result):
            // With every app still open, a fall is none of this one's doing.
            let isNoticeable = !result.quit.isEmpty && result.freed >= Self.noticeable(total: total)
            let freed = isNoticeable ? String(localized: "\(Format.memory(result.freed)) freed") : nil
            var used = String(localized: "Toolsy couldn’t read the memory usage.")
            if let before = result.usedBefore, let after = result.usedAfter {
                used = String(localized: "Memory used: \(Format.memory(before)) → \(Format.memory(after))")
            }
            if !result.stillOpen.isEmpty {
                let reason = String(localized: "An app may ask about unsaved changes first, or take a while to quit.")
                let lines = [reason, freed, result.quit.isEmpty ? nil : used]
                self.init(.partial, String(localized: "Still open: \(Format.names(result.stillOpen))"),
                          detail: lines.compactMap(\.self).joined(separator: "\n"))
            } else if let freed {
                self.init(.freed, freed, detail: used)
            } else {
                self.init(.nothingFreed, String(localized: "Quit, but memory use is about the same"), detail: used)
            }
        }
    }
}

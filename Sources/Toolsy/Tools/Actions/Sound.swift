import Foundation
import Observation

nonisolated enum SoundDirection: String, Sendable {
    case output, input

    var title: String {
        self == .output ? String(localized: "Output") : String(localized: "Input")
    }

    var levelTitle: String {
        self == .output ? String(localized: "Volume") : String(localized: "Input level")
    }
}

nonisolated struct SoundDevice: Identifiable, Equatable, Sendable {
    let id: UInt32
    let name: String
    let symbol: String
    /// Nil means there is no such control, as on a display which has volume buttons of its own.
    var level: Double?
    var muted: Bool?
    var selectable = true

    var percent: String? { level.map { "\(Int(($0 * 100).rounded()))%" } }
}

nonisolated struct SoundState: Equatable, Sendable {
    var outputs: [SoundDevice] = []
    var inputs: [SoundDevice] = []
    var output: UInt32?
    var input: UInt32?
    var inputsComplete = true

    func devices(_ direction: SoundDirection) -> [SoundDevice] {
        direction == .output ? outputs : inputs.filter(\.selectable)
    }

    func selected(_ direction: SoundDirection) -> SoundDevice? {
        devices(direction).first { $0.id == (direction == .output ? output : input) }
    }

    /// A mixed group is live. One click must silence it, never accidentally open the other microphones.
    var microphoneOn: Bool? {
        guard inputsComplete, !inputs.isEmpty, inputs.allSatisfy({ $0.muted != nil }) else { return nil }
        return inputs.contains { $0.muted == false }
    }
}

nonisolated enum SoundChange: Sendable {
    case select(UInt32)
    case level(UInt32, Double)
    case mute(UInt32, Bool)
}

protocol SoundSource: Actor {
    func read() -> SoundState
    func observe(_ changed: (@Sendable () -> Void)?)
    func change(_ change: SoundChange, on direction: SoundDirection) throws
}

@Observable
final class Sound {
    private(set) var state = SoundState()
    private(set) var error: String?
    @ObservationIgnored private let source: any SoundSource
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var pending: [(SoundDirection, SoundChange)] = []
    @ObservationIgnored private var writer: Task<Void, Never>?
    @ObservationIgnored private var stopped = false

    init(source: any SoundSource) {
        self.source = source
    }

    func observe(_ visible: Bool) {
        guard !stopped else { return }
        observing = visible
        Task { [weak self] in
            guard let self, !stopped else { return }
            if observing {
                await source.observe { [weak self] in
                    Task { @MainActor in
                        guard let self, self.observing else { return }
                        await self.refresh()
                    }
                }
                if observing { await refresh() }
            } else {
                await source.observe(nil)
            }
        }
    }

    func refresh() async {
        guard !stopped, !Task.isCancelled else { return }
        let reading = await source.read()
        if !stopped && !Task.isCancelled { state = reading }
    }

    func stop() {
        guard !stopped else { return }
        observing = false
        stopped = true
        Task { [source] in await source.observe(nil) }
        writer?.cancel()
        pending.removeAll()
    }

    func toggleMicrophone() async throws -> Bool {
        await refresh()
        try Task.checkCancellation()
        guard !stopped, let mute = state.microphoneOn else { throw ActionError.unavailable }
        var failed = false
        // A device may have disappeared since the read. Still mute all the others.
        for device in state.inputs where device.muted != mute {
            try Task.checkCancellation()
            do { try await source.change(.mute(device.id, mute), on: .input) }
            catch { failed = true }
        }
        // HAL acknowledges a write before it takes effect. A global key also works with the listeners detached.
        let deadline = ContinuousClock.now + .milliseconds(500)
        while true {
            await refresh()
            try Task.checkCancellation()
            if !failed, state.microphoneOn == !mute, state.inputs.allSatisfy({ $0.muted == mute }) { return !mute }
            guard !failed, ContinuousClock.now < deadline else {
                throw ActionError(String(localized: "Could not change all microphones. Check the inputs in Sound."))
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func change(_ change: SoundChange, on direction: SoundDirection) {
        guard !stopped else { return }
        error = nil
        if case .level(let id, let value) = change {
            guard value.isFinite else { return }
            // Coalesce drags so a slow USB device never receives a backlog of stale levels.
            if let (side, last) = pending.last, side == direction, case .level(id, _) = last {
                pending.removeLast()
            }
            pending.append((direction, .level(id, min(1, max(0, value)))))
        } else {
            pending.append((direction, change))
        }
        guard writer == nil else { return }
        writer = Task {
            defer { writer = nil }
            while !pending.isEmpty, !Task.isCancelled {
                let (side, next) = pending.removeFirst()
                await apply(next, on: side)
            }
        }
    }

    private func apply(_ change: SoundChange, on direction: SoundDirection) async {
        do { try await source.change(change, on: direction) }
        catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        await refresh()
    }
}

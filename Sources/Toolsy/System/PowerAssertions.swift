import Foundation
import IOKit.pwr_mgt

/// What the programs of the Mac ask of its power management, reduced to what that tells about them: one that plays
/// sound or keeps the display on is doing something the user hears or sees.
nonisolated struct PowerAssertions: Equatable, Sendable {
    struct Use: OptionSet, Hashable, Sendable {
        let rawValue: UInt8

        /// Plays or records sound: music, a call.
        static let audio = Use(rawValue: 1 << 0)
        /// Keeps the display on: a video, a presentation, a shared screen.
        static let display = Use(rawValue: 1 << 1)
        /// Keeps the Mac from falling asleep: a long job, a download, `caffeinate`. The user need not notice any of it.
        static let awake = Use(rawValue: 1 << 2)

        /// What the user would hear or see stutter.
        static let perceptible: Use = [.audio, .display]
    }

    /// By process. A process without a use is not listed.
    private(set) var uses: [pid_t: Use] = [:]

    /// Everything the processes of `group` do.
    func use(of group: ProcessGroup) -> Use {
        var use = group.applicationPID.flatMap { uses[$0] } ?? []
        for member in group.members {
            if let more = uses[member.key.pid] { use.formUnion(more) }
        }
        return use
    }

    // MARK: Reading

    /// What is asserted now, or nil when that cannot be read. Works without root, for the processes of every user.
    static func read() -> PowerAssertions? {
        var byProcess: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&byProcess) == kIOReturnSuccess,
              let assertions = byProcess?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        return PowerAssertions(Dictionary(assertions.map { ($0.int32Value, $1) }, uniquingKeysWith: +))
    }

    init(uses: [pid_t: Use] = [:]) {
        self.uses = uses
    }

    /// `assertions` as `IOPMCopyAssertionsByProcess` lists them, by the process that holds them.
    init(_ assertions: [pid_t: [[String: Any]]]) {
        for (holder, held) in assertions {
            for assertion in held {
                let use = Self.use(of: assertion)
                guard !use.isEmpty else { continue }
                // Sound is asserted by coreaudiod and much of what apps do by runningboardd, each on behalf of the process
                // that caused it.
                let owner = (assertion["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value ?? 0
                uses[owner > 0 ? owner : holder, default: []].formUnion(use)
            }
        }
    }

    private static func use(of assertion: [String: Any]) -> Use {
        if let level = assertion[kIOPMAssertionLevelKey] as? NSNumber, level.int32Value == kIOPMAssertionLevelOff { return [] }
        // The type is listed under the name it was asked for by, so the older names occur too: Chrome uses them.
        switch assertion[kIOPMAssertionTypeKey] as? String {
        case kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionTypeNoDisplaySleep:
            return .display
        case kIOPMAssertPreventUserIdleSystemSleep, kIOPMAssertionTypeNoIdleSleep, kIOPMAssertionTypePreventSystemSleep:
            return isAudio(assertion) ? [.awake, .audio] : .awake
        default:
            return []
        }
    }

    /// While a program plays or records, coreaudiod keeps the Mac awake on its behalf: the same type as any long job's,
    /// told apart by the devices in use ("audio-out", "audio-in") and by who holds it.
    private static func isAudio(_ assertion: [String: Any]) -> Bool {
        if assertion["Process Name"] as? String == "coreaudiod" { return true }
        return (assertion["ResourcesUsed"] as? [String])?.contains { $0.hasPrefix("audio") } == true
    }
}

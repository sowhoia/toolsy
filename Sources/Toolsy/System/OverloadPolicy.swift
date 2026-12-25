import Foundation

/// When the Mac has far more to do than it can, and which programs give way until it has caught up. A value that steps
/// on readings: `OverloadGuard` does the reading and the slowing down, so that whole episodes can be tested on made-up
/// numbers.
///
/// Everything is counted in cores. A program *wants* as many as it has threads that run or wait for one (`ProcessDemand`),
/// which is also what the load average counts. CPU use alone would point at the wrong programs: with a load of 60 on ten
/// cores, a browser got 1.8 of them and kept 2 threads waiting, while `node` got 1.2 and kept 25 waiting.
nonisolated struct OverloadPolicy: Sendable {
    typealias ID = ProcessGroup.ID

    // MARK: Limits

    /// The cores are full. Below this whatever waits gets its turn at once, whatever the load average still says.
    static let busyShare = 0.9
    /// Work wanted per core that makes an overload: half of it waits at any moment. A build runs one job per core and a
    /// few more (1.0 to 1.3), and keeps the Mac busy without making it unusable.
    static let overloaded = 2.0
    /// Work wanted per core at which nothing more has to give way, and up to which a slowed program may have its full speed
    /// back: room for an ordinary build, and so far below `overloaded` that lifting does not bring the overload back.
    static let comfortable = 1.5
    /// So many checks in a row must find the Mac overloaded before anything is done, and again before more is done: opening
    /// a few apps at once is over sooner, and what a step has eased shows in the next checks.
    static let checksToAct = 2
    /// A program that wants less than this share of all the work, or less than one core, is not worth slowing down: it would
    /// take many of them to make a difference.
    static let worthwhileShare = 0.1
    /// So much of the work has to give way that everything else runs a quarter faster at least. Where what makes the overload
    /// may not be touched, slowing down the rest would be noticed only in the rest.
    static let worthwhileRelief = 0.2
    /// A slowed program that wants less than this many cores needs no holding back any more.
    static let calm = 0.5
    /// How long a program must have been calm, or have had room, before it is brought back.
    static let patience: TimeInterval = 30
    /// Each time a program that was brought back has to be slowed down again within `relapse`, it waits twice as long for
    /// the next time, up to this: a program going back and forth is worse than one that stays slow.
    static let longestPatience: TimeInterval = 8 * 60
    static let relapse: TimeInterval = 10 * 60
    /// What the user had in front, heard or saw less than this ago is part of what they are doing: a build they wait for
    /// while reading something else, a player between two songs. So is an app launched less than this ago, as after logging
    /// in, and one of which Toolsy cannot tell yet because it has just started itself.
    static let recentUse: TimeInterval = 5 * 60
    /// Once the Mac has been calm for this long, what the user brought back may be slowed down again. An overload that
    /// returns sooner is the same story.
    static let forgetting: TimeInterval = 10 * 60
    static let betweenNotifications: TimeInterval = 30 * 60

    // MARK: Readings

    /// The two numbers read at every check. They cost next to nothing.
    struct Vitals: Equatable, Sendable {
        /// How busy the cores were since the previous check, 0...1.
        var busy: Double
        /// The 1-minute load average.
        var load: Double
    }

    /// A program of the user's since the previous check.
    struct Program: Identifiable, Equatable, Sendable {
        let id: ID
        var role: ProcessRole = .program
        /// The CPU time that its processes at normal priority got, in cores.
        var cpu = 0.0
        /// How many cores those wanted.
        var wanted = 0.0
        /// How many cores its other processes wanted: those that give way by themselves, being niced or in the background
        /// state.
        var yielding = 0.0
        var processes: Set<ProcessKey> = []
        var use: PowerAssertions.Use = []
        /// When it was in front; nil for a program outside apps.
        var lastUse: AppActivity.LastUse?
        /// Other programs' connections run through it (`ConnectionCarrier`).
        var carriesConnections = false
    }

    struct Reading: Equatable, Sendable {
        var time: Date
        var vitals: Vitals
        /// Nil when they were not sampled, or the sample was the first and has nothing to compare with.
        var programs: [Program]?
        /// What is slowed down now, whoever did it.
        var slowed: [SlowedProgram] = []
        var neverSlowDown: Set<ID> = []
    }

    /// What to do after a reading.
    struct Step: Equatable, Sendable {
        /// The heaviest first.
        var slowDown: [ID] = []
        /// Slowed down already, but processes of it have started that are not.
        var slowAgain: [ID] = []
        var restore: [ID] = []
    }

    // MARK: State

    /// A program that has to give way for now.
    private struct Eased: Sendable {
        /// Its processes when it was last slowed down.
        var processes: Set<ProcessKey>
        var patience: TimeInterval
        /// Since when it could be brought back; nil while it cannot.
        var readySince: Date?
    }

    private struct Lift: Sendable {
        var time: Date
        var patience: TimeInterval
    }

    let cores: Double
    /// Since when something has been slowed down without a break.
    private(set) var easingSince: Date?
    /// What the user brought back to full speed.
    private(set) var leftAlone: Set<ID> = []
    private var eased: [ID: Eased] = [:]
    /// What the user had in front, heard or saw within `recentUse`, and when.
    private var noticed: [ID: Date] = [:]
    /// What could not be slowed down, with the processes it had. As long as one of them is there it is not tried again.
    private var refused: [ID: Set<ProcessKey>] = [:]
    private var lifts: [ID: Lift] = [:]
    /// How many checks in a row have found the Mac overloaded since something was last done about it.
    private var strikes = 0
    private var calmSince: Date?
    private var hasNotified = false
    private var lastNotified: Date?

    init(cores: Int) {
        self.cores = Double(max(cores, 1))
    }

    /// The programs that have to give way.
    var easedIDs: Set<ID> { Set(eased.keys) }

    func isOverloaded(_ vitals: Vitals) -> Bool {
        vitals.busy >= Self.busyShare && vitals.load >= Self.overloaded * cores
    }

    /// Whether the next reading needs the programs too. Sampling them costs a hundred times what the vitals do.
    func wantsPrograms(at vitals: Vitals) -> Bool {
        isOverloaded(vitals) || !eased.isEmpty
    }

    // MARK: Steps

    mutating func step(_ reading: Reading) -> Step {
        noteUse(of: reading.programs ?? [], at: reading.time)
        noteWhatOthersDid(reading)
        strikes = isOverloaded(reading.vitals) ? strikes + 1 : 0
        var step = Step()
        if let programs = reading.programs {
            // What each program weighs at full speed; what has to give way again weighs nothing for the rest of the step.
            var weights = Self.weights(of: programs)
            restoreNoticed(&step)
            slowAgain(programs, &weights, &step)
            restoreReady(programs, weights, at: reading.time, &step)
            if strikes >= Self.checksToAct { slowDown(programs, reading, weights, &step) }
        }
        noteEpisode(reading)
        return step
    }

    /// A program that `step` wanted slowed down could not be. The next check looks for another one.
    mutating func noteRefusal(of id: ID) {
        refused[id] = eased.removeValue(forKey: id)?.processes
        strikes = max(strikes, Self.checksToAct - 1)
        if eased.isEmpty { easingSince = nil }
    }

    /// Whether to tell the user what has just been slowed down: once in an episode, and not twice in half an hour.
    mutating func notifies(at time: Date) -> Bool {
        let isDue = lastNotified.map { time.timeIntervalSince($0) >= Self.betweenNotifications } ?? true
        guard !hasNotified, isDue else { return false }
        hasNotified = true
        lastNotified = time
        return true
    }

    /// Nobody is at the Mac, or the protection stops: everything is brought back, and watching starts over afterwards.
    /// What the user brought back stays noted, as nobody can tell whether the Mac is calm meanwhile.
    mutating func pause() {
        eased = [:]
        strikes = 0
        calmSince = nil
        easingSince = nil
    }

    // MARK: Weighing

    /// How many cores each program takes from the others, or would if it could: mostly, what its processes at normal
    /// priority want. But where everybody waits, threads of low priority inside such a process wait longest and get next
    /// to nothing (a browser's wanted 12 cores that way and got 0.2). They hold nobody up, so no program weighs more than
    /// the CPU time it got is worth at the rate at which everybody gets it.
    static func weights(of programs: [Program]) -> [ID: Double] {
        let got = programs.reduce(0) { $0 + $1.cpu }, wanted = programs.reduce(0) { $0 + $1.wanted }
        guard got > 0, wanted > 0 else { return [:] }
        let rate = got / wanted
        return Dictionary(programs.map { ($0.id, min($0.wanted, $0.cpu / rate)) }, uniquingKeysWith: +)
    }

    private static func sum(_ weights: [ID: Double]) -> Double {
        weights.values.reduce(0, +)
    }

    // MARK: Slowing down

    private func maySlowDown(_ program: Program, _ reading: Reading) -> Bool {
        program.role.isControllable && noticed[program.id] == nil && !leftAlone.contains(program.id)
            && !reading.neverSlowDown.contains(program.id) && !reading.slowed.contains { $0.id == program.id }
            && refused[program.id]?.isDisjoint(with: program.processes) ?? true
    }

    /// The heaviest first, until what is left is comfortable, or half of it is gone: waiting makes everybody look hungrier
    /// than they are, so with the heaviest out of the way the rest may turn out to be fine. The next checks tell.
    private mutating func slowDown(_ programs: [Program], _ reading: Reading, _ weights: [ID: Double], _ step: inout Step) {
        let all = Self.sum(weights)
        guard all >= Self.overloaded * cores else { return }
        let candidates = programs.filter { maySlowDown($0, reading) }
            .map { (program: $0, weight: weights[$0.id] ?? 0) }
            .filter { $0.weight >= max(1, all * Self.worthwhileShare) }
            .sorted { ($1.weight, $0.program.id) < ($0.weight, $1.program.id) }
        let enough = max(Self.comfortable * cores, all / 2)
        var left = all
        var chosen: [Program] = []
        for (program, weight) in candidates where left > enough {
            chosen.append(program)
            left -= weight
        }
        guard all - left >= all * Self.worthwhileRelief else { return }
        for program in chosen {
            var patience = Self.patience
            if let lift = lifts[program.id], reading.time.timeIntervalSince(lift.time) < Self.relapse {
                patience = min(lift.patience * 2, Self.longestPatience)
            }
            eased[program.id] = Eased(processes: program.processes, patience: patience)
        }
        step.slowDown = chosen.map(\.id)
        strikes = 0
        easingSince = easingSince ?? reading.time
    }

    /// What a slowed process starts is slow from the start, but what another one starts of the same program is not: the
    /// next compilers of a build. As long as there is no room for them they follow the ones before.
    private mutating func slowAgain(_ programs: [Program], _ weights: inout [ID: Double], _ step: inout Step) {
        guard Self.sum(weights) > Self.comfortable * cores else { return }
        for program in programs where eased[program.id] != nil && weights[program.id] ?? 0 >= 1 {
            eased[program.id]?.processes = program.processes
            weights[program.id] = 0
            step.slowAgain.append(program.id)
        }
    }

    // MARK: Bringing back

    /// A slowed program that rings or plays by now comes back at once.
    private mutating func restoreNoticed(_ step: inout Step) {
        for id in eased.keys.sorted() where noticed[id] != nil {
            eased[id] = nil
            step.restore.append(id)
        }
    }

    /// Whatever has been calm, or has had room, for long enough. The lightest first, so that as many as possible come back.
    private mutating func restoreReady(_ programs: [Program], _ weights: [ID: Double], at time: Date, _ step: inout Step) {
        var room = Self.comfortable * cores - Self.sum(weights)
        let wanted = Dictionary(programs.map { ($0.id, $0.wanted + $0.yielding) }, uniquingKeysWith: +)
        let waiting = eased.map { (id: $0.key, program: $0.value, wanted: wanted[$0.key] ?? 0) }
            .sorted { ($0.wanted, $0.id) < ($1.wanted, $1.id) }
        for (id, program, wanted) in waiting {
            // What it would add: a part of it may run at full speed already.
            let more = wanted - (weights[id] ?? 0)
            guard wanted < Self.calm || more <= room else {
                eased[id]?.readySince = nil
                continue
            }
            room -= more
            let since = program.readySince ?? time
            if time.timeIntervalSince(since) < program.patience {
                eased[id]?.readySince = since
            } else {
                eased[id] = nil
                lifts[id] = Lift(time: time, patience: program.patience)
                step.restore.append(id)
            }
        }
    }

    // MARK: What others do

    /// The user would notice at once if one of these got slower: they use it, hear it or see it, or everything they do
    /// online runs through it.
    private mutating func noteUse(of programs: [Program], at time: Date) {
        noticed = noticed.filter { time.timeIntervalSince($0.value) < Self.recentUse }
        for program in programs {
            if program.lastUse == .now || program.carriesConnections || !program.use.isDisjoint(with: .perceptible) {
                noticed[program.id] = time
            } else if let date = program.lastUse?.idleSince, time.timeIntervalSince(date) < Self.recentUse {
                noticed[program.id] = max(date, noticed[program.id] ?? date)
            }
        }
    }

    /// A program that is not slowed any more, though not by this policy, was brought back or has ended.
    private mutating func noteWhatOthersDid(_ reading: Reading) {
        for (id, program) in eased {
            if let now = reading.slowed.first(where: { $0.id == id }) {
                // The user wants it slow by now, and only they undo that.
                if now.reason != .overload { eased[id] = nil }
                continue
            }
            let running = reading.programs?.first { $0.id == id }?.processes ?? []
            // The processes it had are gone, and new ones are there: the same build goes on, and still has to give way.
            if !running.isEmpty, running.isDisjoint(with: program.processes) { continue }
            eased[id] = nil
            // The user asked for it: as they did if nobody can tell. An app they merely switched to is brought back as well,
            // but that is use, which wears off.
            if !running.isEmpty || reading.programs == nil, noticed[id] == nil { leftAlone.insert(id) }
        }
    }

    private mutating func noteEpisode(_ reading: Reading) {
        if eased.isEmpty {
            easingSince = nil
            hasNotified = false
        }
        guard eased.isEmpty, !isOverloaded(reading.vitals) else {
            calmSince = nil
            return
        }
        let since = calmSince ?? reading.time
        calmSince = since
        if reading.time.timeIntervalSince(since) >= Self.forgetting {
            leftAlone = []
            refused = [:]
        }
    }
}

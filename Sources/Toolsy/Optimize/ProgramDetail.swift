import Foundation

/// Where a process runs or, when that says nothing, what it runs: what tells it from the others of its program.
struct ProcessPlace: Hashable {
    /// The folder it runs in, for what runs where it was started. An app runs in “/” or in its container, and so does macOS.
    let folder: String?
    let executable: String

    init(of member: ProcessMember, role: ProcessRole, readFolder: (pid_t) -> String?) {
        executable = member.executable
        let folder = role == .program || role == .toolsy ? readFolder(member.key.pid) : nil
        self.folder = folder == "/" ? nil : folder
    }

    /// The whole path, with “~” for the home folder.
    var path: String { Self.abbreviated(folder ?? executable) }
    var folderPath: String? { folder.map(Self.abbreviated) }

    /// The last part of it.
    var name: String { ProcessGrouping.executableName(of: path) }

    private static func abbreviated(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}

/// What the Processes page shows of the program that is unfolded.
struct ProgramDetail: Equatable {
    /// More lines than this would be a list within the list.
    static let mostLines = 6

    struct Line: Identifiable, Equatable {
        let member: ProcessMember
        let place: ProcessPlace

        var id: ProcessKey { member.key }
    }

    /// The processes that have no line, together.
    struct Others: Equatable {
        let count: Int
        /// Nil for those of another user: it is not told.
        let memory: UInt64?
        let cpu: Double
    }

    let group: ProcessGroup
    /// Some of its processes: those the search has found (`isFound`) and those that use the most, which then keep their
    /// lines for as long as they run.
    let lines: [Line]
    let others: Others?

    init(of group: ProcessGroup, after previous: ProgramDetail?, by measure: ProcessMeasure,
         isFound: (ProcessMember) -> Bool, place: (ProcessMember) -> ProcessPlace) {
        let kept = previous.map { $0.group.id == group.id ? $0.lines.map(\.id) : [] } ?? []
        let ranked = group.members
            .map { member in
                let rank = (kept.firstIndex(of: member.key) ?? .max, isFound(member) ? 0 : 1, -measure.value(of: member), member.key.pid)
                return (member: member, rank: rank)
            }
            .sorted { $0.rank < $1.rank }
            .map(\.member)
        let rest = ranked.dropFirst(Self.mostLines), memory = rest.compactMap(\.memory)
        self.group = group
        lines = ranked.prefix(Self.mostLines).map { Line(member: $0, place: place($0)) }
        others = rest.isEmpty ? nil : Others(count: rest.count, memory: memory.isEmpty ? nil : memory.reduce(0, +),
                                             cpu: rest.reduce(0) { $0 + $1.cpu })
    }

    /// The process of a program that has only one: its numbers are the program's, and need no line of their own.
    var only: Line? { group.members.count == 1 ? lines.first : nil }

    // MARK: In words

    /// What the program is, where its name and icon do not tell, and for a single process since when and where it runs.
    func about(now: Date = .now) -> String? {
        let sentences = [whatItIs, only.flatMap { Self.since($0, now: now) },
                         only?.member.isLeftRunning == true ? String(localized: "Left running: what started it has ended.") : nil]
            .compactMap(\.self)
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    private var whatItIs: String? {
        switch group.role {
        case .app, .program:
            nil
        case .otherUser where !isPartOfMacOS:
            String(localized: "Runs as another user. Toolsy leaves it alone.")
        case .system, .otherUser:
            String(localized: "Part of macOS. Toolsy leaves it alone.")
        case .toolsy:
            group.id.hasPrefix("/") ? String(localized: "This is Toolsy itself.") : String(localized: "Runs for one of your mods.")
        }
    }

    /// Most of what runs as another user is macOS too, such as WindowServer.
    private var isPartOfMacOS: Bool {
        group.members.contains {
            ProcessRules.role(of: $0.executable, isInApp: false, isOfAnotherUser: false, isToolsys: false) == .system
        }
    }

    private static func since(_ line: Line, now: Date) -> String? {
        guard let started = line.member.started else { return nil }
        let isToday = Calendar.current.isDate(started, inSameDayAs: now)
        let time = started.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened)
        return line.place.folder == nil ? String(localized: "Running since \(time).")
            : String(localized: "Running since \(time) in “\(line.place.name)”.")
    }
}

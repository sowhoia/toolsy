import Foundation
import Testing
@testable import Toolsy

private func member(_ pid: pid_t, memory: UInt64 = 0, cpu: Double = 0, executable: String = "/opt/bin/node", started: Date? = nil,
                    left: Bool = false) -> ProcessMember {
    ProcessMember(key: ProcessKey(pid: pid, start: 1), executable: executable, parent: 1, started: started, memory: memory, cpu: cpu,
                  isLeftRunning: left)
}

private func group(_ members: [ProcessMember], id: String = "program:node", role: ProcessRole = .program) -> ProcessGroup {
    ProcessGroup(id: id, name: id, icon: nil, memory: 0, cpu: 0, processCount: members.count, canQuit: false, applicationPID: nil,
                 role: role, members: members)
}

@MainActor
private func detail(_ group: ProcessGroup, after previous: ProgramDetail? = nil, by measure: ProcessMeasure = .cpu,
                    found: Set<pid_t> = [], folder: String? = nil) -> ProgramDetail {
    ProgramDetail(of: group, after: previous, by: measure, isFound: { found.contains($0.key.pid) },
                  place: { ProcessPlace(of: $0, role: group.role) { _ in folder } })
}

private extension ProgramDetail {
    var pids: [pid_t] { lines.map(\.id.pid) }
}

@MainActor
struct ProgramLinesTests {
    private let busy = (1...9).map { member($0, memory: UInt64($0) * 100, cpu: Double(10 - $0)) }

    @Test func theHeaviestHaveALineAndTheRestAreAddedUp() {
        let byCPU = detail(group(busy))
        #expect(byCPU.pids == [1, 2, 3, 4, 5, 6])
        #expect(byCPU.others == ProgramDetail.Others(count: 3, memory: 2400, cpu: 6))
        #expect(detail(group(busy), by: .memory).pids == [9, 8, 7, 6, 5, 4])
        #expect(detail(group(Array(busy.prefix(6)))).others == nil)
    }

    @Test func memoryThatIsNotToldDoesNotAddUpToNothing() {
        var members = busy
        for index in members.indices { members[index].memory = nil }
        #expect(detail(group(members, role: .otherUser)).others == ProgramDetail.Others(count: 3, memory: nil, cpu: 6))
    }

    @Test func linesStayWhereTheyAre() {
        let first = detail(group(Array(busy.prefix(8))))
        // The last is the busiest by now, and the second has ended.
        let later = busy.filter { $0.key.pid != 2 }.map { member($0.key.pid, cpu: Double($0.key.pid)) }
        let second = detail(group(later), after: first)
        #expect(second.pids == [1, 3, 4, 5, 6, 9], "the free line goes to the busiest of the others")
        #expect(detail(group(later)).pids == [9, 8, 7, 6, 5, 4], "unfolded again it starts afresh")
        #expect(detail(group(later, id: "program:deno"), after: first).pids == [9, 8, 7, 6, 5, 4], "another program has other lines")
    }

    @Test func aPidThatWasGivenToAnotherProcessIsAnotherLine() {
        let first = detail(group(Array(busy.prefix(7))))
        var others = Array(busy.prefix(7))
        others[0].key.start = 2
        others[0].cpu = 0
        #expect(detail(group(others), after: first).pids == [2, 3, 4, 5, 6, 7])
    }

    @Test func whatWasSearchedForComesFirst() {
        #expect(detail(group(busy), found: [9, 5]).pids == [5, 9, 1, 2, 3, 4])
    }

    @Test func aSingleProcessNeedsNoLine() {
        #expect(detail(group([busy[0]])).only?.id.pid == 1)
        #expect(detail(group(busy)).only == nil)
    }
}

@MainActor
struct ProcessPlaceTests {
    private func place(_ role: ProcessRole, folder: String?, executable: String = "/opt/bin/node") -> ProcessPlace {
        ProcessPlace(of: member(1, executable: executable), role: role) { _ in folder }
    }

    @Test func aToolIsToldByItsFolder() {
        let shop = place(.program, folder: NSHomeDirectory() + "/dev/shop")
        #expect(shop.name == "shop" && shop.path == "~/dev/shop")
        #expect(place(.program, folder: NSHomeDirectory()).name == "~")
        #expect(place(.program, folder: "/Volumes/Disk/My Work").name == "My Work")
        #expect(place(.toolsy, folder: "/tmp/mods/timer").name == "timer")
    }

    @Test func whereTheFolderSaysNothingItIsTheExecutable() {
        let helper = "/Applications/Browser.app/Contents/Frameworks/Browser Helper.app/Contents/MacOS/Browser Helper"
        for place in [place(.app, folder: "/Users/anna/Library/Containers/Browser/Data", executable: helper),
                      place(.program, folder: "/", executable: helper), place(.program, folder: nil, executable: helper),
                      place(.system, folder: "/private/var/empty", executable: helper)] {
            #expect(place.folder == nil && place.name == "Browser Helper" && place.path == helper)
        }
        // The name is all there is when the path cannot be read.
        #expect(place(.otherUser, folder: nil, executable: "kernel_task").name == "kernel_task")
    }
}

@MainActor
struct ProgramWordsTests {
    private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now)!

    private func about(_ role: ProcessRole, id: String = "program:node", executable: String = "/opt/bin/node", folder: String? = nil,
                       started: Date? = nil, count: Int = 2, left: Bool = false) -> String? {
        let members = (1...pid_t(count)).map { member($0, executable: executable, started: started, left: left) }
        return detail(group(members, id: id, role: role), folder: folder).about(now: noon)
    }

    @Test func whatIsNotTheUsersSaysSo() {
        #expect(about(.app) == nil && about(.program) == nil)
        #expect(about(.system) == "Part of macOS. Toolsy leaves it alone.")
        #expect(about(.otherUser, executable: "/System/Library/WindowServer") == "Part of macOS. Toolsy leaves it alone.",
                "macOS has accounts of its own")
        #expect(about(.otherUser, executable: "/Library/Tunnel/daemon") == "Runs as another user. Toolsy leaves it alone.")
        #expect(about(.toolsy) == "Runs for one of your mods.")
        #expect(about(.toolsy, id: "/Applications/Toolsy.app") == "This is Toolsy itself.")
    }

    @Test func aSingleProcessSaysSinceWhenItRunsAndWhere() {
        let morning = noon.addingTimeInterval(-3 * 3600), lastWeek = noon.addingTimeInterval(-7 * 86_400)
        let time = morning.formatted(date: .omitted, time: .shortened)
        #expect(about(.program, started: morning, count: 1) == "Running since \(time).")
        #expect(about(.program, folder: "/Volumes/Disk/shop", started: morning, count: 1) == "Running since \(time) in “shop”.")
        #expect(about(.program, started: lastWeek, count: 1) == "Running since \(lastWeek.formatted(date: .abbreviated, time: .shortened)).")
        #expect(about(.program, started: morning, count: 2) == nil, "of several each has its own start")
        #expect(about(.program, count: 1) == nil)
        #expect(about(.program, started: morning, count: 1, left: true)
                == "Running since \(time). Left running: what started it has ended.")
        #expect(about(.program, count: 2, left: true) == nil, "their lines say it")
        #expect(about(.system, started: morning, count: 1) == "Part of macOS. Toolsy leaves it alone. Running since \(time).")
    }
}

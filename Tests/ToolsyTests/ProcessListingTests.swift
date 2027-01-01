import Foundation
import Testing
@testable import Toolsy

private func program(_ name: String, cpu: Double = 0, memory: UInt64? = 0, power: Double? = nil, interpreter: String? = nil,
                     role: ProcessRole = .program, pids: [pid_t] = []) -> ProcessGroup {
    let members = pids.map { pid in
        ProcessMember(key: ProcessKey(pid: pid, start: 1), executable: "/opt/bin/" + (interpreter ?? name), parent: 1, cpu: 0)
    }
    return ProcessGroup(id: name, name: name, icon: nil, memory: memory, cpu: cpu, processCount: max(pids.count, 1), canQuit: false,
                        applicationPID: nil, role: role, interpreter: interpreter, power: power, members: members)
}

/// "a" uses the most CPU, "z" the least.
private func alphabet(_ count: Int = 26) -> [ProcessGroup] {
    "abcdefghijklmnopqrstuvwxyz".prefix(count).enumerated().map { program(String($1), cpu: 260 - Double($0) * 10) }
}

private extension ProcessListing {
    var ids: [String] { rows.map(\.id) }
}

@MainActor
struct ProcessListingTests {
    @Test func nothingIsListedBeforeTheFirstSample() {
        let listing = ProcessListing(by: .cpu, count: 3, unfolded: "a")
        listing.take([])
        listing.search("a")
        listing.search("")
        listing.rank(by: .memory)
        #expect(!listing.hasSamples && listing.rows.isEmpty && !listing.hasMore && listing.detail == nil)
    }

    @Test func theHeaviestAreListedAndAllOfThemOnRequest() {
        let listing = ProcessListing(by: .cpu, count: 3)
        listing.take(alphabet().shuffled())
        #expect(listing.hasSamples && listing.ids == ["a", "b", "c"] && listing.total == 26 && listing.hasMore)
        listing.showAll()
        #expect(listing.ids.count == 26 && listing.ids.first == "a" && listing.ids.last == "z" && !listing.hasMore)
        listing.take(Array(alphabet(25)))
        #expect(listing.ids.count == 25 && listing.total == 25)
    }

    @Test func fewProgramsLeaveNothingToShow() {
        let listing = ProcessListing(by: .cpu, count: 3)
        listing.take(alphabet(3))
        #expect(listing.ids == ["a", "b", "c"] && !listing.hasMore)
    }

    @Test func rowsKeepTheirPlacesThroughNoise() {
        let listing = ProcessListing(by: .cpu, count: 2)
        listing.take([program("a", cpu: 50), program("b", cpu: 49), program("c", cpu: 48)])
        listing.take([program("a", cpu: 48), program("b", cpu: 49), program("c", cpu: 50)])
        #expect(listing.ids == ["a", "b"])
        listing.take([program("a", cpu: 48), program("b", cpu: 49), program("c", cpu: 150)])
        #expect(listing.ids == ["c", "b"], "c has noticeably more than either")
    }

    @Test func theProgramAskedForIsListedAndUnfoldedWhereverItRanks() {
        let listing = ProcessListing(by: .cpu, count: 3, unfolded: "x")
        listing.take(alphabet())
        #expect(listing.ids == ["a", "b", "c", "x"] && listing.unfolded == "x" && listing.detail?.group.id == "x")
        #expect(listing.hasMore)
    }

    @Test func aProgramThatIsGoneByThenHoldsNothingStill() {
        let listing = ProcessListing(by: .cpu, count: 2, unfolded: "gone")
        listing.take(alphabet())
        #expect(listing.unfolded == nil && listing.detail == nil && listing.ids == ["a", "b"])
        listing.take([program("a", cpu: 1), program("b", cpu: 90), program("gone", cpu: 50)])
        #expect(listing.ids == ["b", "gone"], "it does not unfold by itself later")
        #expect(listing.unfolded == nil)
    }

    @Test func theOrderHoldsWhileAProgramIsUnfolded() {
        let listing = ProcessListing(by: .cpu, count: 2)
        listing.take([program("a", cpu: 50), program("b", cpu: 20), program("c", cpu: 10)])
        listing.toggle("b")
        listing.take([program("a", cpu: 5), program("b", cpu: 20), program("c", cpu: 200)])
        #expect(listing.ids == ["a", "b"] && listing.rows[0].value == ProcessMeasure.formatCPU(5), "only the values go on")
        #expect(listing.total == 3)
        // Folding it moves nothing under the pointer that did it; the next sample does.
        listing.toggle("b")
        #expect(listing.ids == ["a", "b"] && listing.detail == nil)
        listing.take([program("a", cpu: 5), program("b", cpu: 20), program("c", cpu: 200)])
        #expect(listing.ids == ["c", "b"])
    }

    @Test func oneIsUnfoldedAtATime() {
        let listing = ProcessListing(by: .cpu, count: 3)
        listing.take(alphabet())
        listing.toggle("a")
        listing.toggle("c")
        #expect(listing.unfolded == "c" && listing.detail?.group.id == "c")
    }

    @Test func theOrderHoldsUnderThePointer() {
        let listing = ProcessListing(by: .cpu, count: 2)
        listing.isPointedAt = true
        listing.take([program("a", cpu: 50), program("b", cpu: 20), program("c", cpu: 10)])
        #expect(listing.ids == ["a", "b"], "the first list there is nothing to hold")
        let next = [program("a", cpu: 5), program("b", cpu: 20), program("c", cpu: 200)]
        listing.take(next)
        #expect(listing.ids == ["a", "b"])
        listing.isPointedAt = false
        listing.take(next)
        #expect(listing.ids == ["c", "b"])
    }

    @Test func aNewLeaderCannotTakeTheClickOfAProgramThatJustEnded() {
        let listing = ProcessListing(by: .cpu, count: 2)
        listing.take([program("a", cpu: 60), program("b", cpu: 30)])
        listing.isPointedAt = true
        let next = [program("b", cpu: 90), program("c", cpu: 200)]
        listing.take(next)
        #expect(listing.ids == ["a", "b"] && listing.rows[0].hasEnded)
        #expect(listing.rows[1].value == ProcessMeasure.formatCPU(90) && listing.rows[1].share == 0.45)
        listing.toggle(listing.rows[0].id)
        #expect(listing.unfolded == "a" && listing.detail == nil)
        listing.toggle("a")
        listing.isPointedAt = false
        listing.take(next)
        #expect(listing.ids == ["c", "b"])
    }

    @Test func whatEndsKeepsItsPlaceWhileTheOrderHolds() {
        let listing = ProcessListing(by: .cpu, count: 3)
        listing.take([program("a", cpu: 50, pids: [1, 2]), program("b", cpu: 20), program("c", cpu: 10)])
        listing.toggle("a")
        listing.take([program("b", cpu: 21), program("c", cpu: 11), program("d", cpu: 90)])
        #expect(listing.ids == ["a", "b", "c"] && listing.unfolded == "a" && listing.detail == nil)
        #expect(listing.rows.map(\.hasEnded) == [true, false, false])
        #expect(listing.rows[0].value == "—" && listing.rows[0].caption == nil)
        // Compilers come and go.
        listing.take([program("a", cpu: 60), program("b", cpu: 21), program("c", cpu: 11), program("d", cpu: 90)])
        #expect(!listing.rows[0].hasEnded && listing.detail?.group.cpu == 60)
        listing.take([program("b", cpu: 21), program("c", cpu: 11), program("d", cpu: 90)])
        listing.toggle("a")
        listing.take([program("b", cpu: 21), program("c", cpu: 11), program("d", cpu: 90)])
        #expect(listing.ids == ["d", "b", "c"])
    }

    @Test func aProgramWithoutAValueForAMomentHasNotEnded() {
        // The watts of a process are told from its second sample on.
        let listing = ProcessListing(by: .energy, count: 2)
        listing.take([program("a", power: 5), program("b", power: 2), program("c")])
        #expect(listing.ids == ["a", "b"] && listing.total == 2, "c does not tell")
        listing.toggle("a")
        listing.take([program("a"), program("b", power: 2)])
        #expect(listing.ids == ["a", "b"] && !listing.rows[0].hasEnded && listing.rows[0].value == "—")
    }

    @Test func anotherRankingStartsAfresh() {
        let listing = ProcessListing(by: .cpu, count: 2)
        listing.take([program("a", cpu: 50, memory: 100), program("b", cpu: 20, memory: 300), program("root", cpu: 10, memory: nil),
                      program("c", cpu: 5, memory: 290)])
        listing.toggle("a")
        listing.isPointedAt = true
        listing.rank(by: .memory)
        #expect(listing.ids == ["b", "c"] && listing.unfolded == nil && listing.measure == .memory)
        #expect(listing.total == 3, "another user's memory is not known")
    }

    @Test func rankingIsByValueThenByName() {
        let groups = [program("b", cpu: 1), program("c", cpu: 5), program("a", cpu: 1), program("d", cpu: 0, memory: nil),
                      program("Apple", cpu: 1)]
        #expect(ProcessMeasure.cpu.ranked(groups).map(\.id) == ["c", "a", "Apple", "b", "d"])
        #expect(ProcessMeasure.memory.ranked(groups).map(\.id) == ["a", "Apple", "b", "c"])
        #expect(ProcessMeasure.energy.ranked(groups).isEmpty)
    }
}

@MainActor
struct ProcessSearchTests {
    private final class Folders {
        var paths: [pid_t: String] = [:]
        private(set) var asked: [pid_t] = []

        func read(_ pid: pid_t) -> String? {
            asked.append(pid)
            return paths[pid]
        }
    }

    private let folders = Folders()
    private let groups = [
        program("vite", cpu: 40, interpreter: "node", pids: [10, 11]),
        program("postgres", cpu: 30, pids: [20]),
        program("Café Müller", cpu: 20, role: .app, pids: [30]),
        program("esbuild", cpu: 10, pids: [40]),
        program("mds", cpu: 5, role: .otherUser, pids: [50]),
    ]

    init() {
        folders.paths = [10: NSHomeDirectory() + "/dev/shop", 11: NSHomeDirectory() + "/dev/blog/web", 20: "/", 30: "/shop",
                         40: NSHomeDirectory() + "/dev/shop/api", 50: "/shop"]
    }

    private func listing(count: Int = 2, unfolded: String? = nil) -> ProcessListing {
        let listing = ProcessListing(by: .cpu, count: count, unfolded: unfolded, readFolder: folders.read)
        listing.take(groups)
        return listing
    }

    @Test(arguments: [("POST", ["postgres"]), ("node", ["vite"]), ("cafe mull", ["Café Müller"]), ("shop", ["vite", "esbuild"]),
                      ("node shop", ["vite"]), ("node postgres", []), ("  ", ["vite", "postgres"]), ("nothing", [])])
    func itFindsNamesInterpretersAndFolders(query: String, found: [String]) {
        let listing = listing()
        listing.search(query)
        #expect(listing.ids == found, "the folders of apps and of macOS say nothing")
    }

    @Test func theHomeFolderIsNotPartOfAPath() {
        let listing = listing()
        listing.search(NSHomeDirectory())
        #expect(listing.ids.isEmpty, "or a user's name would find every program there is")
        listing.search("~/dev/blog")
        #expect(listing.ids == ["vite"])
    }

    @Test func itListsAllItFindsAndForgetsThemAfterwards() {
        let listing = listing(count: 1)
        listing.search("s")
        #expect(listing.ids == ["vite", "postgres", "esbuild", "mds"], "shop, postgres, esbuild, mds")
        #expect(listing.total == 4 && !listing.hasMore)
        listing.search("")
        #expect(listing.ids == ["vite"] && listing.total == 5 && listing.hasMore)
    }

    @Test func itFollowsTheUserRatherThanHoldingStill() {
        let listing = listing(unfolded: "postgres")
        listing.isPointedAt = true
        listing.search("e")
        #expect(listing.ids == ["vite", "postgres", "Café Müller", "esbuild"] && listing.unfolded == "postgres")
        listing.search("es")
        #expect(listing.ids == ["postgres", "esbuild"] && listing.unfolded == "postgres")
        listing.search("esb")
        #expect(listing.ids == ["esbuild"] && listing.unfolded == nil, "what is not listed is folded")
    }

    @Test func processesInTheFolderComeFirst() {
        let listing = listing(unfolded: "vite")
        #expect(listing.detail?.lines.map(\.id.pid) == [10, 11])
        listing.search("blog")
        #expect(listing.detail?.lines.map(\.id.pid) == [11, 10])
    }

    @Test func eachFolderIsReadOnceAndOnlyWhenItIsWanted() {
        let listing = listing()
        listing.take(groups)
        #expect(folders.asked.isEmpty)
        listing.toggle("vite")
        listing.take(groups)
        listing.take(groups)
        #expect(folders.asked == [10, 11])
        listing.search("shop")
        listing.take(groups)
        listing.search("shop api")
        #expect(folders.asked.sorted() == [10, 11, 20, 40], "not those of apps and of other users")
    }
}

@MainActor
struct UnfoldedFrameTests {
    /// Below `rows` rows, on a page that shows `room` points of the list from `offset` on.
    private func rowsAbove(_ height: CGFloat, below rows: Int, offset: CGFloat = 0, room: CGFloat = 600) -> Int? {
        let top = offset - CGFloat(rows) * (ProgramRow.height + ProgramRow.spacing)
        return UnfoldedFrame(height: height, top: top, bottom: top + room).rowsAbove
    }

    @Test func whatIsInViewIsNotScrolledTo() {
        #expect(rowsAbove(300, below: 1) == nil && rowsAbove(300, below: 10) == nil)
        #expect(rowsAbove(300, below: 20, offset: 400) == nil)
    }

    @Test func itScrollsNoFurtherThanItHasTo() {
        // 600 points are 300 of details, 16 of fading and ten rows of 28.
        #expect(rowsAbove(300, below: 12) == 10 && rowsAbove(300, below: 200) == 10)
        #expect(rowsAbove(590, below: 12) == 1, "the row itself is below the fading edge")
        #expect(rowsAbove(900, below: 12) == 1, "more than fits begins at the top")
    }

    @Test func oneAboveTheTopComesDown() {
        // Folding a program further up moves everything below it.
        #expect(rowsAbove(300, below: 5, offset: 200) == 1 && rowsAbove(300, below: 5, offset: 130) == 1)
    }

    @Test func theListNamesTheRow() {
        let listing = ProcessListing(by: .cpu, count: 26)
        listing.take(alphabet())
        listing.frame = UnfoldedFrame(height: 300, top: -560, bottom: 40)
        #expect(listing.rowRevealingUnfolded == nil, "nothing is unfolded")
        listing.toggle("u")
        #expect(listing.rowRevealingUnfolded == "k")
        listing.toggle("c")
        #expect(listing.rowRevealingUnfolded == "a")
        listing.frame = UnfoldedFrame(height: 300, top: -100, bottom: 500)
        #expect(listing.rowRevealingUnfolded == nil)
    }
}

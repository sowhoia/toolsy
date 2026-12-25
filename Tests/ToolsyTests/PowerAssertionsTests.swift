import Foundation
import IOKit.pwr_mgt
import Testing
@testable import Toolsy

struct PowerAssertionsTests {
    /// As `IOPMCopyAssertionsByProcess` lists them on macOS 27.
    private func assertion(_ type: String, level: Int = 255, _ more: [String: Any] = [:]) -> [String: Any] {
        ["AssertType": type, "AssertLevel": NSNumber(value: level), "AssertName": "test"].merging(more) { $1 }
    }

    @Test func soundIsToldByWhoHoldsItAndBelongsToThePlayer() {
        let sound = assertion("PreventUserIdleSystemSleep", ["Process Name": "coreaudiod",
                                                             "AssertionOnBehalfOfPID": NSNumber(value: 501),
                                                             "ResourcesUsed": ["audio-out", "BuiltInSpeakerDevice"]])
        let assertions = PowerAssertions([200: [sound]])
        #expect(assertions.uses == [501: [.audio, .awake]])
        let recording = assertion("PreventUserIdleSystemSleep", ["ResourcesUsed": ["audio-in"]])
        #expect(PowerAssertions([77: [recording]]).uses == [77: [.audio, .awake]])
    }

    /// The type is listed as the program asked for it, and browsers still ask by the older names.
    @Test func bothNamesOfAnAssertionCount() {
        #expect(PowerAssertions([1: [assertion("PreventUserIdleDisplaySleep")], 2: [assertion("NoDisplaySleepAssertion")]]).uses
                == [1: .display, 2: .display])
        #expect(PowerAssertions([1: [assertion("PreventUserIdleSystemSleep")], 2: [assertion("NoIdleSleepAssertion")],
                                 3: [assertion("PreventSystemSleep")]]).uses == [1: .awake, 2: .awake, 3: .awake])
    }

    @Test func aLongJobIsNothingTheUserWouldNotice() {
        // `caffeinate -w` holds it on behalf of the process it waits for.
        let waiting = assertion("PreventUserIdleSystemSleep", ["AssertionOnBehalfOfPID": NSNumber(value: 31)])
        #expect(PowerAssertions([30: [waiting]]).uses == [31: .awake])
        #expect(PowerAssertions.Use.awake.isDisjoint(with: .perceptible))
        #expect(!PowerAssertions.Use.audio.isDisjoint(with: .perceptible))
        #expect(!PowerAssertions.Use.display.isDisjoint(with: .perceptible))
    }

    @Test func whatIsSwitchedOffOrOfNoMatterIsLeftOut() {
        let assertions = PowerAssertions([1: [assertion("PreventUserIdleDisplaySleep", level: 0)],
                                          2: [assertion("BackgroundTask"), assertion("UserIsActive"), [:]], 3: []])
        #expect(assertions.uses.isEmpty)
    }

    @Test func oneProcessCanHoldSeveral() {
        let sound = assertion("PreventUserIdleSystemSleep", ["Process Name": "coreaudiod",
                                                             "AssertionOnBehalfOfPID": NSNumber(value: 1)])
        let assertions = PowerAssertions([1: [assertion("PreventUserIdleSystemSleep"), assertion("PreventUserIdleDisplaySleep")],
                                          200: [sound]])
        #expect(assertions.uses == [1: [.awake, .display, .audio]])
    }

    @Test func aGroupDoesWhatAnyOfItsProcessesDoes() {
        let assertions = PowerAssertions(uses: [11: .audio, 12: .display, 13: .awake])
        func group(_ pids: [pid_t], application: pid_t? = nil) -> ProcessGroup {
            let members = pids.map {
                ProcessMember(key: ProcessKey(pid: $0, start: 1), executable: "", parent: 1, started: nil, memory: nil, cpu: 0,
                              power: nil)
            }
            return ProcessGroup(id: "/Applications/Player.app", name: "Player", icon: nil, memory: nil, cpu: 0,
                                processCount: pids.count, canQuit: true, applicationPID: application, members: members)
        }
        #expect(assertions.use(of: group([10, 11, 12])) == [.audio, .display])
        #expect(assertions.use(of: group([10])).isEmpty)
        #expect(assertions.use(of: group([], application: 13)) == .awake)
    }

    /// An assertion of the test's own, for a moment.
    @Test func theRealListNamesWhoAsserts() throws {
        var id = IOPMAssertionID(0)
        let type = kIOPMAssertPreventUserIdleSystemSleep as CFString, on = IOPMAssertionLevel(kIOPMAssertionLevelOn)
        try #require(IOPMAssertionCreateWithName(type, on, "Toolsy tests" as CFString, &id) == kIOReturnSuccess)
        let held = try #require(PowerAssertions.read())
        #expect(held.uses[getpid()]?.contains(.awake) == true)
        #expect(IOPMAssertionRelease(id) == kIOReturnSuccess)
        #expect(try #require(PowerAssertions.read()).uses[getpid()]?.contains(.awake) != true)
    }
}

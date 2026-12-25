import AppKit
import Foundation
import Testing
@testable import Toolsy

/// An activity tracker on a workspace of the test's own: its own notifications, clock and processes.
private final class ActivityFixture {
    let center = NotificationCenter()
    var time = Date(timeIntervalSinceReferenceDate: 0)
    var front: pid_t? = 1
    /// When the process with each pid started; a pid that is missing is free.
    var starts: [pid_t: UInt64] = [1: 10, 2: 20, 3: 30]
    var isDisplayAwake = true
    var isSessionInFront = true
    private(set) lazy var activity = AppActivity(
        center: center, frontmost: { [unowned self] in front },
        key: { [unowned self] pid in starts[pid].map { ProcessKey(pid: pid, start: $0) } },
        isDisplayAwake: { [unowned self] in isDisplayAwake }, isSessionInFront: { [unowned self] in isSessionInFront },
        now: { [unowned self] in time }
    )

    func group(_ pid: pid_t, started: Date? = nil, isApp: Bool = true, others: [pid_t] = []) -> ProcessGroup {
        ProcessGroup(id: "group \(pid)", name: "", icon: nil, memory: nil, cpu: 0, processCount: 1, canQuit: isApp,
                     applicationPID: isApp ? pid : nil, members: ([pid] + others).map {
            ProcessMember(key: ProcessKey(pid: $0, start: starts[$0] ?? 0), executable: "", parent: 1, started: started,
                          memory: nil, cpu: 0, power: nil)
        })
    }

    func post(_ name: Notification.Name) {
        center.post(name: name, object: nil)
    }
}

struct AppActivityTests {
    @Test func anAppIsUsedWhileItIsInFront() {
        let fixture = ActivityFixture(), activity = fixture.activity
        #expect(activity.lastUse(of: fixture.group(1)) == nil, "nothing is known before watching begins")
        activity.start()
        #expect(activity.lastUse(of: fixture.group(1)) == .now)
        fixture.time += 60
        activity.noteFront(2)
        fixture.time += 60
        #expect(activity.lastUse(of: fixture.group(2)) == .now)
        #expect(activity.lastUse(of: fixture.group(1)) == .until(Date(timeIntervalSinceReferenceDate: 60)))
        activity.noteFront(1)
        #expect(activity.lastUse(of: fixture.group(1)) == .now)
        #expect(activity.lastUse(of: fixture.group(1))?.idleSince == nil)
        #expect(activity.lastUse(of: fixture.group(2)) == .until(Date(timeIntervalSinceReferenceDate: 120)))
    }

    @Test func notUsedSinceItWasLaunchedIsNotTheSameAsNotUsedSinceToolsyStarted() {
        let fixture = ActivityFixture(), activity = fixture.activity
        fixture.time = Date(timeIntervalSinceReferenceDate: 1000)
        activity.start()
        fixture.time += 3 * 3600
        let before = fixture.group(2, started: Date(timeIntervalSinceReferenceDate: 400))
        #expect(activity.lastUse(of: before) == .sinceWatching(Date(timeIntervalSinceReferenceDate: 1000)))
        let after = fixture.group(3, started: Date(timeIntervalSinceReferenceDate: 5000))
        #expect(activity.lastUse(of: after) == .sinceLaunch(Date(timeIntervalSinceReferenceDate: 5000)))
        #expect(activity.lastUse(of: fixture.group(3)) == .sinceWatching(Date(timeIntervalSinceReferenceDate: 1000)),
                "launched nobody knows when")
        #expect(activity.lastUse(of: fixture.group(2, isApp: false)) == nil, "a program outside apps is never in front")
    }

    @Test func aReusedPidIsNotTheOldApp() {
        let fixture = ActivityFixture(), activity = fixture.activity
        activity.start()
        fixture.time += 60
        activity.noteFront(2)
        #expect(activity.left.count == 1)
        fixture.starts[1] = 999
        #expect(activity.lastUse(of: fixture.group(1)) == .sinceWatching(Date(timeIntervalSinceReferenceDate: 0)))
        // An app that has quit is forgotten the next time another one comes to the front.
        activity.noteFront(3)
        #expect(activity.left.keys.map(\.pid) == [2])
        fixture.starts[2] = nil
        activity.noteFront(1)
        #expect(activity.left.keys.map(\.pid) == [3])
    }

    @Test func anAppNestedInAnotherCountsForTheOuterOne() {
        let fixture = ActivityFixture(), activity = fixture.activity
        activity.start()
        activity.noteFront(3)
        #expect(activity.lastUse(of: fixture.group(2, others: [3])) == .now)
        fixture.time += 60
        activity.noteFront(1)
        #expect(activity.lastUse(of: fixture.group(2, others: [3])) == .until(Date(timeIntervalSinceReferenceDate: 60)))
    }

    @Test func activationsArePassedOnAfterTheyAreNoted() throws {
        let fixture = ActivityFixture(), activity = fixture.activity
        let own = NSRunningApplication.current
        fixture.starts[own.processIdentifier] = 77
        var seen: [(pid: pid_t, use: AppActivity.LastUse?)] = []
        activity.addActivationHandler { [unowned fixture] application in
            seen.append((application.processIdentifier, fixture.activity.lastUse(of: fixture.group(application.processIdentifier))))
        }
        fixture.center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                            userInfo: [NSWorkspace.applicationUserInfoKey: own])
        #expect(seen.isEmpty, "not before it is started")
        activity.start()
        activity.start()
        fixture.center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                            userInfo: [NSWorkspace.applicationUserInfoKey: own])
        #expect(seen.count == 1)
        #expect(seen.first?.pid == own.processIdentifier)
        #expect(seen.first?.use == .now)
        #expect(activity.lastUse(of: fixture.group(1)) == .until(fixture.time))
    }
}

struct PresenceTests {
    @Test func theUserIsAwayWhileTheMacOrItsDisplaysSleepOrAnotherUserIsThere() {
        let fixture = ActivityFixture(), activity = fixture.activity
        var heard: [Bool] = []
        activity.addPresenceHandler { heard.append($0) }
        #expect(activity.presentSince == nil)
        activity.start()
        #expect(activity.presentSince == fixture.time)
        #expect(heard == [true])
        let night = AppActivity.longestBreak * 8
        for (leaves, returns) in [(NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
                                  (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
                                  (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)] {
            heard = []
            fixture.post(leaves)
            #expect(activity.presentSince == nil)
            fixture.post(leaves)
            fixture.time += night
            fixture.post(returns)
            #expect(activity.presentSince == fixture.time)
            fixture.post(returns)
            #expect(heard == [false, true], "each change is told once")
        }
    }

    @Test func aBreakIsNotLeaving() {
        let fixture = ActivityFixture(), activity = fixture.activity
        activity.start()
        let morning = fixture.time
        for _ in 0..<3 {
            fixture.time += 3600
            fixture.post(NSWorkspace.screensDidSleepNotification)
            #expect(activity.presentSince == nil, "though nobody is there meanwhile")
            fixture.time += AppActivity.longestBreak - 1
            fixture.post(NSWorkspace.screensDidWakeNotification)
            #expect(activity.presentSince == morning)
        }
        fixture.post(NSWorkspace.screensDidSleepNotification)
        fixture.time += AppActivity.longestBreak
        fixture.post(NSWorkspace.screensDidWakeNotification)
        #expect(activity.presentSince == fixture.time)
    }

    /// The Mac wakes with its displays dark, for a backup at night, and the displays wake for another user's session.
    @Test func wakingAloneIsNotComingBack() {
        let fixture = ActivityFixture(), activity = fixture.activity
        activity.start()
        fixture.post(NSWorkspace.screensDidSleepNotification)
        fixture.post(NSWorkspace.willSleepNotification)
        fixture.isDisplayAwake = false
        fixture.post(NSWorkspace.didWakeNotification)
        #expect(activity.presentSince == nil)
        fixture.isSessionInFront = false
        fixture.post(NSWorkspace.screensDidWakeNotification)
        #expect(activity.presentSince == nil)
        fixture.isDisplayAwake = true
        fixture.post(NSWorkspace.sessionDidBecomeActiveNotification)
        #expect(activity.presentSince == fixture.time)
    }

    /// The window server may answer a moment later than the workspace tells.
    @Test func whatTheNotificationSaysIsBelieved() {
        let fixture = ActivityFixture(), activity = fixture.activity
        activity.start()
        fixture.post(NSWorkspace.screensDidSleepNotification)
        fixture.isDisplayAwake = false
        fixture.post(NSWorkspace.screensDidWakeNotification)
        #expect(activity.presentSince != nil)
        fixture.post(NSWorkspace.sessionDidResignActiveNotification)
        fixture.isDisplayAwake = true
        fixture.isSessionInFront = false
        fixture.post(NSWorkspace.sessionDidBecomeActiveNotification)
        #expect(activity.presentSince != nil)
    }

    @Test func toolsyCanStartWithNobodyThere() {
        let fixture = ActivityFixture(), activity = fixture.activity
        fixture.isDisplayAwake = false
        activity.start()
        #expect(activity.presentSince == nil)
        fixture.post(NSWorkspace.screensDidWakeNotification)
        #expect(activity.presentSince != nil)
    }
}

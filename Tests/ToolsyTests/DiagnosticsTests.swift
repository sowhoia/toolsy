import Foundation
import Testing
import ToolsyEngine
import ToolsyShared
@testable import Toolsy

struct DiagnosticsTests {
    private let facts = Diagnostics.Facts(
        toolsyVersion: "1.1.0", build: "2", system: "macOS 26.5 (25F71)", model: "MacBook Air", chip: "Apple M4",
        architecture: "arm64", helper: .ready, developerMode: false,
        mods: [
            .init(id: "keep-awake", version: "1.2", isOn: true, access: .notNeeded, runs: [
                .init(command: "status", cause: .refresh, duration: .milliseconds(45), outcome: .succeeded),
                .init(command: "service", cause: .service, duration: .zero, outcome: .started),
                .init(command: "apply", cause: .command, duration: .seconds(30), outcome: .timedOut),
            ]),
            .init(id: "guard", version: "2", isOn: nil, access: .notApproved(modified: true), runs: []),
        ],
        loadProblems: [.init(folder: "broken", message: #"/Users/someone/Library/Application Support/Toolsy/Mods/broken/mod.json: missing required field "id""#)],
        widgets: ["cpu", "memory", "mod:keep-awake/awake"]
    )

    /// For a bug report: what Toolsy, the Mac and the mods are and what the mods did, never what they printed,
    /// and no path that names the user's account.
    @Test func saysWhatToolsyTheMacAndTheModsAreAndDid() {
        let report = Diagnostics.report(facts, home: "/Users/someone")
        #expect(report.hasPrefix("Toolsy 1.1.0 (2)\nmacOS 26.5 (25F71)\nMacBook Air, Apple M4, arm64\nAdministrator helper: ready\nDeveloper mode: off\n"))
        #expect(report.contains("\nkeep-awake 1.2: on, no administrator commands\n  status on refresh: succeeded, "))
        #expect(report.contains("\n  service on service: service started\n"))
        #expect(report.contains("\n  apply on command: timed out, "))
        #expect(report.contains("\nguard 2: no switch, administrator commands, files changed since installing\n  no runs\n"))
        #expect(report.contains("\nbroken: ~/Library/Application Support/Toolsy/Mods/broken/mod.json: missing required field \"id\"\n"))
        #expect(report.hasSuffix("\nDashboard: cpu, memory, mod:keep-awake/awake\n"))
        #expect(!report.contains("someone"))
    }

    @Test func homeRedactionRespectsPathBoundaries() {
        var boundaryFacts = facts
        boundaryFacts.loadProblems = [
            .init(folder: "peer", message: #"/Users/alice/Mods/peer/mod.json: cannot read /Users/al: Permission denied. Failed "/Users/al", (/Users/al), /Users/al/Library and /Users/al. Не удалось прочитать «/Users/al»! /Users/al-old /Users/al_2 /Users/al.bak"#),
        ]
        let report = Diagnostics.report(boundaryFacts, home: "/Users/al/")
        #expect(report.contains("/Users/alice/Mods/peer/mod.json"), "must not turn /Users/alice into ~ice")
        #expect(!report.contains("~ice"))
        #expect(report.contains("cannot read ~: Permission denied"))
        #expect(report.contains(#""~""#))
        #expect(report.contains("(~)"))
        #expect(report.contains("~/Library"))
        #expect(report.contains("and ~. "))
        #expect(report.contains("«~»!"))
        #expect(report.contains("/Users/al-old /Users/al_2 /Users/al.bak\n"), "other folders whose names start with the home folder's")
    }

    @Test func redactHomeHandlesPunctuationCaseAndPercentEncoding() {
        // Continuation characters must NOT match.
        let continuations = "/Users/alice /Users/al2 /Users/al_work /Users/al-work /Users/al.smith"
        #expect(Diagnostics.redactHome("/Users/al", in: continuations) == continuations)

        // Punctuation boundaries MUST match.
        let punctuated = "see `/Users/al`, </Users/al>, /Users/al!, /Users/al?x=1, /Users/al#top, /Users/al... and /Users/al."
        #expect(Diagnostics.redactHome("/Users/al", in: punctuated)
                == "see `~`, <~>, ~!, ~?x=1, ~#top, ~... and ~.")

        // Case-insensitive matching.
        let mixedCase = "/USERS/AL/Library and /users/Al/Documents but not /USERS/ALICE/Library"
        #expect(Diagnostics.redactHome("/Users/al", in: mixedCase)
                == "~/Library and ~/Documents but not /USERS/ALICE/Library")

        // Percent-encoded home paths (spaces and non-ASCII).
        let spaced = "file:///Users/John%20Doe/Library and file:///users/john%20doe/Mods and /Users/John Doe/Logs"
        #expect(Diagnostics.redactHome("/Users/John Doe", in: spaced)
                == "file://~/Library and file://~/Mods and ~/Logs")

        let accented = "file:///Users/Jos%C3%A9/Mods and file:///Users/Jose%CC%81/Logs and /Users/José/Mods"
        #expect(Diagnostics.redactHome("/Users/José", in: accented)
                == "file://~/Mods and file://~/Logs and ~/Mods")
    }
}

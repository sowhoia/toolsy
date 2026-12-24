import Foundation
import Testing
@testable import ToolsyEngine
import ToolsyShared

/// What views pay for: patches that change nothing must not invalidate them, and templates and
/// expressions are parsed once, not on every render.
@MainActor @Suite struct RenderingTests {
    private let emitter = manifest(#"""
        "commands": {"emit": {"shell": "echo \"$TOOLSY_VALUE\""}, "quiet": {"shell": "true"}},
        "ui": [{"type": "chart", "series": [{"bind": "ms"}]}]
        """#)

    @Test func anIdenticalPatchLeavesStateAloneButAdvancesTheHistory() async throws {
        try await withHarness { harness in
            let mod = try await harness.install(emitter)
            let patch: JSONValue = #"{"ms": 5, "status": "steady", "gone": null}"#
            await mod.run("emit", value: patch)
            #expect(mod.state["ms"] == 5 && mod.history(of: "ms") == [5])

            #expect(await !changes({ _ = mod.state }) { await mod.run("emit", value: patch) })
            #expect(mod.history(of: "ms") == [5, 5], "an unchanged number is still a sample: a flat line is data")
            #expect(await !changes({ _ = mod.state }) {
                await mod.run("quiet")
                mod.dismissError()
            })
            #expect(await changes({ _ = mod.recentRuns }) { await mod.run("quiet") }, "the run log changes on its own")

            #expect(await changes({ _ = mod.state }) { await mod.run("emit", value: #"{"ms": 6}"#) })
            #expect(mod.state["ms"] == 6 && mod.status == "steady")
        }
    }

    @Test func rendersAndEvaluatesAgainstTheCurrentState() async throws {
        try await withHarness { harness in
            let mod = try await harness.install(manifest(#"""
                "ui": [{"type": "text", "text": "{{n|fixed:1}} items", "when": "n > 1"}]
                """#))
            #expect(mod.render("{{n|fixed:1}} items") == " items" && !mod.evaluate("n > 1"))
            mod.setValue(2, for: "n")
            #expect(mod.render("{{n|fixed:1}} items") == "2.0 items" && mod.evaluate("n > 1"))
            mod.setValue(1, for: "n")
            #expect(mod.render("{{n|fixed:1}} items") == "1.0 items" && !mod.evaluate("n > 1"))
            for _ in 1...2 {
                #expect(mod.render("{{broken") == "{{broken", "text that does not parse stays as it is")
                #expect(!mod.evaluate("n >"), "an expression that does not parse is false")
            }
            #expect(mod.valueFormat("div:1000|fixed:1")?.string(for: 1234) == "1.2")
            #expect(mod.valueFormat("div:1000|fixed:1")?.string(for: 2500) == "2.5")
            #expect(mod.valueFormat("unknown") == nil)
        }
    }

    @Test func staticLiteralsDoNotObserveState() async throws {
        try await withHarness { harness in
            let mod = try await harness.install(emitter)
            #expect(await !changes({ _ = mod.render("Static Label") }) {
                mod.setValue(42, for: "ms")
            })
            #expect(await changes({ _ = mod.render("{{ms}}") }) {
                mod.setValue(43, for: "ms")
            })
        }
    }

    @Test func hiddenWidgetsObserveOnlyWhenConditionFlips() async throws {
        try await withHarness { harness in
            let mod = try await harness.install(manifest(#"""
                "widgets": [{"id": "w", "title": "W", "value": "{{ms}}", "when": "ms > 10"}]
                """#))
            #expect(mod.hiddenWidgets == ["w"])
            #expect(await !changes({ _ = mod.hiddenWidgets }) {
                mod.setValue(5, for: "ms")
            })
            #expect(await changes({ _ = mod.hiddenWidgets }) {
                mod.setValue(15, for: "ms")
            })
            #expect(mod.hiddenWidgets.isEmpty)
        }
    }

    @Test func modLookupByIDTracksObservationAcrossStoreLifecycle() async throws {
        let temporary = try TemporaryDirectory()
        let directories = ToolsyDirectories(root: temporary.url.appending(path: "Toolsy", directoryHint: .isDirectory))
        try writeMod(manifest(id: "demo", name: "V1"), in: temporary, folder: "Toolsy/Mods/demo")
        let store = ModStore(directories: directories, privileged: FakeHelper(), timing: EngineTiming(scale: 0.01))

        // start()
        #expect(await changes({ _ = store.mod(id: "demo") }) {
            await store.start()
        })
        #expect(store.mod(id: "demo")?.manifest.name == "V1")

        // reload()
        try temporary.write(manifest(id: "demo", name: "V2"), to: "Toolsy/Mods/demo/mod.json")
        #expect(try await changes({ _ = store.mod(id: "demo") }) {
            _ = try await store.reload("demo")
        })
        #expect(store.mod(id: "demo")?.manifest.name == "V2")

        // replace()
        let current = try #require(store.mod(id: "demo"))
        try temporary.write(manifest(id: "demo", name: "V3"), to: "Toolsy/Mods/demo/mod.json")
        #expect(try await changes({ _ = store.mod(id: "demo") }) {
            await current.close()
            _ = try await store.replace("demo", after: current)
        })
        #expect(store.mod(id: "demo")?.manifest.name == "V3")

        // drop()
        #expect(await changes({ _ = store.mod(id: "demo") }) {
            await store.drop("demo")
        })
        #expect(store.mod(id: "demo") == nil)
        await store.shutdown()
    }

    @Test func liveSliderDebouncesSaveAndFlushesOnClose() async throws {
        try await withHarness(scale: 1) { harness in
            let mod = try await harness.install(manifest(#"""
                "settings": {"volume": 0},
                "ui": [{"type": "slider", "label": "L", "bind": "volume", "min": 0, "max": 100, "live": true}]
                """#))
            let stateFile = harness.directories.state.appending(path: "demo.json")
            #expect(!FileManager.default.fileExists(atPath: stateFile.path(percentEncoded: false)))
            for v in 1...10 {
                mod.setValue(.number(Double(v)), for: "volume")
            }
            // Debounce has not fired yet, so nothing has been written to disk.
            #expect(!FileManager.default.fileExists(atPath: stateFile.path(percentEncoded: false)))
            // Unrelated service and refresh patches must not defeat live-slider save debouncing.
            mod.merge(["status": "playing", "cpu": 42], fromService: true)
            mod.merge(["status": "still playing"])
            #expect(!FileManager.default.fileExists(atPath: stateFile.path(percentEncoded: false)))
            #expect(mod.hasPendingSave)
            // Immediately reload/relaunch before the 0.3s debounce fires: close() must flush the latest value.
            await harness.relaunch()
            #expect(try harness.mod().state["volume"] == 10)
        }
    }

    @Test func ringBufferPreservesOldestToNewestOrderAndLogicalEquality() {
        var ring = DoubleRingBuffer(capacity: 3)
        #expect(ring.elements().isEmpty)
        ring.append(1)
        ring.append(2)
        #expect(ring.elements() == [1, 2])
        ring.append(3)
        #expect(ring.elements() == [1, 2, 3])
        ring.append(4)
        #expect(ring.elements() == [2, 3, 4])
        ring.append(5)
        ring.append(6)
        #expect(ring.elements() == [4, 5, 6])
        ring.append(7)
        #expect(ring.elements() == [5, 6, 7])

        // Wrapped [5, 6, 7] (head != 0) must equal an unwrapped buffer holding [5, 6, 7] (head == 0).
        var unwrapped = DoubleRingBuffer(capacity: 3)
        unwrapped.append(5)
        unwrapped.append(6)
        unwrapped.append(7)
        #expect(ring == unwrapped)

        var differentOrder = DoubleRingBuffer(capacity: 3)
        differentOrder.append(7)
        differentOrder.append(5)
        differentOrder.append(6)
        #expect(ring != differentOrder)
    }

    @Test func largeStandardErrorTailAlignsUTF8() {
        // > 32 KB with multi-byte UTF-8 characters spanning the 32 KB cut boundary.
        let prefix = String(repeating: "б", count: 20_000) // 40 000 bytes
        let suffix = "tail-end\n"
        let data = Data((prefix + suffix).utf8)
        let run = CommandRun(id: 1, command: "c", event: .command, started: Date(), duration: .zero, outcome: .succeeded, standardError: data)
        #expect(run.standardError.count == CommandRun.errorCharacters)
        #expect(run.standardError.hasSuffix(suffix))
        #expect(!run.standardError.contains("\u{FFFD}"))
    }

    /// `TOOLSY_BENCHMARK=1 swift test --filter renderingAPageOfFortyControls` prints how long 1 000
    /// renders of a page with 40 templated, conditional controls take, parsing every time as before
    /// and with the compiled sources.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOOLSY_BENCHMARK"] != nil))
    func renderingAPageOfFortyControls() async throws {
        try await withHarness { harness in
            let controls = (0..<40).map { #"{"type": "value", "label": "Metric \#($0)", "value": "{{m\#($0)|fixed:1|default:—}} of {{total|bytes}}", "when": "m\#($0) > 0 && !error"}"# }
            let mod = try await harness.install(manifest(#""ui": [\#(controls.joined(separator: ", "))]"#))
            for index in 0..<40 {
                mod.setValue(.number(Double(index) * 1.5), for: "m\(index)")
            }
            mod.setValue(123_456_789, for: "total")
            let templates = (0..<40).flatMap { ["Metric \($0)", "{{m\($0)|fixed:1|default:—}} of {{total|bytes}}"] }
            let expressions = (0..<40).map { "m\($0) > 0 && !error" }

            func page(_ render: (String) -> String, _ evaluate: (String) -> Bool) -> Int {
                var length = 0
                for (index, expression) in expressions.enumerated() where evaluate(expression) {
                    length += render(templates[2 * index]).count + render(templates[2 * index + 1]).count
                }
                return length
            }
            let state = mod.state
            let reparsing = { page({ try! ModTemplate($0).render(state) }, { try! ModExpression($0).evaluate(state) }) }
            let compiled = { page(mod.render, mod.evaluate) }
            #expect(reparsing() == compiled())

            let clock = ContinuousClock()
            let before = clock.measure { for _ in 0..<1_000 { _ = reparsing() } }
            let after = clock.measure { for _ in 0..<1_000 { _ = compiled() } }
            print("1 000 renders of 40 controls: parsing each time \(before), compiled once \(after)")
        }
    }
}

/// `Mod.recentRuns`: what ran, how it ended, never what it printed.
@MainActor @Suite struct RunLogTests {
    @Test func recordsEachRunWithoutItsOutput() async throws {
        try await withHarness { harness in
            let mod = try await harness.install(manifest(#"""
                "commands": {
                    "patch": {"shell": "echo '{\"secret\": 1}'; echo note >&2"},
                    "text": {"shell": "echo hello"},
                    "capture": {"shell": "echo '{\"a\": 1}'", "capture": "greeting"},
                    "fail": {"shell": "head -c 2500 /dev/zero | tr '\\0' e >&2; echo ' end' >&2; exit 3"},
                    "slow": {"shell": "sleep 5", "timeout": 0.2}
                }
                """#))
            for command in ["patch", "text", "capture", "fail", "slow", "undefined"] {
                await mod.run(command)
            }
            let runs = mod.recentRuns
            #expect(runs.map(\.command) == ["patch", "text", "capture", "fail", "slow", "undefined"])
            #expect(runs.map(\.outcome) == [
                .succeeded, .succeeded, .succeeded, .failed(exitCode: 3), .timedOut, .couldNotStart(#"Demo has no command "undefined"."#),
            ])
            #expect(runs.map(\.outputWasPatch) == [true, false, false, false, false, false])
            #expect(runs.allSatisfy { $0.event == .command })
            #expect(runs.map(\.id) == Array(1...6))
            #expect(runs[0].standardError == "note\n")
            #expect(runs[3].standardError.count == 2_000 && runs[3].standardError.hasSuffix("eee end\n"))
            #expect(runs[4].duration >= .milliseconds(150))
            #expect(runs.allSatisfy { !"\($0)".contains("secret") && !"\($0)".contains("hello") }, "output is never kept")
        }
    }

    @Test func keepsTheNewestTwenty() async throws {
        try await withHarness { harness in
            let mod = try await harness.install(manifest(#""commands": {"quick": {"shell": "true"}}"#))
            for _ in 1...25 {
                await mod.run("quick")
            }
            #expect(mod.recentRuns.map(\.id) == Array(6...25))
        }
    }

    @Test func recordsTheLifeOfTheService() async throws {
        try await withHarness { harness in
            let mod = try await harness.install(manifest(#"""
                "settings": {"host": "a"},
                "commands": {"watch": {"shell": ". ./svc.sh"}},
                "lifecycle": {"service": "watch"}
                """#), scripts: ["svc.sh": #"""
                    if [ ! -e "$TOOLSY_DATA_DIR/crashed" ]; then touch "$TOOLSY_DATA_DIR/crashed"; echo boom >&2; exit 3; fi
                    echo "{\"serving\": \"$TOOLSY_STATE_host\"}"; exec sleep 30
                    """#])
            await mod.setEnabled(true)
            try await eventually("running after the crash") { mod.state["serving"] == "a" }
            mod.setValue("b", for: "host")
            try await eventually("restarted for the setting") { mod.state["serving"] == "b" }
            let runs = mod.recentRuns
            #expect(runs.map(\.outcome) == [.started, .exited(status: 3), .restarted, .restarted], "stopping it on purpose is not an exit")
            #expect(runs.allSatisfy { $0.command == "watch" && $0.event == .service })
            #expect(runs[1].standardError == "boom\n")
        }
    }

    @Test func recordsARefusedPrivilegedRun() async throws {
        try await withHarness(helper: FakeHelper(status: .ready)) { harness in
            try writeMod(manifest(#""commands": {"root": {"shell": "true", "privileged": true}}"#),
                         in: harness.temporary, folder: "Toolsy/Mods/demo")
            await harness.relaunch()
            let mod = try harness.mod()
            await mod.run("root")
            #expect(mod.recentRuns.map(\.outcome) == [.refused])
        }
    }
}

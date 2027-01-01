import Darwin
import Foundation
import Testing
import ToolsyShared
@testable import Toolsy

struct ProtectionTests {
    private let test: CleanUpTestHome

    init() throws { test = try CleanUpTestHome() }

    /// The fixture reads path names only. It never opens a file from the list.
    private func model(_ script: String, updater: String? = nil, signatures: Bool = true) async throws -> ProtectionModel {
        let scanner = URL(filePath: test.outside + "/scanner")
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(secondsFromGMT: 0)
        stamp.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        let suffix = signatures ? "/12345/" + stamp.string(from: .now) : ""
        let version = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
            echo 'ClamAV 1.4.2\(suffix)'
            exit 0
        fi
        [ "$1" = "--file-list=/dev/stdin" ] || exit 2

        """
        try (version + script).write(to: scanner, atomically: true, encoding: .utf8)
        try #require(chmod(scanner.path, 0o700) == 0)
        let update = URL(filePath: test.outside + "/updater")
        if let updater {
            try ("#!/bin/sh\n" + updater).write(to: update, atomically: true, encoding: .utf8)
            try #require(chmod(update.path, 0o700) == 0)
        }
        let model = ProtectionModel(testHome: test.home, tools: ProtectionTools(scanner: scanner, updater: updater == nil ? nil : update))
        model.refresh()
        try await wait(model)
        try #require(model.canScan == signatures)
        return model
    }

    private func wait(_ model: ProtectionModel) async throws {
        try await test.waitUntil("protection finished") { !model.isBusy }
    }

    @Test func debugHomeNeverDiscoversOrRunsTools() throws {
        try test.file("bin/clamscan")
        let model = ProtectionModel(home: URL(filePath: test.home.path), isSimulated: true)
        model.refresh()
        model.update()
        model.checkMac()
        model.scan(.home)
        #expect(model.isIsolated && !model.isBusy && !model.canScan && !model.hasUpdater)
        #expect(model.protections.isEmpty && model.report == nil)
    }

    #if DEBUG
    @Test func eitherScratchOptionIsolatesAllSystemServices() {
        #expect(!LaunchOptions(arguments: ["Toolsy"]).usesSimulatedServices)
        for arguments in [["--data-root", test.home.path], ["--simulate-helper"], ["--simulate-helper", "--data-root", test.home.path]] {
            let options = LaunchOptions(arguments: ["Toolsy"] + arguments)
            #expect(options.usesSimulatedServices)
            #expect(ModNotifier.center(for: options) is LoggedNotifications)
        }
    }
    #endif

    @Test func missingToolsAndMissingDatabaseCannotScan() async throws {
        let missing = ProtectionModel(testHome: test.home, tools: nil)
        missing.refresh()
        try await wait(missing)
        guard case .missing = missing.engine else { Issue.record("expected missing ClamAV"); return }
        missing.scan(.home)
        #expect(!missing.isBusy && !missing.canScan && missing.report == nil)
        let noDatabase = try await model("exit 0", signatures: false)
        noDatabase.scan(.quick)
        #expect(noDatabase.report == nil && !noDatabase.hasUpdater)
    }

    @Test func stoppingBeforeDiscoveryDoesNotForgetInstalledTools() async throws {
        let model = try await model("exit 0", updater: "exit 0")
        model.refresh()
        model.cancel()
        try await wait(model)
        #expect(model.canScan && model.hasUpdater)
        model.update()
        model.cancel()
        try await wait(model)
        #expect(model.hasUpdater && !model.updateFailed)
    }

    @Test func readsTheLocalDatabaseDateConservatively() throws {
        let version = try #require(ClamVersion("ClamAV 1.4.2/12345/Sun Jan  7 00:00:00 2024\n"))
        #expect(version.engine == "1.4.2" && version.database == "12345")
        let day = Date(timeIntervalSince1970: 1_704_585_600)
        #expect(version.published == day)
        #expect(version.usable(at: day.addingTimeInterval(3600)))
        #expect(!version.usable(at: day.addingTimeInterval(8 * 86_400)))
        #expect(!version.usable(at: day.addingTimeInterval(-3600)))
        #expect(ClamVersion("ClamAV 1.4.2/12345/not a date")?.published == nil)
        #expect(ClamVersion("unrecognized output") == nil)
    }

    @Test func quickScanOnlySendsRiskAreasAndPreservesFindings() async throws {
        let file = try test.file("Downloads/--remove: report $(ignored)")
        try test.file("Desktop/second")
        try test.file("Library/LaunchAgents/third")
        try test.file("other")
        let model = try await model(#"""
        while IFS= read -r path; do
            case "$path" in
                */Downloads/*) printf '%s: Fixture.Match FOUND\n' "$path" ;;
                *) printf '%s: OK\n' "$path" ;;
            esac
        done < /dev/stdin
        exit 1
        """#)
        model.scan(.quick)
        try await wait(model)
        let report = try #require(model.report)
        #expect(report.complete && report.scanned == 3)
        #expect(report.findings.count == 1 && report.findings.items.first?.reason == "Fixture.Match")
        #expect(report.findings.items.first?.url?.path == file)
        #expect(test.exists(file))
    }

    @Test func skipsLinksUnsafeNamesAndPathsOutsideTheTestHome() async throws {
        try test.file("one")
        let outside = try test.file(test.outside + "/other")
        try test.link("link", to: outside)
        try test.file("line\nbreak")
        try test.file("empty", bytes: 0)
        let model = try await model(#"""
        while IFS= read -r path; do
            printf '%s: OK\n' "$path"
        done
        """#)
        model.scan(.selection, selection: [URL(filePath: test.home.path), URL(filePath: outside)])
        try await wait(model)
        let report = try #require(model.report)
        #expect(!report.complete && report.scanned == 1 && report.skipped.count == 4)
        #expect(report.errors.count == 0 && report.findings.count == 0)
    }

    @Test func encryptedAndOversizedAreNotMalwareFindings() async throws {
        try test.file("archive")
        try test.file("document")
        let model = try await model(#"""
        while IFS= read -r path; do
            case "$path" in
                */archive) printf '%s: Heuristics.Limits.Exceeded.MaxScanSize FOUND\n' "$path" ;;
                *) printf '%s: Heuristics.Encrypted.PDF FOUND\n' "$path" ;;
            esac
        done
        exit 1
        """#)
        model.scan(.home)
        try await wait(model)
        let report = try #require(model.report)
        #expect(!report.complete && report.scanned == 0 && report.skipped.count == 2)
        #expect(report.errors.count == 0 && report.findings.count == 0)
    }

    @Test func exitZeroWithoutAllResultsIsIncomplete() async throws {
        try test.file("a")
        try test.file("b")
        let model = try await model(#"""
        IFS= read -r path
        printf '%s: OK\n' "$path"
        """#)
        model.scan(.home)
        try await wait(model)
        let report = try #require(model.report)
        #expect(report.scanned == 1 && !report.complete && report.errors.count > 0)
    }

    @Test func failureCannotHideFindingsOrSupplyFinderPaths() async throws {
        try test.file("a")
        let model = try await model(#"""
        IFS= read -r path
        printf '%s: Fixture.Match FOUND\n' "$path"
        printf '/outside: Bogus FOUND\n'
        exit 2
        """#)
        model.scan(.home)
        try await wait(model)
        let report = try #require(model.report)
        #expect(!report.complete && report.findings.count == 1 && report.errors.count > 0)
        #expect(report.findings.items.first?.url?.path == test.path("a"))
    }

    @Test func cancellationKeepsResultsReceivedWhileRunning() async throws {
        try test.file("a")
        let model = try await model(#"""
        IFS= read -r path
        printf '%s: Fixture.Match FOUND\n' "$path"
        exec /bin/sleep 60
        """#)
        model.scan(.home)
        defer { model.cancel() }
        try await test.waitUntil("first finding") { model.report?.findings.count == 1 }
        #expect(model.isBusy)
        model.cancel()
        try await wait(model)
        let report = try #require(model.report)
        #expect(report.stopped && !report.complete && report.findings.count == 1)
    }

    @Test func excessiveOutputEndsTheScan() async throws {
        try test.file("a")
        let model = try await model("printf '%100000s' x")
        model.scan(.home)
        try await wait(model)
        let report = try #require(model.report)
        #expect(!report.complete && report.errors.count > 0)
    }

    @Test func fullPipesCanDrainWhileTheEngineStillNeedsInput() async throws {
        for n in 0..<4200 { try test.file(".hidden/\(n)", bytes: 1) }
        let model = try await model(#"""
        while IFS= read -r path; do
            printf '%s: OK\n' "$path"
        done < /dev/stdin
        """#)
        model.scan(.home)
        defer { model.cancel() }
        try await wait(model)
        let report = try #require(model.report)
        #expect(report.scanned == 4200 && report.complete && report.findings.count == 0)
    }

    @Test func longReportsKeepTheCountsAndMakeRoomForFindings() {
        var report = ProtectionReport(scope: .selection)
        for _ in 0..<500 { report.skipped.add("unreadable") }
        report.findings.add("Fixture.Match")
        #expect(report.skipped.items.count == 100 && report.skipped.count == 500)
        #expect(report.findings.items.count == 1)
    }

    @Test func skipReasonsIncludeEntriesBeyondTheDetailLimit() {
        var report = ProtectionReport(scope: .selection)
        for _ in 0..<120 { report.skipped.add("not local") }
        report.skipped.add("empty")
        report.findings.add("Fixture.Match")
        #expect(report.skipped.items.count == 100)
        #expect(report.skipped.reasons == ["not local": 120, "empty": 1])
        #expect(report.errors.reasons == nil && report.findings.reasons == nil)
    }

    @Test func repeatUsesOnlyTheOriginalSelectionAndClearingForgetsIt() async throws {
        let first = try test.file("selected/file")
        try test.file("elsewhere")
        let model = try await model(#"""
        while IFS= read -r path; do
            printf '%s: OK\n' "$path"
        done < /dev/stdin
        """#)
        model.scanAgain()
        #expect(!model.isBusy && model.report == nil)
        model.scan(.selection, selection: [URL(filePath: first)])
        model.clearReport()
        #expect(model.report != nil)
        try await wait(model)
        let original = try #require(model.report)
        #expect(original.complete && original.scanned == 1)
        try test.file("selected/later")
        model.scanAgain()
        try await wait(model)
        let repeated = try #require(model.report)
        #expect(repeated.started != original.started && repeated.scope == .selection)
        #expect(repeated.complete && repeated.scanned == 1)
        #expect(repeated.selection.map(\.path) == [first])
        model.clearReport()
        model.scanAgain()
        #expect(!model.isBusy && model.report == nil && test.exists(first))
    }

    @Test func updatesOnlyOnRequestAndReportsFailure() async throws {
        let model = try await model("exit 0", updater: "exit 56")
        #expect(model.updateMessage == nil && model.hasUpdater)
        model.update()
        try await wait(model)
        #expect(model.updateFailed && model.updateMessage?.contains("56") == true)
    }

    @Test func unknownSystemResponsesNeverMeanEnabled() {
        func result(_ code: Int32, _ text: String) -> CommandResult { .init(exitCode: code, stdout: Data(text.utf8)) }
        #expect(MacProtection.gatekeeper.state(from: result(0, "assessments enabled\n")) == .on)
        #expect(MacProtection.gatekeeper.state(from: result(2, "assessments enabled")) == .unknown)
        #expect(MacProtection.integrity.state(from: result(0, "System Integrity Protection status: disabled.")) == .off)
        #expect(MacProtection.integrity.state(from: result(0, "unknown (Custom Configuration)")) == .unknown)
        #expect(MacProtection.fileVault.state(from: result(1, "false")) == .off)
        #expect(MacProtection.fileVault.state(from: result(0, "false")) == .unknown)
    }
}

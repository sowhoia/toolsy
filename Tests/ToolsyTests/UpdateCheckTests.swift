import Foundation
import Testing
import ToolsyShared
@testable import Toolsy

private func version(_ tag: String) -> ReleaseVersion {
    guard let version = ReleaseVersion(tag) else {
        Issue.record("\(tag) is no version")
        return ReleaseVersion("0.0.0")!
    }
    return version
}

/// GitHub's answer for the latest release, cut down from a real one: the fields Toolsy reads among others it skips.
/// Without `assets`, the release has the files `scripts/release.sh` attaches.
private func answer(tag: String = "v1.2.0", page: String = "https://github.com/sowhoia/toolsy/releases/tag/v1.2.0",
                    assets: String? = nil) -> Data {
    Data("""
    {
      "url": "https://api.github.com/repos/sowhoia/toolsy/releases/447671848",
      "html_url": "\(page)",
      "id": 447671848,
      "author": {"login": "sowhoia", "type": "User"},
      "tag_name": "\(tag)",
      "target_commitish": "main",
      "name": "Toolsy 1.2.0",
      "draft": false,
      "prerelease": false,
      "published_at": "2026-11-16T22:01:00Z",
      "assets": \(assets ?? releaseAssets(tag: tag))
    }
    """.utf8)
}

/// The files of a release as GitHub lists them: the app's archive, its update signature and a mod.
private func releaseAssets(tag: String, folder: String = "https://github.com/sowhoia/toolsy/releases/download") -> String {
    let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    return """
    [{"name": "Toolsy-\(version).zip", "label": "", "size": 2974702, "content_type": "application/zip",
      "browser_download_url": "\(folder)/\(tag)/Toolsy-\(version).zip"},
     {"name": "Toolsy-\(version).zip.sig", "size": 241, "browser_download_url": "\(folder)/\(tag)/Toolsy-\(version).zip.sig"},
     {"name": "timer.toolsymod", "size": 4375, "browser_download_url": "\(folder)/\(tag)/timer.toolsymod"}]
    """
}

struct ReleaseVersionTests {
    @Test func numbersCompareAsNumbers() {
        #expect(version("1.10.0") > version("1.9.0"))
        #expect(version("2.0.0") > version("1.99.99"))
        #expect(version("1.1.1") > version("1.1.0"))
        #expect(version("v1.2.0") == version("1.2.0"))
        #expect(version("V1.2.0") == version("1.2.0"))
        #expect(version("1.2.0+build.7") == version("1.2.0"), "build metadata is not compared")
        #expect(version("v1.2.0").description == "1.2.0")
    }

    @Test func aPreReleaseComesBeforeItsRelease() {
        #expect(version("1.2.0-beta.1") < version("1.2.0"))
        #expect(!(version("v1.2.0-rc.1") > version("1.2.0")))
        // It is still newer than the release before it.
        #expect(version("1.2.0-beta.1") > version("1.1.0"))
        #expect(version("1.2.0-alpha") < version("1.2.0-alpha.1"))
        #expect(version("1.2.0-alpha.1") < version("1.2.0-beta"))
        #expect(version("1.2.0-beta.2") < version("1.2.0-beta.11"))
        #expect(version("1.2.0-beta.11") < version("1.2.0-rc.1"))
        #expect(version("1.2.0-1") < version("1.2.0-alpha"), "numbers before words")
        #expect(version("1.2.0-rc.1").description == "1.2.0-rc.1")
    }

    @Test func malformedTagsAreNoVersions() {
        for tag in ["", "v", "latest", "1", "1.2", "1.2.3.4", "1.x.0", "1..0", "1.02.0", "-1.2.0", " 1.2.0", "1.2.0 ",
                    "1.2.0-", "1.2.0-beta..1", "1.2.0-beta_1", "vv1.2.0", "１.2.0", "99999999999999999999.0.0",
                    "1.2.0-01", "1.2.0-00", "1.2.0-alpha.01"] {
            #expect(ReleaseVersion(tag) == nil, "\(tag)")
        }
        // Valid SemVer 2.0.0 prerelease identifiers: single "0" and alphanumeric identifiers starting with "0".
        for tag in ["1.2.0-0", "1.2.0-0a", "1.2.0-01a", "1.2.0-alpha.0", "1.2.0--1"] {
            #expect(ReleaseVersion(tag) != nil, "\(tag)")
        }
    }

    @Test func prereleaseOrderingIsAStrictWeakOrder() {
        // Numeric identifiers (digits only) come before alphanumeric identifiers (including "-1"),
        // even for numeric identifiers larger than Int.max.
        let ordered = [
            "1.2.0-0",
            "1.2.0-1",
            "1.2.0-2",
            "1.2.0-10",
            "1.2.0-999999999999999999999",
            "1.2.0--1",
            "1.2.0--2",
            "1.2.0-01a",
            "1.2.0-0a",
            "1.2.0-alpha",
            "1.2.0-alpha.0",
            "1.2.0-alpha.1",
            "1.2.0-beta",
            "1.2.0",
        ].map(version)

        for i in ordered.indices {
            #expect(!(ordered[i] < ordered[i]), "irreflexive: \(ordered[i])")
            for j in ordered.indices where i < j {
                #expect(ordered[i] < ordered[j], "\(ordered[i]) < \(ordered[j])")
                #expect(!(ordered[j] < ordered[i]), "asymmetric: \(ordered[j]) !< \(ordered[i])")
            }
        }
    }

    @Test func theRunningVersionIsOne() {
        #expect(ReleaseVersion(ToolsyVersion.current) != nil)
        #expect(UpdateChecker.running.description == ToolsyVersion.current)
    }
}

struct LatestReleaseTests {
    @Test func theAnswerGivesTheVersionAndItsPage() throws {
        let release = try UpdateCheck.release(from: answer(), status: 200)
        #expect(release.version == version("1.2.0"))
        #expect(release.page == URL(string: "https://github.com/sowhoia/toolsy/releases/tag/v1.2.0"))
    }

    @Test func anythingElseIsAFailureOfItsKind() {
        func failure(_ data: Data, status: Int = 200) -> UpdateCheckError? {
            do {
                _ = try UpdateCheck.release(from: data, status: status)
                return nil
            } catch {
                return error
            }
        }
        #expect(failure(answer(), status: 403) == .rateLimited)
        #expect(failure(answer(), status: 429) == .rateLimited)
        #expect(failure(Data(#"{"message": "Not Found"}"#.utf8), status: 404) == .unexpected("HTTP status 404"))
        #expect(failure(answer(), status: 500) == .unexpected("HTTP status 500"))
        #expect(failure(Data("<html>".utf8)) == .unexpected("not a release"))
        #expect(failure(Data(#"{"html_url": "https://github.com/sowhoia/toolsy"}"#.utf8)) == .unexpected("not a release"))
        #expect(failure(answer(tag: "nightly")) == .unexpected("tag nightly is no version"))
        // The Download button opens the page: only Toolsy's releases on GitHub, over HTTPS, with no port or userinfo.
        #expect(failure(answer(page: "http://github.com/sowhoia/toolsy/releases/tag/v1.2.0")) != nil)
        #expect(failure(answer(page: "https://github.com.example.net/sowhoia/toolsy/releases/tag/v1.2.0")) != nil)
        #expect(failure(answer(page: "file:///Applications")) != nil)
        #expect(failure(answer(page: "https://github.com/other/repo/releases/tag/v1.2.0")) != nil)
        #expect(failure(answer(page: "https://github.com/sowhoia/other/releases/tag/v1.2.0")) != nil)
        #expect(failure(answer(page: "https://github.com/sowhoia/toolsy/issues/1")) != nil)
        #expect(failure(answer(page: "https://user@github.com/sowhoia/toolsy/releases/tag/v1.2.0")) != nil)
        #expect(failure(answer(page: "https://user:pass@github.com/sowhoia/toolsy/releases/tag/v1.2.0")) != nil)
        #expect(failure(answer(page: "https://github.com:8443/sowhoia/toolsy/releases/tag/v1.2.0")) != nil)
        #expect(failure(answer(page: "https://github.com:443/sowhoia/toolsy/releases/tag/v1.2.0")) != nil)
        #expect(failure(answer(page: "https://github.com/sowhoia/toolsy/releases/../../other/repo")) != nil)
        #expect(failure(answer(page: "HTTPS://GITHUB.COM/sowhoia/toolsy/releases/tag/v1.2.0")) == nil)
    }

    @Test func theAnswerNamesTheFilesToolsyInstalls() throws {
        let release = try UpdateCheck.release(from: answer(), status: 200)
        #expect(release.package == UpdatePackage(
            archive: URL(string: "https://github.com/sowhoia/toolsy/releases/download/v1.2.0/Toolsy-1.2.0.zip")!,
            signature: URL(string: "https://github.com/sowhoia/toolsy/releases/download/v1.2.0/Toolsy-1.2.0.zip.sig")!,
            size: 2_974_702
        ))
    }

    @Test func aReleaseWithoutBothFilesIsDownloadedFromItsPage() throws {
        func package(_ assets: String) throws -> UpdatePackage? {
            try UpdateCheck.release(from: answer(assets: assets), status: 200).package
        }
        let archive = #"{"name": "Toolsy-1.2.0.zip", "size": 2974702, "browser_download_url": "https://github.com/sowhoia/toolsy/releases/download/v1.2.0/Toolsy-1.2.0.zip"}"#
        let signature = #"{"name": "Toolsy-1.2.0.zip.sig", "size": 241, "browser_download_url": "https://github.com/sowhoia/toolsy/releases/download/v1.2.0/Toolsy-1.2.0.zip.sig"}"#
        #expect(try package("[\(archive), \(signature)]") != nil)
        // Made by hand, as 1.0.0 was: the archive alone.
        #expect(try package("[\(archive)]") == nil)
        #expect(try package("[]") == nil)
        #expect(try package("null") == nil)
        // The files of another version.
        #expect(try UpdateCheck.release(from: answer(tag: "v1.3.0", assets: "[\(archive), \(signature)]"), status: 200).package == nil)
        // Files kept anywhere but this repository's releases, or not over HTTPS.
        for folder in ["https://github.com/someone/toolsy/releases/download", "http://github.com/sowhoia/toolsy/releases/download",
                       "https://objects.githubusercontent.com/sowhoia/toolsy/releases/download"] {
            #expect(try package(releaseAssets(tag: "v1.2.0", folder: folder)) == nil, "\(folder)")
        }
        // A file with fields missing spoils nothing else; one that says it is empty is no file.
        #expect(try package(#"[{"label": "notes"}, \#(archive), \#(signature)]"#) != nil)
        #expect(try package("[\(archive.replacingOccurrences(of: "2974702", with: "0")), \(signature)]") == nil)
    }

    @Test func connectionErrorsMeanOffline() {
        #expect(UpdateCheck.error(for: URLError(.notConnectedToInternet)) == .offline)
        #expect(UpdateCheck.error(for: URLError(.timedOut)) == .offline)
        #expect(UpdateCheck.error(for: URLError(.cannotFindHost)) == .offline)
        if case .unexpected = UpdateCheck.error(for: URLError(.badServerResponse)) {} else {
            Issue.record("a bad answer is not being offline")
        }
        #expect(UpdateCheckError.offline.message != UpdateCheckError.rateLimited.message)
    }

    @Test func eachNewVersionIsAnnouncedOnce() throws {
        let release = try UpdateCheck.release(from: answer(), status: 200)
        #expect(UpdateCheck.announces(release, running: version("1.1.0"), announced: nil))
        #expect(!UpdateCheck.announces(release, running: version("1.1.0"), announced: "1.2.0"))
        #expect(UpdateCheck.announces(release, running: version("1.1.0"), announced: "1.1.5"))
        #expect(!UpdateCheck.announces(release, running: version("1.2.0"), announced: nil), "not newer than the running one")
        #expect(!UpdateCheck.announces(release, running: version("1.3.0"), announced: nil))
        #expect(UpdateCheck.notification(for: release).title.contains("1.2.0"))
    }

    @Test func theRequestSaysNothingAboutTheUser() {
        let request = UpdateCheck.request()
        #expect(request.url == URL(string: "https://api.github.com/repos/sowhoia/toolsy/releases/latest"))
        #expect(request.httpMethod == "GET")
        #expect(request.allHTTPHeaderFields == [
            "Accept": "application/vnd.github+json",
            "User-Agent": "Toolsy/\(ToolsyVersion.current)",
            "Accept-Language": "en",
        ])
        #expect(!request.httpShouldHandleCookies)
        let configuration = UpdateCheck.session.configuration
        #expect(configuration.httpCookieStorage == nil && configuration.urlCache == nil && configuration.urlCredentialStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
    }
}

// MARK: - The checker

/// An activity the test fires by hand.
private final class FakeActivity: ScheduledActivity {
    let work: @MainActor () async -> Void
    private(set) var isValid = true

    init(work: @escaping @MainActor () async -> Void) {
        self.work = work
    }

    func invalidate() {
        isValid = false
    }
}

/// What the checker fetched, announced and scheduled; its closures hold this.
@MainActor
private final class UpdatesRecorder {
    var answers: [Result<(Data, Int), any Error>] = []
    var fetches = 0
    var announced: [String] = []
    var activities: [FakeActivity] = []

    func fetch() throws -> (Data, URLResponse) {
        fetches += 1
        let (data, status) = try answers.removeFirst().get()
        return (data, HTTPURLResponse(url: UpdateCheck.endpoint, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
private final class UpdatesFixture {
    let file = FileManager.default.temporaryDirectory.appending(path: "ToolsyUpdates-\(UUID().uuidString)/Settings.json")
    let recorder = UpdatesRecorder()
    private(set) var settings: AppSettings
    private(set) var checker: UpdateChecker

    init(running: String = "1.1.0", mayCheckAutomatically: Bool = true) {
        settings = AppSettings(file: file)
        checker = UpdatesFixture.checker(settings: settings, recorder: recorder, running: running, mayCheckAutomatically: mayCheckAutomatically)
    }

    /// Toolsy launched again on the same settings file, in `running` (updated or not).
    func relaunch(running: String = "1.1.0") {
        checker.stop()
        settings = AppSettings(file: file)
        checker = UpdatesFixture.checker(settings: settings, recorder: recorder, running: running, mayCheckAutomatically: true)
    }

    private static func checker(settings: AppSettings, recorder: UpdatesRecorder, running: String, mayCheckAutomatically: Bool) -> UpdateChecker {
        UpdateChecker(
            settings: settings, running: ReleaseVersion(running)!, mayCheckAutomatically: mayCheckAutomatically,
            fetch: { [recorder] in try recorder.fetch() },
            announce: { [recorder] release in recorder.announced.append(release.version.description) },
            schedule: { [recorder] work in
                let activity = FakeActivity(work: work)
                recorder.activities.append(activity)
                return activity
            }
        )
    }

    var scheduled: [FakeActivity] { recorder.activities.filter(\.isValid) }

    func cleanUp() {
        checker.stop()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())  // best effort: a temporary folder
    }
}

@MainActor
struct UpdateCheckerTests {
    @Test func automaticChecksAreScheduledOnlyWhileTheSettingIsOn() {
        let fixture = UpdatesFixture()
        #expect(fixture.checker.checksAutomatically, "on by default")
        #expect(fixture.scheduled.isEmpty, "nothing before the app starts it")
        fixture.checker.start()
        #expect(fixture.scheduled.count == 1)
        fixture.checker.checksAutomatically = false
        #expect(fixture.scheduled.isEmpty)
        #expect(!AppSettings(file: fixture.file).checksForUpdates, "the choice is saved")
        fixture.checker.checksAutomatically = true
        #expect(fixture.scheduled.count == 1)
        fixture.checker.stop()
        #expect(fixture.scheduled.isEmpty)
        #expect(fixture.recorder.fetches == 0, "scheduling asks GitHub nothing")
        fixture.cleanUp()
    }

    @Test func aRunWithoutTheNetworkSchedulesNothing() async {
        let fixture = UpdatesFixture(mayCheckAutomatically: false)
        fixture.checker.start()
        #expect(fixture.scheduled.isEmpty)
        // Asking is still possible.
        fixture.recorder.answers = [.success((answer(), 200))]
        await fixture.checker.checkNow()
        #expect(fixture.recorder.fetches == 1)
        fixture.cleanUp()
    }

    @Test func checkNowShowsWhatItFound() async {
        let fixture = UpdatesFixture()
        fixture.recorder.answers = [.success((answer(tag: "v1.1.0"), 200)), .success((answer(), 200))]
        await fixture.checker.checkNow()
        #expect(fixture.checker.status == .upToDate)
        await fixture.checker.checkNow()
        guard case .available(let release) = fixture.checker.status else {
            Issue.record("\(fixture.checker.status)")
            return
        }
        #expect(release.version.description == "1.2.0")
        #expect(fixture.recorder.announced.isEmpty, "the user sees it already")
        // A new version stays shown after leaving Settings.
        fixture.checker.dismissResult()
        #expect(fixture.checker.status == .available(release))
        fixture.cleanUp()
    }

    @Test func checkNowSaysWhyItFailed() async {
        let fixture = UpdatesFixture()
        fixture.recorder.answers = [.failure(URLError(.notConnectedToInternet)), .success((Data(), 403)), .success((Data("{}".utf8), 200))]
        await fixture.checker.checkNow()
        #expect(fixture.checker.status == .failed(UpdateCheckError.offline.message))
        await fixture.checker.checkNow()
        #expect(fixture.checker.status == .failed(UpdateCheckError.rateLimited.message))
        await fixture.checker.checkNow()
        #expect(fixture.checker.status == .failed(UpdateCheckError.unexpected("").message))
        // Leaving Settings forgets it.
        fixture.checker.dismissResult()
        #expect(fixture.checker.status == .idle)
        fixture.cleanUp()
    }

    @Test func anAutomaticCheckAnnouncesANewVersionOnceAndFailsSilently() async throws {
        let fixture = UpdatesFixture()
        fixture.checker.start()
        let activity = try #require(fixture.scheduled.first)
        fixture.recorder.answers = [.failure(URLError(.timedOut)), .success((answer(), 200)), .success((answer(), 200))]
        await activity.work()
        #expect(fixture.checker.status == .idle, "a failure the user did not ask about is only logged")
        await activity.work()
        await activity.work()
        #expect(fixture.recorder.announced == ["1.2.0"])
        #expect(fixture.checker.status == .available(try UpdateCheck.release(from: answer(), status: 200)))

        // Toolsy launched again: the same version is not announced again, a newer one is.
        fixture.relaunch()
        fixture.checker.start()
        let next = try #require(fixture.scheduled.last)
        fixture.recorder.answers = [.success((answer(), 200)), .success((answer(tag: "v1.3.0"), 200))]
        await next.work()
        await next.work()
        #expect(fixture.recorder.announced == ["1.2.0", "1.3.0"])
        fixture.cleanUp()
    }

    @Test func aNewerVersionSaysOnceThatToolsyWasUpdated() {
        let fixture = UpdatesFixture()
        #expect(fixture.checker.updatedFrom == nil, "the first run knows of no version before it")
        fixture.relaunch(running: "1.2.0")
        #expect(fixture.checker.updatedFrom == version("1.1.0"))
        fixture.checker.dismissUpdated()
        #expect(fixture.checker.updatedFrom == nil)
        fixture.relaunch(running: "1.2.0")
        #expect(fixture.checker.updatedFrom == nil, "said once")
        fixture.relaunch(running: "1.1.0")
        #expect(fixture.checker.updatedFrom == nil, "going back is no update")
        fixture.cleanUp()
    }

    @Test func anOfferPutAwayOnTheDashboardComesBackWithANewerVersion() throws {
        let fixture = UpdatesFixture()
        let release = try UpdateCheck.release(from: answer(), status: 200)
        #expect(fixture.checker.isOfferedOnDashboard(release))
        fixture.checker.putAwayOffer(of: release)
        #expect(!fixture.checker.isOfferedOnDashboard(release))
        fixture.relaunch()
        #expect(!fixture.checker.isOfferedOnDashboard(release), "the choice is saved")
        #expect(fixture.checker.isOfferedOnDashboard(try UpdateCheck.release(from: answer(tag: "v1.3.0"), status: 200)))
        fixture.cleanUp()
    }

    @Test func aVersionFoundByCheckNowIsNotAnnouncedLater() async throws {
        let fixture = UpdatesFixture()
        fixture.checker.start()
        fixture.recorder.answers = [.success((answer(), 200)), .success((answer(), 200))]
        await fixture.checker.checkNow()
        try await #require(fixture.scheduled.first).work()
        #expect(fixture.recorder.announced.isEmpty)
        fixture.cleanUp()
    }

    @Test func stoppingDuringAutomaticCheckDoesNotApplyOrAnnounce() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "ToolsyUpdates-\(UUID().uuidString)/Settings.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let settings = AppSettings(file: file)
        var announced: [String] = []
        var fetchContinuation: CheckedContinuation<(Data, URLResponse), any Error>?
        var activity: FakeActivity?
        let checker = UpdateChecker(
            settings: settings, running: version("1.1.0"),
            fetch: {
                try await withCheckedThrowingContinuation { continuation in
                    fetchContinuation = continuation
                }
            },
            announce: { announced.append($0.version.description) },
            schedule: { work in
                let fake = FakeActivity(work: work)
                activity = fake
                return fake
            }
        )
        checker.start()
        let work = try #require(activity?.work)
        let runningCheck = Task { await work() }
        while fetchContinuation == nil {
            await Task.yield()
        }
        checker.stop()
        let response = HTTPURLResponse(url: UpdateCheck.endpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!
        fetchContinuation?.resume(returning: (answer(), response))
        await runningCheck.value
        #expect(checker.status == .idle)
        #expect(announced.isEmpty)
    }
}

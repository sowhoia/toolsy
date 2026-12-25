import Darwin
import Foundation
import Testing
import ToolsyShared
@testable import Toolsy

struct ProcessPackageTests {
    private let xcode = "/Applications/Xcode.app"
    private func package(_ executable: String, responsible: String? = nil) -> ProcessRules.Package? {
        ProcessRules.package(of: executable) { responsible }
    }

    @Test func anExecutableBelongsToTheOutermostApp() {
        #expect(package("/Applications/Browser.app/Contents/Frameworks/Browser Helper.app/Contents/MacOS/Browser Helper") == .app("/Applications/Browser.app"))
        #expect(package("/usr/bin/clang") == nil)
        #expect(package("postgres") == nil)
    }

    @Test func aSimulatorIsOneProgram() {
        let runtime = "/private/var/run/com.apple.security.cryptexd/mnt/SimulatorRuntime/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 27.2.simruntime/Contents/Resources/RuntimeRoot"
        #expect(package(runtime + "/usr/libexec/backboardd") == .tool("Simulator"))
        #expect(package(runtime + "/Applications/MobileSafari.app/MobileSafari") == .tool("Simulator"), "an app of the device, not of the Mac")
        #expect(package("/Users/me/Library/Developer/CoreSimulator/Devices/1A2B/data/Containers/Bundle/Application/3C4D/Shop.app/Shop") == .tool("Simulator"))
        #expect(package("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/launchd_sim") == .tool("Simulator"))
        #expect(package(xcode + "/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator") == .tool("Simulator"),
                "the app that shows it: while that is in front, the device is in use")
    }

    @Test func pythonOfAFrameworkIsNoApp() {
        #expect(package("/opt/homebrew/Cellar/python@3.13/3.13.1/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python") == nil)
        #expect(package(xcode + "/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python") == nil)
        // The Python an app brings along is part of the app.
        #expect(package("/Applications/Editor.app/Contents/Frameworks/Python.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python")
                == .app("/Applications/Editor.app"))
    }

    @Test func xcodesToolsArePartOfItOnlyWhenItRunsThem() {
        let clang = xcode + "/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"
        #expect(package(clang) == nil)
        #expect(package(clang, responsible: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal") == nil)
        #expect(package(clang, responsible: xcode + "/Contents/Developer/usr/bin/xcodebuild") == nil)
        #expect(package(clang, responsible: xcode + "/Contents/MacOS/Xcode") == .app(xcode))
        #expect(package(xcode + "/Contents/Developer/Applications/Instruments.app/Contents/MacOS/Instruments") == .app(xcode))
        #expect(package(xcode + "/Contents/MacOS/Xcode") == .app(xcode))
    }

    @Test func aToolInAFolderPerVersionIsNamedWithoutIt() {
        #expect(package("/Users/anna/.local/share/claude/versions/2.1.0@5f3a/claude.app/Contents/MacOS/claude") == .tool("claude"))
        #expect(package("/Users/anna/.cache/puppeteer/chrome/mac_arm-131.0.6778.85/Chrome for Testing.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
                == .tool("Chrome for Testing"))
        // One or the other alone is an app like any other.
        #expect(package("/Users/anna/.apps/Notes.app/Contents/MacOS/Notes") == .app("/Users/anna/.apps/Notes.app"))
        #expect(package("/Applications/Editor 1.2/Editor.app/Contents/MacOS/Editor") == .app("/Applications/Editor 1.2/Editor.app"))
    }

    @Test func theMainProgramOfAnAppIsTold() {
        #expect(ProcessRules.wrapper(of: "/Applications/Notes.app/Contents/MacOS/Notes") == "/Applications/Notes.app")
        #expect(ProcessRules.wrapper(of: xcode + "/Contents/Developer/usr/bin/git") == nil)
        #expect(ProcessRules.wrapper(of: "git") == nil)
    }
}

struct ProcessRoleTests {
    private func role(_ executable: String, isInApp: Bool = false, otherUser: Bool = false, toolsys: Bool = false) -> ProcessRole {
        ProcessRules.role(of: executable, isInApp: isInApp, isOfAnotherUser: otherUser, isToolsys: toolsys)
    }

    @Test func whatIsTheUsersCanBeControlled() {
        #expect(role("/Applications/Notes.app/Contents/MacOS/Notes", isInApp: true) == .app)
        #expect(role("/opt/homebrew/bin/node") == .program)
        #expect(role("/bin/zsh") == .program)
        #expect(role("/usr/bin/yes") == .program)
        #expect(role("node") == .program, "its file is gone")
        // Apps that come with macOS, Safari in a volume of its own, and the real place of everything of the user's.
        for app in ["/System/Applications/Mail.app/Contents/MacOS/Mail",
                    "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari",
                    "/System/Library/CoreServices/Applications/Archive Utility.app/Contents/MacOS/Archive Utility",
                    "/System/Volumes/Data/Applications/Notes.app/Contents/MacOS/Notes"] {
            #expect(role(app, isInApp: true) == .app, "\(app)")
        }
        #expect(ProcessRole.app.isControllable && ProcessRole.program.isControllable)
    }

    @Test func macOSItselfOtherUsersAndToolsyAreLeftAlone() {
        for part in ["/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
                     "/usr/libexec/secd", "/usr/sbin/distnoted", "/sbin/launchd", "/Library/Apple/System/Library/CoreServices/XProtect.app/Contents/MacOS/XProtect"] {
            #expect(role(part, isInApp: part.contains(".app/")) == .system, "\(part)")
        }
        #expect(role("/opt/homebrew/bin/node", otherUser: true) == .otherUser)
        #expect(role("/opt/homebrew/bin/openvpn", toolsys: true) == .toolsy)
        #expect(role("/opt/homebrew/bin/node", otherUser: true, toolsys: true) == .otherUser)
        for role in [ProcessRole.system, .otherUser, .toolsy] { #expect(!role.isControllable) }
    }
}

struct ProcessGroupIDTests {
    /// The settings keep these: a change of any of them would forget what the user chose.
    @Test func idsAreWhatTheSettingsKeep() {
        #expect(ProcessRules.id(of: .bundle("/Applications/Safari.app")) == "/Applications/Safari.app")
        #expect(ProcessRules.id(of: .program(ProgramName(name: "ffmpeg"), role: .program)) == "program:ffmpeg")
        #expect(ProcessRules.id(of: .program(ProgramName(name: "vite", interpreter: "node"), role: .program)) == "program:node/vite")
        #expect(ProcessRules.id(of: .program(ProgramName(name: "@angular/cli", interpreter: "node"), role: .program)) == "program:node/@angular/cli")
        #expect(ProcessRules.id(of: .program(ProgramName(name: "secd"), role: .system)) == "system:secd")
        #expect(ProcessRules.id(of: .program(ProgramName(name: "launchd"), role: .otherUser)) == "otherUser:launchd")
        #expect(ProcessRules.id(of: .program(ProgramName(name: "timer", interpreter: "bash"), role: .toolsy)) == "toolsy:bash/timer")
    }
}

struct LeftRunningTests {
    private func isLeftRunning(parent: pid_t = 1, byLaunchd: Bool? = false, hasExecuted: Bool = true, _ executable: String = "/opt/homebrew/bin/node") -> Bool {
        ProcessRules.isLeftRunning(ProcessReading(
            key: ProcessKey(pid: 100, start: 1), identity: ProcessIdentity(executable: executable, isStartedByLaunchd: byLaunchd),
            footprint: 0, cpuTime: 0, parent: parent, hasExecuted: hasExecuted
        ))
    }

    @Test func whatOutlivedItsParentIsLeftRunning() {
        #expect(isLeftRunning())
        #expect(!isLeftRunning(parent: 99), "what started it still runs")
    }

    @Test func whatLaunchdStartedIsNot() {
        #expect(!isLeftRunning(byLaunchd: true), "a launch agent, a brew service, an app opened from the Dock")
        #expect(!isLeftRunning(byLaunchd: nil), "nobody knows")
    }

    @Test func norWhatMeantToStay() {
        #expect(!isLeftRunning(hasExecuted: false), "tmux makes a copy of itself without a terminal")
        #expect(!isLeftRunning("/usr/libexec/secd"), "part of macOS")
        #expect(!isLeftRunning("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/launchd_sim"))
    }
}

struct ToolsyPresenceTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyPresence-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test func whatLiesInTheDataFolderIsToolsys() throws {
        let data = root.appending(path: "Data", directoryHint: .isDirectory), link = root.appending(path: "Link")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: data)
        // The kernel tells real paths: the temporary folder itself is behind a link.
        let real = try #require(realpath(data.path(percentEncoded: false), nil).map { path in
            defer { free(path) }
            return String(cString: path)
        })
        for given in [data, link] {
            let toolsy = ToolsyPresence(pid: 1_000, dataRoot: given)
            #expect(toolsy.holds(real) && toolsy.holds(real + "/Mods/vpn/bin/tunnel"))
            #expect(!toolsy.holds(real + "base/thing") && !toolsy.holds("/") && !toolsy.holds(""))
        }
    }

    @Test func aCopyOfToolsyIsKnownByItsIdentifier() throws {
        func app(_ name: String, identifier: String) throws -> String {
            let bundle = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bundle.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
            try Data().write(to: bundle.appending(path: "Contents/MacOS/Toolsy"))
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
                .write(to: bundle.appending(path: "Contents/Info.plist"))
            return bundle.path(percentEncoded: false)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(ToolsyPresence.isToolsy(bundle: try app("Toolsy copy.app", identifier: ToolsyPaths.bundleIdentifier)))
        #expect(!ToolsyPresence.isToolsy(bundle: try app("Other.app", identifier: "com.example.toolsy")))
        #expect(!ToolsyPresence.isToolsy(bundle: "/System/Applications/Calculator.app"))
    }
}

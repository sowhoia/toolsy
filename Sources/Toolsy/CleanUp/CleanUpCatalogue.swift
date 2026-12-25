import Foundation

/// Every place Clean Up knows, all of them below the home folder. A place is in here only when the program that fills it
/// says, in its documentation or its source, that it makes the contents again; what else such a program keeps beside them is
/// named by the rule and stays.
///
/// Left out on purpose, because removing them costs somebody something: pnpm's store (projects and global tools are links
/// into it), Maven's repository (holds what was installed by hand), npm's `_npx`, pnpm's `dlx` and Corepack (tools run from
/// there), Zig's and Dart's global caches (projects refer into them), Docker, Ollama and LM Studio (collections, not caches).
nonisolated enum CleanUpCatalogue {
    /// In the order of the page. Environment variables that move a cache elsewhere are not followed.
    static func rules() -> [CleanUpRule] {
        xcode + packages + testBrowsers + models + [AppCaches.apps, AppCaches.others, OldLogs.rule]
    }

    private static var xcode: [CleanUpRule] {
        [XcodeCaches.projects, XcodeCaches.shared, XcodeCaches.simulators, XcodeCaches.buildServer, XcodeCaches.deviceSupport]
    }

    // MARK: Packages

    private static var packages: [CleanUpRule] {
        let downloaded = String(localized: "Downloaded again when needed.")
        let compiled = String(localized: "The next build takes longer.")
        return [
            // “Strictly a cache”: npm checks what it reads and fetches what is missing.
            folder("npm", "npm", downloaded, ".npm/_cacache"),
            folder("yarn", "Yarn", downloaded, "Library/Caches/Yarn"),
            folder("yarn-berry", "Yarn 2+",
                   String(localized: "Projects that run straight from it (Plug’n’Play) stop working until you run “yarn install” in them."),
                   ".yarn/berry/cache", preselection: .never),
            // The descriptions of packages only.
            CleanUpRule(id: "pnpm", section: .packages, title: "pnpm", cost: downloaded, preselection: .always) { context in
                let cache: CleanUpPath = "Library/Caches/pnpm"
                let versions = context.names(in: cache).filter { $0.wholeMatch(of: /v\d+/) != nil }.compactMap(cache.appending)
                return ([cache] + versions).map { path in
                    CleanUpCandidate(path: path, title: "pnpm", detail: path == cache ? nil : path.name,
                                     contents: .only { $0.hasPrefix("metadata") })
                }
            },
            // `links` holds packages that projects link to. A program run without an install loads its packages from here.
            folder("bun", "Bun", downloaded, ".bun/install/cache", contents: .all(except: ["links"]), programs: ["bun"]),
            folder("pip", "pip", downloaded, "Library/Caches/pip"),
            // Tools started with `uvx` run from it, and their uv holds the lock as long as they do.
            folder("uv", "uv", downloaded, ".cache/uv", contents: .all(except: [".lock"]),
                   programs: ["uv", "uvx"], locks: [".cache/uv/.lock"]),
            // Beside these are Poetry's virtual environments, which projects run from.
            folder("poetry", "Poetry", downloaded, "Library/Caches/pypoetry", contents: .only(["cache", "artifacts"])),
            folder("homebrew", "Homebrew", downloaded, "Library/Caches/Homebrew/downloads"),
            folder("cocoapods", "CocoaPods", downloaded, "Library/Caches/CocoaPods", contents: .only(["Pods"])),
            // Projects work on copies of these.
            folder("swiftpm", String(localized: "Swift packages"), downloaded, "Library/Caches/org.swift.swiftpm",
                   contents: .only(["repositories", "registry", "artifacts", "prebuilts", "manifests", "package-metadata"]),
                   programs: ["swift-build", "swift-package", "swift-run", "swift-test", "xcodebuild"]),
            folder("carthage", "Carthage", compiled, "Library/Caches/org.carthage.CarthageKit",
                   contents: .only(["binaries", "dependencies", "DerivedData"]), programs: ["carthage"]),
            // Cargo restores any part of it. Its builds hold the second lock, downloads the first.
            CleanUpRule(id: "cargo", section: .packages, title: "Cargo", cost: downloaded, preselection: .always,
                        programs: ["cargo", "clippy-driver", "rust-analyzer", "rustc", "rustdoc"],
                        locks: [".cargo/.package-cache", ".cargo/.package-cache-mutate"]) { _ in
                [
                    CleanUpCandidate(path: ".cargo/registry", title: String(localized: "Crates"),
                                     contents: .only(["cache", "index", "src"])),
                    CleanUpCandidate(path: ".cargo/git", title: String(localized: "Git dependencies"),
                                     contents: .only(["checkouts", "db"])),
                ]
            },
            // `go clean -cache` as well leaves everything that has no name of two hexadecimal digits: `fuzz` holds what a
            // fuzzer has found.
            folder("go-build", String(localized: "Go builds"), compiled, "Library/Caches/go-build",
                   contents: .only { $0.wholeMatch(of: /[0-9a-f]{2}/) != nil }, programs: goPrograms),
            folder("go-modules", String(localized: "Go modules"), downloaded, "go/pkg/mod",
                   programs: goPrograms, isReadOnlyOnPurpose: true),
            CleanUpRule(id: "gradle", section: .packages, title: "Gradle",
                        cost: String(localized: "Downloaded again by the next build, which takes longer."),
                        preselection: .always, programs: ["gradle"]) { _ in
                [
                    CleanUpCandidate(path: ".gradle/caches", title: String(localized: "Dependencies and build caches")),
                    CleanUpCandidate(path: ".gradle/wrapper/dists", title: String(localized: "Versions of Gradle")),
                ]
            },
            // Beside these are `location_data`, where scripts store their data, and the history of the prompt.
            folder("deno", "Deno", downloaded, "Library/Caches/deno",
                   contents: .only { ["deps", "dl", "gen", "npm", "registries", "remote"].contains($0) || $0.contains("_cache_v") },
                   programs: ["deno"]),
            folder("composer", "Composer", downloaded, "Library/Caches/composer", contents: .only(["files", "repo", "vcs"])),
            folder("nuget-downloads", String(localized: "NuGet downloads"), downloaded, ".local/share/NuGet/v3-cache"),
            folder("nuget-packages", String(localized: "NuGet packages"),
                   String(localized: "Projects use them from there: the next build of each downloads them again, and without a connection fails."),
                   ".nuget/packages", preselection: .never, programs: ["dotnet"]),
            CleanUpRule(id: "electron", section: .packages, title: "Electron", cost: downloaded, preselection: .always) { _ in
                [
                    CleanUpCandidate(path: "Library/Caches/electron", title: "Electron"),
                    CleanUpCandidate(path: "Library/Caches/electron-builder", title: "electron-builder"),
                ]
            },
            folder("node-gyp", "node-gyp", downloaded, "Library/Caches/node-gyp"),
            // While a hook runs, `patch…` beside these holds the user's changes that are not committed yet.
            folder("pre-commit", "pre-commit",
                   String(localized: "The next commit in each project sets up its hooks again, which takes minutes and a connection."),
                   ".cache/pre-commit", preselection: .never, contents: .only { $0 == "db.db" || $0.hasPrefix("repo") }),
            folder("ccache", "ccache", compiled, "Library/Caches/ccache", preselection: .never,
                   contents: .all(except: ["ccache.conf"]), programs: ["ccache"]),
            folder("sccache", "sccache", compiled, "Library/Caches/Mozilla.sccache", preselection: .never, programs: ["sccache"]),
        ]
    }

    private static let goPrograms: Set<String> = ["go", "golangci-lint", "gopls"]

    // MARK: Browsers for tests, models

    private static var testBrowsers: [CleanUpRule] {
        [
            // `mcp-…` beside them are profiles somebody is signed in with, and `.links` says which projects use what.
            children("playwright", "Playwright",
                     String(localized: "Tests need them: get them again with “npx playwright install”."),
                     of: "Library/Caches/ms-playwright") {
                $0.wholeMatch(of: /(chromium|chrome|firefox|webkit|ffmpeg|msedge)[a-z_]*-\d+/) != nil ? $0 : nil
            },
            folder("puppeteer", "Puppeteer",
                   String(localized: "Tests need them: get them again with “npx puppeteer browsers install”."),
                   ".cache/puppeteer", preselection: .never,
                   contents: .only(["chrome", "chrome-headless-shell", "chromedriver", "chromium", "firefox"]), section: .models),
            children("cypress", "Cypress", String(localized: "Tests need it: get it again with “npx cypress install”."),
                     of: "Library/Caches/Cypress") {
                $0.wholeMatch(of: /\d+\.\d+\.\d+.*/) != nil ? $0 : nil
            },
            folder("selenium", "Selenium", String(localized: "Downloaded again by the next test that needs it."), ".cache/selenium",
                   preselection: .never, contents: .all(except: ["se-config.toml"]), section: .models),
        ]
    }

    private static var models: [CleanUpRule] {
        let cost = String(localized: "Downloaded again by the next program that needs it, if it is still published. That can take hours.")
        return [
            // Only repositories: beside them are locks, and next to `hub` the user's access token.
            children("huggingface", "Hugging Face", cost, of: ".cache/huggingface/hub") { name in
                let kinds = [("models--", ""), ("datasets--", "datasets/"), ("spaces--", "spaces/")]
                guard let (prefix, kind) = kinds.first(where: { name.hasPrefix($0.0) }) else { return nil }
                return kind + name.dropFirst(prefix.count).replacing("--", with: "/")
            },
            folder("whisper", "Whisper", cost, ".cache/whisper", preselection: .never, section: .models),
            folder("torch", "PyTorch Hub", cost, ".cache/torch/hub/checkpoints", preselection: .never, section: .models),
        ]
    }

    // MARK: Building blocks

    /// A place that is one item.
    private static func folder(
        _ id: String, _ title: String, _ cost: String, _ path: CleanUpPath, preselection: CleanUpPreselection = .always,
        contents: CleanUpContents = .everything, programs: Set<String> = [], locks: [CleanUpPath] = [],
        isReadOnlyOnPurpose: Bool = false, section: CleanUpSection.Kind = .packages
    ) -> CleanUpRule {
        CleanUpRule(id: id, section: section, title: title, cost: cost, preselection: preselection,
                    programs: programs, locks: locks, isReadOnlyOnPurpose: isReadOnlyOnPurpose) { _ in
            [CleanUpCandidate(path: path, title: title, contents: contents)]
        }
    }

    /// A place with an item for every folder in it that `title` has a title for. Never chosen beforehand: the user has to
    /// fetch these again or wait long.
    private static func children(
        _ id: String, _ title: String, _ cost: String, of parent: CleanUpPath, title name: @escaping @Sendable (String) -> String?
    ) -> CleanUpRule {
        CleanUpRule(id: id, section: .models, title: title, cost: cost, preselection: .never) { context in
            context.names(in: parent).compactMap { child in
                guard let title = name(child), let path = parent.appending(child) else { return nil }
                return CleanUpCandidate(path: path, title: title, removesFolder: true)
            }
        }
    }
}

import Foundation

/// What a program outside apps is called. Part of its group's id, which is saved in the settings (`ProcessRules.id`), so it
/// must come out the same the next time the program starts, and after an update of it.
nonisolated struct ProgramName: Hashable, Sendable {
    /// "vite", "uvicorn", "ffmpeg".
    var name: String
    /// What runs it when that is not the program itself: "node" for "vite". Nil for any other program, and for an interpreter
    /// that does not tell what it runs, which is then the program.
    var interpreter: String?
}

/// Names a program after what a person started: its executable or, when that only runs others, the script it was given.
/// Pure, so that the rules can be tested on made-up command lines.
nonisolated enum ProgramNaming {
    /// The name of a program and the script it came from.
    struct Result: Equatable, Sendable {
        var program: ProgramName
        /// The script's full path when its name was taken from a file. Tells whether it is one of a mod's; never shown.
        var script: String?
    }

    /// Of the arguments nothing is returned but the script. They are asked for only when the executable is an interpreter,
    /// and the working directory only when the script's path starts from it.
    static func name(executable: String, home: String = NSHomeDirectory(), arguments: () -> [String],
                     workingDirectory: () -> String?) -> Result {
        guard let interpreter = Interpreter.named(ProcessGrouping.executableName(of: executable)) else {
            return Result(program: ProgramName(name: clean(name(ofExecutable: executable, home: home)) ?? "?"))
        }
        let arguments = arguments()
        var script: String?
        let name: String?
        if let title = title(in: arguments) {
            name = self.name(ofTitle: title)
        } else {
            switch interpreter.script(in: arguments.dropFirst()) {
            case .file(let file):
                let path = Path(file, in: file.hasPrefix("/") || file.contains("://") ? nil : workingDirectory(), home: home)
                script = path.isLocal ? path.text : nil
                name = self.name(ofScript: path)
            case .module(let module):
                name = self.name(ofModule: module, in: workingDirectory, home: home)
            case .package(let package):
                name = self.name(ofPackage: package)
            case .mainClass(let mainClass):
                let words = mainClass.split(separator: ".").map(String.init)
                name = words.last { !isGeneric($0) } ?? words.last
            case nil:
                name = nil
            }
        }
        guard let name = name.flatMap(clean), name.lowercased() != interpreter.name else {
            return Result(program: ProgramName(name: interpreter.name), script: script)
        }
        return Result(program: ProgramName(name: name, interpreter: interpreter.name), script: script)
    }

    // MARK: Executables

    /// The name of its file, without a version. A file that is called nothing but its version (`claude/versions/2.1.0`) is
    /// named by the folder that says what it is.
    private static func name(ofExecutable executable: String, home: String) -> String {
        let file = ProcessGrouping.executableName(of: executable)
        guard isVersion(file), executable.hasPrefix("/") else { return withoutVersion(file) }
        return Path(executable, in: nil, home: home).tellingFolder ?? file
    }

    // MARK: Titles

    /// What a program wrote over its arguments (`process.title`, `setproctitle`) for `ps` to show: the first argument is the
    /// title, and nothing is left of the others. Nil when the arguments are still those it was started with, by the name of
    /// the interpreter ("node", "/opt/homebrew/bin/python3", "-zsh" for a login shell).
    private static func title(in arguments: [String]) -> String? {
        guard let first = arguments.first, !first.isEmpty, arguments.dropFirst().allSatisfy(\.isEmpty) else { return nil }
        let command = ProcessGrouping.executableName(of: first.hasPrefix("-") ? String(first.dropFirst()) : first)
        return Interpreter.named(command) == nil ? first : nil
    }

    /// The first word: "next-server (v16.4.5)", "puma 6.4 (tcp://localhost:3000)", "gunicorn: master [shop]". npm shows all it
    /// was called with, secrets included ("npm exec …"), so no more than that is taken. Nil when it is no name.
    private static func name(ofTitle title: String) -> String? {
        let words = title.split { $0.isWhitespace || "()[]:,".contains($0) }
        guard let first = words.first else { return nil }
        // "node (vitest 1)"
        let word = Interpreter.named(String(first)) != nil && title.contains("(") ? words.dropFirst().first ?? first : first
        let isName = word.contains { $0.isLetter } && !isVersion(word)
            && word.allSatisfy { $0.isLetter || $0.isNumber || "-_.+".contains($0) } && word.first != "-"
        return isName ? String(word) : nil
    }

    // MARK: Scripts

    private static func name(ofScript path: Path) -> String? {
        guard let file = path.components.last else { return nil }
        let name = withoutVersion(withoutExtension(file))
        guard name.isEmpty || isGeneric(name) || isVersion(name) else { return name }
        return path.package ?? path.tellingFolder ?? (name.isEmpty ? file : name)
    }

    /// `python -m uvicorn`; `python -m app.main` says as little as `main.py`.
    private static func name(ofModule module: String, in workingDirectory: () -> String?, home: String) -> String? {
        var words = module.split(separator: ".").map(String.init)
        if words.count > 1, words.last == "__main__" { words.removeLast() }
        guard words.allSatisfy({ isGeneric($0) }), let folder = workingDirectory() else { return words.joined(separator: ".") }
        return Path(".", in: folder, home: home).ownOrTellingFolder ?? words.joined(separator: ".")
    }

    /// `@angular/cli@20` → `@angular/cli`, `cowsay@1.5.0/cowthink` → `cowsay`.
    private static func name(ofPackage specifier: String) -> String? {
        let parts = specifier.split(separator: "/")
        guard let first = parts.first else { return nil }
        guard first.hasPrefix("@") else { return withoutTag(first) }
        return parts.count > 1 ? "\(first)/\(withoutTag(parts[1]))" : nil
    }

    private static func withoutTag(_ package: Substring) -> String {
        String(package.prefix { $0 != "@" })
    }

    // MARK: Words

    /// Files so many programs are started from that the name says nothing, and the folders that only sort a program's files.
    private static let generic: Set<String> = [
        "index", "main", "__main__", "__init__", "cli", "server", "app", "application", "start", "run", "runner", "bin",
        "mod", "entry", "entrypoint", "worker", "process", "processchild", "child", "manage", "artisan", "console", "dev",
        "serve", "launch", "launcher", "script", "program", "bootstrap", "init", "setup", "default", "module", "command",
        "wsgi", "asgi", "test", "tests", "bundle", "dist", "build", "src", "source", "sources", "lib", "libs", "libexec",
        "out", "output", ".bin", "versions", "version", "current", "latest", "release", "debug", "target", "scripts", "tools",
        "node_modules", "contents", "resources", "macos",
    ]

    /// Folders of the Mac and those people keep their work in: not what a program is called either.
    private static let places: Set<String> = [
        "users", "volumes", "private", "tmp", "var", "opt", "usr", "local", "homebrew", "cellar", "etc", "share", "library",
        "system", "applications", "application support", "caches", "desktop", "documents", "downloads", "developer",
        "projects", "code", "repos", "site-packages", "t",
    ]

    private static func isGeneric(_ name: String) -> Bool {
        generic.contains(name.lowercased())
    }

    /// Without the extension of a script: "vite.js" → "vite".
    private static func withoutExtension(_ file: String) -> String {
        guard let dot = file.lastIndex(of: "."),
              Interpreter.scriptExtensions.contains(file[file.index(after: dot)...].lowercased()) else { return file }
        return String(file[..<dot])
    }

    /// "2.1.0", "v22", "1.0.0-beta.1", "2.1.0@5f3a".
    static func isVersion(_ text: some StringProtocol) -> Bool {
        let number = text.drop { $0 == "v" || $0 == "V" }.prefix { $0.isASCII && $0.isNumber || $0 == "." }
        guard text.count - number.count <= 1 || number.contains("."), !number.contains(".."),
              number.first?.isNumber == true, number.last?.isNumber == true else { return false }
        let rest = text.drop { $0 == "v" || $0 == "V" }.dropFirst(number.count)
        return rest.isEmpty || number.contains(".") && "-+@_".contains(rest[rest.startIndex])
    }

    /// A version, or a name that ends in one: "2.1.0", "yarn-4.1.0".
    static func hasVersion(_ text: some StringProtocol) -> Bool {
        isVersion(text) || withoutVersion(String(text)).count < text.count
    }

    /// "yarn-4.1.0" → "yarn", "std@0.200.0" → "std". A single number stays: "clang-17".
    private static func withoutVersion(_ name: String) -> String {
        for index in name.indices.dropFirst() where "-_@".contains(name[index]) {
            let rest = name[name.index(after: index)...]
            if rest.prefix(while: { !"-+@_".contains($0) }).contains("."), isVersion(rest) { return String(name[..<index]) }
        }
        return name
    }

    /// Longer than any name a person gives; the rest of one is cut off.
    static let longestName = 60

    /// The name as it can be shown and saved: one line, of a sane length, without characters that cannot be seen or that turn
    /// the text around them. Nil when nothing is left.
    static func clean(_ name: String) -> String? {
        let visible = name.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
        let trimmed = String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespaces)
        // By scalars, as one character can be made of thousands.
        let cut = String(String.UnicodeScalarView(trimmed.unicodeScalars.prefix(longestName)))
            .trimmingCharacters(in: .whitespaces)
        return cut.isEmpty ? nil : cut
    }

    // MARK: Paths

    /// The path or address of a script, taken apart to find what it belongs to.
    private struct Path {
        var components: [String]
        /// On this Mac rather than at an address on the internet.
        var isLocal = true
        /// How many of the components only say where on the Mac something is: the home folder, the name of a volume.
        private var whereabouts = 0

        var text: String { "/" + components.joined(separator: "/") }

        init(_ path: String, in directory: String?, home: String) {
            var text = path
            if let scheme = path.range(of: "://") {
                isLocal = path.hasPrefix("file:")
                text = "/" + path[scheme.upperBound...]
            } else if !path.hasPrefix("/"), let directory {
                text = directory + "/" + path
            }
            components = []
            for component in text.split(separator: "/") where component != "." {
                if component == ".." { _ = components.popLast() } else { components.append(String(component)) }
            }
            let house = home.split(separator: "/").map(String.init)
            if !isLocal {
                whereabouts = 1
            } else if !house.isEmpty, components.starts(with: house) {
                whereabouts = house.count
            } else if components.first == "Volumes" || components.first == "Users" {
                whereabouts = 2
            } else if let folders = components.prefix(3).firstIndex(of: "folders") {
                // `/private/var/folders/xy/abc123/T`: two folders with random names.
                whereabouts = folders + 3
            }
        }

        /// The npm package a file lies in, the innermost if several: `node_modules/@angular/cli/bin/ng.js` → "@angular/cli".
        var package: String? {
            for index in components.indices.reversed() where components[index] == "node_modules" {
                let inside = components[(index + 1)...].dropLast()
                guard let first = inside.first, !first.hasPrefix(".") else { continue }
                guard first.hasPrefix("@") else { return first }
                return inside.count > 1 ? first + "/" + inside[inside.startIndex + 1] : nil
            }
            return nil
        }

        /// The nearest folder above the file whose name says something.
        var tellingFolder: String? {
            nearestTelling(in: components.dropLast())
        }

        /// The same, but the path is that of a folder.
        var ownOrTellingFolder: String? {
            nearestTelling(in: components[...])
        }

        private func nearestTelling(in folders: ArraySlice<String>) -> String? {
            for folder in folders.dropFirst(whereabouts).reversed() where !isGeneric(folder) && !isVersion(folder) {
                let name = withoutVersion(folder.hasSuffix(".app") ? String(folder.dropLast(4)) : folder)
                guard !places.contains(name.lowercased()), !isRandom(name) else { continue }
                return name
            }
            return nil
        }

        /// "15b07286cbcc3329", a UUID: made up by a program to keep things apart.
        private func isRandom(_ name: String) -> Bool {
            let digits = name.filter { $0 != "-" }
            return digits.count >= 8 && digits.allSatisfy(\.isHexDigit) && digits.contains(where: \.isNumber)
        }
    }
}

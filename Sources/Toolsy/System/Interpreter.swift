import Foundation

/// A program that runs other programs from their source, and how its command line says which one: a process of it is named
/// after that script, "vite" rather than one more "node". Pure, so that the rules can be tested on made-up command lines.
nonisolated struct Interpreter: Sendable {
    /// What an interpreter was told to run.
    enum Script: Equatable, Sendable {
        /// A file or folder, relative to the working directory or not, or the address of a file (Deno).
        case file(String)
        /// A Python module: "http.server".
        case module(String)
        /// A package that Bun or Deno fetches and runs, perhaps with a version: "@angular/cli@20".
        case package(String)
        /// A Java class with its packages.
        case mainClass(String)
    }

    /// What the first word that is no option means to Bun and Deno.
    private enum Command: Sendable {
        case runsFile, runsPackage
    }

    /// Without a version: "python" for `python3.13` and for the `Python` of its framework.
    let name: String
    /// One-letter options that take a value: the rest of their argument or, when nothing is left of it, the next one.
    private var valued = ""
    /// One-letter options whose value, if they have one, is always the rest of their argument.
    private var attached = ""
    /// One-letter options after which there is no script to name: the program is given as text, or comes from standard input.
    private var text = ""
    /// Long options that take the next argument as their value unless they carry it themselves (`--option=value`).
    private var longValued: Set<String> = []
    private var longText: Set<String> = []
    /// Long options known to stand alone. After one that is in none of these lists, the next argument may be its value, and so
    /// is taken for the script only if it is called like one.
    private var longFlags: Set<String> = []
    private let extensions: Set<String>
    /// Shells switch options off with a plus.
    private var hasPlusOptions = false
    /// The value of a one-letter option is always the next argument, whatever else its own holds: `bash -euo pipefail`.
    private var valuesAreApart = false
    private var commands: [String: Command] = [:]

    // MARK: Which interpreter

    /// The interpreter an executable's name stands for; nil for any other program.
    static func named(_ file: String) -> Interpreter? {
        var name = file.lowercased()
        for family in ["python", "pypy"] where name.hasPrefix(family) {
            // "python3.13", "pythonw", "python3.13t" without the global lock, "python3-intel64" of a universal build.
            let build = name.dropFirst(family.count)
            let isBuild = (build.hasSuffix("-intel64") ? build.dropLast(8) : build)
                .allSatisfy { $0.isNumber || ".wtd".contains($0) }
            return isBuild ? all["python"] : nil
        }
        while let last = name.last, last.isASCII, last.isNumber || last == "." || last == "-" { name.removeLast() }
        return all[name == "nodejs" ? "node" : name]
    }

    // MARK: Which script

    /// What the interpreter runs, given its arguments without the first, its own name. Nil when that is not a file: text on
    /// the command line, standard input, or nothing at all.
    func script(in arguments: ArraySlice<String>) -> Script? {
        if name == "java" { return Self.javaProgram(in: arguments) }
        var rest = arguments
        var command: Command?
        var mayBeValue = false
        while let argument = rest.popFirst() {
            if argument == "-" { return nil }
            if argument == "--" { return rest.first.flatMap(file) }
            if argument.hasPrefix("--") {
                if let equals = argument.firstIndex(of: "=") {
                    let option = String(argument[..<equals])
                    if longText.contains(option) { return nil }
                    if option == "--file", name == "php" { return file(String(argument[argument.index(after: equals)...])) }
                } else if longText.contains(argument) {
                    return nil
                } else if longValued.contains(argument) {
                    rest = rest.dropFirst()
                } else if !longFlags.contains(argument), !argument.hasPrefix("--no-") {
                    mayBeValue = true
                }
                continue
            }
            if argument.hasPrefix("-") || hasPlusOptions && argument.hasPrefix("+") {
                switch read(letters: argument.dropFirst(), rest: &rest) {
                case .goOn: continue
                case .end(let script): return script
                }
            }
            if command == .runsPackage { return .package(argument) }
            if !commands.isEmpty, command == nil {
                command = commands[argument]
                if command != nil { continue }
            }
            if mayBeValue {
                guard isCalledLikeScript(argument) else { continue }
            }
            // `bun dev` and `deno task` name an entry of a project's settings, not a file.
            if !commands.isEmpty, !isCalledLikeScript(argument), !argument.contains("/"), !argument.contains(":") { return nil }
            return file(argument)
        }
        return nil
    }

    private enum Reading {
        case goOn, end(Script?)
    }

    /// Reads an argument of one-letter options, which may be several: `-lc`, `-euo`, `-Wignore`.
    private func read(letters: Substring, rest: inout ArraySlice<String>) -> Reading {
        var letters = letters
        while let letter = letters.popFirst() {
            // `-R=/folder`: the rest is a value.
            if letter == "=" { return .goOn }
            if text.contains(letter) { return .end(nil) }
            if name == "python", letter == "m" {
                return .end((letters.isEmpty ? rest.first : String(letters)).map { .module($0) })
            }
            if name == "php", letter == "f" || letter == "F" {
                return .end((letters.isEmpty ? rest.first : String(letters)).flatMap(file))
            }
            if attached.contains(letter) { return .goOn }
            guard valued.contains(letter) else { continue }
            if valuesAreApart {
                rest = rest.dropFirst()
            } else {
                if letters.isEmpty { rest = rest.dropFirst() }
                return .goOn
            }
        }
        return .goOn
    }

    /// The argument as a file to run; nil when it cannot be one, so that nothing else is ever taken for a name.
    private func file(_ argument: String) -> Script? {
        if name == "deno", let package = ["npm:", "jsr:"].first(where: argument.hasPrefix) {
            return .package(String(argument.dropFirst(package.count).drop { $0 == "/" }))
        }
        // What an address asks for can hold a key.
        let file = argument.contains("://") ? String(argument.prefix { $0 != "?" && $0 != "#" }) : argument
        return Self.canBeFile(file) ? .file(file) : nil
    }

    private static func canBeFile(_ argument: String) -> Bool {
        !argument.isEmpty && argument.utf8.count <= Int(PATH_MAX) && !argument.allSatisfy(\.isNumber)
            // `bash <(curl …)` reads from an open file without a name.
            && !argument.hasPrefix("/dev/")
            // `NAME=value`, or a piece of program text where the options were not what this table expects.
            && !argument.contains { $0.isNewline || "=;$`\"'(){}<>|&*".contains($0) }
    }

    private func isCalledLikeScript(_ argument: String) -> Bool {
        guard let dot = argument.lastIndex(of: ".") else { return false }
        return extensions.contains(argument[argument.index(after: dot)...].lowercased())
    }

    /// `java [options] -jar <file>`, `[options] -m <module>[/<class>]` or `[options] <class or source file>`.
    private static func javaProgram(in arguments: ArraySlice<String>) -> Script? {
        let valued: Set<String> = [
            "-cp", "-classpath", "--class-path", "-p", "--module-path", "--upgrade-module-path", "--add-modules",
            "--limit-modules", "--enable-native-access", "--add-reads", "--add-exports", "--add-opens", "--patch-module",
            "--source", "-d", "--describe-module",
        ]
        var rest = arguments
        while let argument = rest.popFirst() {
            switch argument {
            case "-jar":
                return rest.first.flatMap { canBeFile($0) ? .file($0) : nil }
            case "-m", "--module":
                return rest.first.map { .mainClass(mainClass(ofModule: $0)) }
            case _ where argument.hasPrefix("--module="):
                return .mainClass(mainClass(ofModule: String(argument.dropFirst("--module=".count))))
            case _ where valued.contains(argument):
                rest = rest.dropFirst()
            // `@file` holds more options.
            case _ where argument.hasPrefix("-") || argument.hasPrefix("@"):
                continue
            default:
                guard canBeFile(argument) else { return nil }
                return argument.hasSuffix(".java") ? .file(argument) : .mainClass(argument)
            }
        }
        return nil
    }

    private static func mainClass(ofModule argument: String) -> String {
        String(argument.split(separator: "/").last ?? "")
    }

    // MARK: The interpreters

    /// Extensions a script's name is shown without.
    static let scriptExtensions: Set<String> = all.values.reduce(into: ["jar", "war", "java"]) { $0.formUnion($1.extensions) }

    private static let javaScript: Set<String> = ["js", "mjs", "cjs", "ts", "mts", "cts", "jsx", "tsx"]
    private static let shell: Set<String> = ["sh", "bash", "zsh", "ksh", "dash", "fish", "command"]

    /// By name. The options are those of the interpreters' own help: Node 24, Python 3.12, Ruby 2.6, Perl 5.34, PHP 8, fish 4,
    /// Bun 1.3, Deno 2, Java 25 and the shells of macOS 27.
    private static let all: [String: Interpreter] = Dictionary(uniqueKeysWithValues: [
        Interpreter(
            name: "node", valued: "rC", text: "ep",
            longValued: [
                "--require", "--import", "--loader", "--experimental-loader", "--conditions", "--env-file",
                "--env-file-if-exists", "--title", "--input-type", "--inspect-port", "--debug-port", "--inspect-publish-uid",
                "--watch-path", "--watch-kill-signal", "--stack-trace-limit", "--max-http-header-size",
                "--unhandled-rejections", "--dns-result-order", "--disable-warning", "--disable-proto", "--allow-fs-read",
                "--allow-fs-write", "--openssl-config", "--icu-data-dir", "--tls-cipher-list", "--tls-keylog",
                "--secure-heap", "--secure-heap-min", "--use-largepages", "--v8-pool-size", "--localstorage-file",
                "--redirect-warnings", "--diagnostic-dir", "--report-dir", "--report-directory", "--report-filename",
                "--report-signal", "--trace-event-categories", "--trace-event-file-pattern", "--trace-require-module",
                "--snapshot-blob", "--build-snapshot-config", "--experimental-config-file", "--experimental-sea-config",
                "--security-revert", "--max-old-space-size-percentage", "--network-family-autoselection-attempt-timeout",
                "--heapsnapshot-signal", "--heapsnapshot-near-heap-limit", "--heap-prof-dir", "--heap-prof-name",
                "--heap-prof-interval", "--cpu-prof-dir", "--cpu-prof-name", "--cpu-prof-interval", "--test-reporter",
                "--test-reporter-destination", "--test-name-pattern", "--test-skip-pattern", "--test-concurrency",
                "--test-timeout", "--test-shard", "--test-isolation", "--experimental-test-isolation", "--test-global-setup",
                "--test-rerun-failures", "--test-coverage-include", "--test-coverage-exclude", "--test-coverage-lines",
                "--test-coverage-branches", "--test-coverage-functions",
            ],
            longText: ["--eval", "--print", "--run"],
            longFlags: [
                "--enable-source-maps", "--inspect", "--inspect-brk", "--inspect-wait", "--watch", "--watch-preserve-output",
                "--test", "--expose-gc", "--strip-types", "--experimental-strip-types", "--experimental-transform-types",
                "--trace-warnings", "--trace-deprecation", "--trace-uncaught", "--throw-deprecation", "--pending-deprecation",
                "--preserve-symlinks", "--preserve-symlinks-main", "--check", "--interactive", "--permission",
                "--abort-on-uncaught-exception",
            ],
            extensions: javaScript
        ),
        Interpreter(
            name: "deno", valued: "cL",
            longValued: [
                "--config", "--import-map", "--cert", "--location", "--seed", "--ext", "--preload", "--require", "--conditions",
                "--log-level", "--node-modules-linker", "--min-dep-age", "--allow-scripts", "--port", "--host",
            ],
            extensions: javaScript, commands: ["run": .runsFile, "serve": .runsFile, "test": .runsFile, "bench": .runsFile]
        ),
        Interpreter(
            name: "bun", valued: "crFdl", text: "ep",
            longValued: [
                "--cwd", "--config", "--env-file", "--preload", "--require", "--import", "--filter", "--port", "--define",
                "--loader", "--tsconfig-override", "--shell", "--conditions", "--main-fields", "--extension-order", "--drop",
                "--install", "--title", "--elide-lines", "--console-depth", "--unhandled-rejections", "--watch-kill-signal",
                "--jsx-factory", "--jsx-fragment", "--jsx-import-source", "--jsx-runtime", "--fetch-preconnect",
                "--max-http-header-size", "--dns-result-order", "--user-agent",
            ],
            longText: ["--eval", "--print"],
            longFlags: [
                "--watch", "--hot", "--smol", "--bun", "--silent", "--if-present", "--inspect", "--inspect-brk", "--inspect-wait",
            ],
            extensions: javaScript, commands: ["run": .runsFile, "test": .runsFile, "x": .runsPackage]
        ),
        Interpreter(
            name: "python", valued: "WX", text: "c", longValued: ["--check-hash-based-pycs"],
            extensions: ["py", "pyw", "pyc", "pyz"]
        ),
        Interpreter(
            name: "ruby", valued: "CXEIr", attached: "FKix", text: "e",
            longValued: [
                "--enable", "--disable", "--encoding", "--external-encoding", "--internal-encoding", "--parser",
                "--backtrace-limit", "--crash-report", "--dump",
            ],
            longFlags: ["--yjit", "--jit", "--debug", "--verbose", "--disable-gems"], extensions: ["rb"]
        ),
        Interpreter(name: "perl", valued: "I", attached: "CDdFiMmVx", text: "eE", extensions: ["pl", "pm"]),
        Interpreter(
            name: "php", valued: "cdStzbT", text: "rBREa",
            longValued: [
                "--php-ini", "--define", "--server", "--docroot", "--zend-extension", "--bindpath", "--timing", "--rf",
                "--rfunction", "--rc", "--rclass", "--re", "--rextension", "--rz", "--rzendextension", "--ri", "--rextinfo",
            ],
            longText: ["--run", "--process-begin", "--process-code", "--process-end", "--interactive"],
            longFlags: ["--file", "--process-file", "--no-php-ini", "--syntax-check"], extensions: ["php", "phar"]
        ),
        Interpreter(name: "osascript", valued: "ls", text: "e", extensions: ["scpt", "scptd", "applescript", "js", "jxa"]),
        Interpreter(name: "java", extensions: ["jar", "war", "java"]),
        Interpreter(
            name: "fish", valued: "Cdofp", text: "c",
            longValued: ["--init-command", "--debug", "--debug-output", "--profile", "--profile-startup", "--features"],
            longText: ["--command"], longFlags: ["--interactive", "--login", "--no-config", "--private", "--no-execute"],
            extensions: shell
        ),
        Interpreter(name: "zsh", valued: "o", text: "cs", longValued: ["--emulate"], extensions: shell, hasPlusOptions: true),
    ].map { ($0.name, $0) } + ["sh", "bash", "dash", "ksh"].map { name in
        (name, Interpreter(
            name: name, valued: name == "ksh" ? "oR" : "oO", text: "cs", longValued: ["--rcfile", "--init-file"],
            longFlags: ["--login", "--norc", "--noprofile", "--posix", "--verbose", "--restricted", "--noediting", "--debugger"],
            extensions: shell, hasPlusOptions: true, valuesAreApart: true
        ))
    })

    private init(name: String, valued: String = "", attached: String = "", text: String = "", longValued: Set<String> = [],
                 longText: Set<String> = [], longFlags: Set<String> = [], extensions: Set<String>, hasPlusOptions: Bool = false,
                 valuesAreApart: Bool = false, commands: [String: Command] = [:]) {
        self.name = name
        self.valued = valued
        self.attached = attached
        self.text = text
        self.longValued = longValued
        self.longText = longText
        self.longFlags = longFlags
        self.extensions = extensions
        self.hasPlusOptions = hasPlusOptions
        self.valuesAreApart = valuesAreApart
        self.commands = commands
    }
}

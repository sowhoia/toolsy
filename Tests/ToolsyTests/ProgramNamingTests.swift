import Foundation
import Testing
@testable import Toolsy

private let node = "/opt/homebrew/bin/node"
private let python = "/opt/homebrew/Cellar/python@3.13/3.13.1/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"
private let home = "/Users/anna"
private let shop = "/Users/anna/projects/shop"

/// What a process is called: "vite", or "node/vite" when something else runs it.
private func name(_ executable: String, _ arguments: [String] = [], in directory: String? = shop) -> String {
    let program = ProgramNaming.name(executable: executable, home: home, arguments: { arguments }, workingDirectory: { directory }).program
    return (program.interpreter.map { $0 + "/" } ?? "") + program.name
}

struct ProgramNamingTests {
    @Test func aProgramIsNamedByItsExecutable() {
        #expect(name("/opt/homebrew/bin/ffmpeg", ["ffmpeg", "-i", "private.mov"]) == "ffmpeg")
        #expect(name("postgres") == "postgres", "the path could not be read")
        #expect(name("/usr/bin/clang-17") == "clang-17")
        #expect(name("/usr/local/bin/python-language-server", ["python-language-server", "x.py"]) == "python-language-server")
    }

    @Test func theArgumentsOfAnOrdinaryProgramAreNotEvenRead() {
        let result = ProgramNaming.name(executable: "/usr/bin/curl", home: home, arguments: {
            Issue.record("the arguments were asked for")
            return []
        }, workingDirectory: { nil })
        #expect(result == ProgramNaming.Result(program: ProgramName(name: "curl")))
    }

    @Test func aVersionIsNoName() {
        #expect(name("/Users/anna/.local/share/claude/versions/2.1.0") == "claude")
        #expect(name("/Users/anna/.local/share/claude/versions/2.1.0-beta.3") == "claude")
        #expect(name("/Users/anna/2.1.0") == "2.1.0", "nothing above it says more")
        #expect(name("2.1.0") == "2.1.0")
        // The id of a program must be the same after an update.
        #expect(name("/Users/anna/bin/gopls-v0.17.0") == "gopls")
        #expect(name(node, ["node", "/x/yarn/4.1.0/yarn-4.1.0.cjs"]) == "node/yarn")
        #expect(name(node, ["node", "/Users/anna/.vscode/extensions/ms-python.python-2024.1.0/out/server.js"]) == "node/ms-python.python")
        for version in ["2.1.0", "v22", "22", "1.0.0-beta.1", "2.1.0@5f3a", "1.0+7"] { #expect(ProgramNaming.isVersion(version), "\(version)") }
        for word in ["", "v", "vite", "x86_64", "7z", "clang-17", "1..2", "3-way", ".", "a1.2"] { #expect(!ProgramNaming.isVersion(word), "\(word)") }
    }

    @Test func aScriptIsNamedWithoutItsExtension() {
        #expect(name(node, ["node", "node_modules/.bin/vite", "--port", "3000"]) == "node/vite")
        #expect(name(node, ["node", "/x/node_modules/next/dist/bin/next", "dev"]) == "node/next")
        #expect(name(node, ["node", "queue.mjs"]) == "node/queue")
        #expect(name("/usr/bin/ruby", ["ruby", "bin/rails", "server"]) == "ruby/rails")
        #expect(name("/usr/bin/osascript", ["osascript", "/x/Notify.scpt"]) == "osascript/Notify")
        #expect(name("/bin/bash", ["/bin/bash", "/opt/homebrew/bin/brew", "update"]) == "bash/brew")
    }

    @Test func aGenericFileIsNamedByItsPackageOrFolder() {
        #expect(name(node, ["node", "/x/node_modules/tsx/dist/cli.mjs", "watch", "src/index.ts"]) == "node/tsx")
        #expect(name(node, ["node", "/x/node_modules/@angular/cli/bin/index.js"]) == "node/@angular/cli")
        #expect(name(node, ["node", "/x/node_modules/.pnpm/a@1/node_modules/@scope/tool/index.js"]) == "node/@scope/tool")
        #expect(name(node, ["node", "server.js"]) == "node/shop")
        #expect(name(node, ["node", "./src/../dist/main.js"]) == "node/shop")
        #expect(name(node, ["node", "."]) == "node/shop")
        #expect(name(node, ["node", ".."], in: shop + "/dist") == "node/shop")
        #expect(name(node, ["node", "../../tool/main.js"], in: shop + "/dist") == "node/tool")
        #expect(name(python, ["python3", "manage.py", "runserver"]) == "python/shop")
        #expect(name(python, ["python3", "/x/site-packages/debugpy/__main__.py"]) == "python/debugpy")
        #expect(name("/opt/homebrew/bin/php", ["php", "artisan", "serve"]) == "php/shop")
        #expect(name("/bin/bash", ["bash", "run.sh"]) == "bash/shop")
        #expect(name(node, ["node", "/opt/homebrew/Cellar/thing/1.22.19/libexec/bin/index.js"]) == "node/thing")
        #expect(name(node, ["node", "/Applications/Foo.app/Contents/Resources/app/server.js"]) == "node/Foo")
    }

    @Test func aFolderThatSaysNothingEitherIsNoName() {
        #expect(name(node, ["node", "server.js"], in: home) == "node/server", "never the name of the user")
        #expect(name(node, ["node", "server.js"], in: "/Volumes/Backup") == "node/server", "nor of a volume")
        #expect(name(node, ["node", "server.js"], in: home + "/Desktop") == "node/server")
        #expect(name(node, ["node", "server.js"], in: nil) == "node/server", "the working directory cannot be read")
        #expect(name(node, ["node", "/private/var/folders/xy/k3j2h4/T/main.js"]) == "node/main")
        #expect(name(node, ["node", "/tmp/0c1d9a52-77aa-4d0b-9a53-0f6b2f1b0001/index.js"]) == "node/index")
        #expect(name(node, ["node", "/tmp/15b07286cbcc3329/index.js"]) == "node/index")
    }

    @Test func optionsAreNotMistakenForTheScript() {
        #expect(name(node, ["node", "-r", "dotenv/config", "queue.js"]) == "node/queue")
        #expect(name(node, ["node", "-rdotenv/config", "queue.js"]) == "node/queue")
        #expect(name(node, ["node", "--require", "/x/preflight.cjs", "--import", "file:///x/loader.mjs", "queue.ts"]) == "node/queue")
        #expect(name(node, ["node", "--max-old-space-size=4096", "queue.js"]) == "node/queue")
        #expect(name(node, ["node", "--no-warnings", "bin/thing"]) == "node/thing")
        #expect(name(node, ["node", "--", "queue.js"]) == "node/queue")
        #expect(name(python, ["python3", "-u", "-W", "ignore", "-X", "dev", "bot.py"]) == "python/bot")
        #expect(name(python, ["python3", "-uW", "ignore", "bot.py"]) == "python/bot")
        #expect(name("/usr/bin/ruby", ["ruby", "-I", "lib", "-rfoo", "x.rb"]) == "ruby/x")
        #expect(name("/usr/bin/perl5.34", ["perl", "-Mstrict", "-w", "ack.pl"]) == "perl/ack")
        #expect(name("/bin/bash", ["bash", "-euo", "pipefail", "deploy.sh"]) == "bash/deploy")
        #expect(name("/bin/bash", ["bash", "+O", "extglob", "--rcfile", "x", "deploy.sh"]) == "bash/deploy")
        #expect(name("/bin/zsh", ["zsh", "-o", "extendedglob", "x.zsh"]) == "zsh/x")
        #expect(name("/opt/homebrew/bin/php", ["php", "-S", "localhost:8000", "router.php"]) == "php/router")
        #expect(name("/opt/homebrew/bin/php", ["php", "--file=job.php"]) == "php/job")
    }

    @Test func afterAnUnknownOptionOnlyWhatIsCalledLikeAScriptIsOne() {
        // The value of an option this Toolsy does not know could be anything, a password too.
        #expect(name(node, ["node", "--brand-new", "hunter2", "bin/thing"]) == "node")
        #expect(name(node, ["node", "--brand-new", "hunter2", "queue.js"]) == "node/queue")
    }

    @Test func programTextInputAndNumbersAreNoScript() {
        for arguments in [["node", "-e", "require('x')"], ["node", "-pe", "1"], ["node", "--eval=1", "x.js"], ["node", "--print", "x"],
                          ["node", "-"], ["node", "3000"], ["node"], ["node", "KEY=hunter2"], ["node", "--run", "dev"]] {
            #expect(name(node, arguments) == "node", "\(arguments)")
        }
        for arguments in [["python3", "-c", "import x"], ["python3", "-Bc", "import x"], ["python3", "-cimport x"], ["python3", "-"]] {
            #expect(name(python, arguments) == "python", "\(arguments)")
        }
        for arguments in [["-bash"], ["bash", "-c", "hunter2"], ["bash", "-lc", "hunter2"], ["sh", "-s", "hunter2"], ["bash", "/dev/fd/63"], ["bash", "-i"]] {
            #expect(name("/bin/bash", arguments) == "bash", "\(arguments)")
        }
        #expect(name("/usr/bin/perl5.34", ["perl", "-0777ne", "print"]) == "perl")
        #expect(name("/usr/bin/perl5.34", ["perl", "-lne", "print"]) == "perl")
        #expect(name("/usr/bin/osascript", ["osascript", "-l", "JavaScript", "-e", "x"]) == "osascript")
        #expect(name("/opt/homebrew/bin/php", ["php", "-r", "echo 1;"]) == "php")
        #expect(name("/opt/homebrew/bin/fish", ["fish", "-c", "hunter2"]) == "fish")
    }

    @Test func pythonModulesAndJavaProgramsHaveNamesOfTheirOwn() {
        #expect(name(python, ["python3", "-m", "uvicorn", "app:app"]) == "python/uvicorn")
        #expect(name(python, ["python3", "-mhttp.server", "8000"]) == "python/http.server")
        #expect(name(python, ["python3", "-m", "pkg.__main__"]) == "python/pkg")
        #expect(name(python, ["python3", "-m", "app.main"]) == "python/shop", "every part of it is generic")
        let java = "/Library/Java/JavaVirtualMachines/temurin-21.jdk/Contents/Home/bin/java"
        #expect(name(java, ["java", "-Xmx1g", "-jar", "/x/selenium-server-4.27.0.jar"]) == "java/selenium-server")
        #expect(name(java, ["java", "-cp", "a.jar:b.jar", "org.gradle.launcher.daemon.bootstrap.GradleDaemon", "8.5"]) == "java/GradleDaemon")
        #expect(name(java, ["java", "-cp", "a.jar", "com.intellij.idea.Main"]) == "java/idea")
        #expect(name(java, ["java", "-m", "jdk.httpserver/sun.net.httpserver.simpleserver.JWebServer"]) == "java/JWebServer")
        #expect(name(java, ["java", "@options", "Hello.java"]) == "java/Hello")
        #expect(name(java, ["java", "-version"]) == "java")
    }

    @Test func bunAndDenoRunFilesPackagesAndTasks() {
        let bun = "/opt/homebrew/bin/bun", deno = "/opt/homebrew/bin/deno"
        #expect(name(bun, ["bun", "run", "src/index.ts"]) == "bun/shop")
        #expect(name(bun, ["bun", "--watch", "queue.ts"]) == "bun/queue")
        #expect(name(bun, ["bun", "x", "@scope/tool@2", "--key"]) == "bun/@scope/tool")
        // An entry of the project's settings, not a file.
        #expect(name(bun, ["bun", "run", "dev"]) == "bun")
        #expect(name(deno, ["deno", "task", "dev"]) == "deno")
        #expect(name(deno, ["deno", "run", "-A", "https://deno.land/std@0.200.0/http/file_server.ts?token=hunter2"]) == "deno/file_server")
        #expect(name(deno, ["deno", "run", "https://example.com/std@0.200.0/main.ts"]) == "deno/std")
        #expect(name(deno, ["deno", "run", "-R=/etc", "main.ts"]) == "deno/shop")
        #expect(name(deno, ["deno", "run", "npm:cowsay@1.5.0/cowthink", "hi"]) == "deno/cowsay")
    }

    @Test func aTitleAProgramGaveItselfNamesIt() {
        // It is written over the arguments: the first is the title, the others are empty.
        #expect(name(node, ["next-server (v16.4.5)", "", ""]) == "node/next-server")
        #expect(name(node, ["next-server (v16.4.5)"]) == "node/next-server")
        #expect(name(node, ["node (vitest 1)", "", ""]) == "node/vitest")
        #expect(name("/usr/bin/ruby", ["puma 6.4.0 (tcp://localhost:3000) [shop]", ""]) == "ruby/puma")
        #expect(name(python, ["gunicorn: master [shop]", ""]) == "python/gunicorn")
        #expect(name(python, ["[celeryd: celery@host:MainProcess] -active-", ""]) == "python/celeryd")
        // npm shows all it was called with: no more than the first word may be used.
        #expect(name(node, ["npm exec @scope/tool --token hunter2", "", ""]) == "node/npm")
    }

    @Test func aTitleThatIsNoNameIsNotUsed() {
        for title in ["TOKEN=hunter2", "/secret/path", "--token hunter2", "(v2.0)", "1.2.3", "   ", "node", "/opt/homebrew/bin/node"] {
            #expect(name(node, [title, "", ""]) == "node", "\(title)")
        }
    }

    @Test func hostileArgumentsGiveAHarmlessName() {
        #expect(name(node, []) == "node")
        #expect(name(node, [""]) == "node")
        #expect(name(node, ["", "", ""]) == "node")
        // Characters that are not seen, break the line or turn the text around them.
        #expect(name(node, ["node", "a\u{202E}b\u{7}\u{200B}.js"]) == "node/ab")
        #expect(name(node, ["node", "a\nb.js"]) == "node")
        #expect(name(node, ["node", String(repeating: "x", count: 200) + ".js"]) == "node/" + String(repeating: "x", count: ProgramNaming.longestName))
        #expect(name(node, ["node", String(repeating: "x/", count: 100_000) + "queue.js"]) == "node", "longer than any path")
        #expect(name(node, ["node"] + Array(repeating: "-r", count: 100_000)) == "node")
        // One character of a name can be made of thousands.
        let stacked = "e" + String(repeating: "\u{301}", count: 5_000)
        #expect(name("/x/" + stacked).unicodeScalars.count <= ProgramNaming.longestName)
        #expect(name("/x/\u{1}\u{2}") == "?")
        #expect(name("") == "?")
        #expect(name("/") == "/")
    }

    @Test func theScriptIsReportedByItsFullPath() {
        func script(_ file: String) -> String? {
            ProgramNaming.name(executable: node, home: home, arguments: { ["node", file] }, workingDirectory: { shop }).script
        }
        #expect(script("./src/../queue.js") == shop + "/queue.js")
        #expect(script("/x/y.js") == "/x/y.js")
        #expect(script("https://example.com/y.js") == nil, "not on this Mac")
        #expect(script("-") == nil)
    }
}

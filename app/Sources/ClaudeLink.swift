// The link to Claude Code: is the plugin installed, is a session open, and one-click install.
//
// The plugin's MCP server starts with every Claude Code session and writes clients/<pid>.json
// while it runs, so a live pid there means a session that can see the bench. The plugin also
// touches .plugin_seen the first time it runs, which tells "installed, no session open" from
// "never installed".
//
// The app carries its own copy of the plugin (Resources/marketplace), so Connect needs nothing
// but the `claude` command.

import Foundation

enum ClaudeLink {
    enum State: Equatable {
        case connected(Int)   // open Claude Code sessions with the plugin loaded
        case idle             // plugin installed, no session open
        case notInstalled
    }

    private static let clients = Store.home.appendingPathComponent("clients", isDirectory: true)
    private static let seenMark = Store.home.appendingPathComponent(".plugin_seen")

    static var state: State {
        let n = sessions()
        if n > 0 { return .connected(n) }
        return FileManager.default.fileExists(atPath: seenMark.path) ? .idle : .notInstalled
    }

    /// Counts live plugin processes and removes the files of ones that are gone.
    private static func sessions() -> Int {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: clients, includingPropertiesForKeys: nil) else { return 0 }
        var n = 0
        for file in files where file.pathExtension == "json" {
            guard let pid = Int32(file.deletingPathExtension().lastPathComponent) else { continue }
            if kill(pid, 0) == 0 || errno == EPERM { n += 1 } else { try? fm.removeItem(at: file) }
        }
        return n
    }

    /// The plugin marketplace inside the app bundle.
    static var marketplace: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("marketplace", isDirectory: true),
              FileManager.default.fileExists(atPath: url.appendingPathComponent(".claude-plugin/marketplace.json").path)
        else { return nil }
        return url
    }

    /// The `claude` command. Apps do not get the shell's PATH, so the usual places are checked
    /// first and the login shell is asked last.
    private static func findCLI() -> String? {
        let home = NSHomeDirectory()
        let places = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        if let found = places.first(where: FileManager.default.isExecutableFile(atPath:)) { return found }
        let out = run("/bin/zsh", ["-lic", "command -v claude"]).output
        let path = out.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    private static func run(_ tool: String, _ arguments: [String]) -> (ok: Bool, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.currentDirectoryURL = FileManager.default.temporaryDirectory
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (false, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus == 0, String(data: data, encoding: .utf8) ?? "")
    }

    /// Install the bundled plugin into Claude Code. Calls back on the main thread with a
    /// message for the user.
    static func install(completion: @escaping (_ ok: Bool, _ message: String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = installNow()
            DispatchQueue.main.async { completion(result.ok, result.message) }
        }
    }

    private static func installNow() -> (ok: Bool, message: String) {
        guard let source = marketplace else {
            return (false, "This build of Rasat does not include the plugin. Install it from the repository instead.")
        }
        guard let claude = findCLI() else {
            return (false, "The claude command was not found. Install Claude Code first, then try again.")
        }
        let added = run(claude, ["plugin", "marketplace", "add", source.path])
        guard added.ok else { return (false, "Claude Code could not add the plugin source:\n\n" + added.output.suffix(600)) }
        let installed = run(claude, ["plugin", "install", "rasat@rasat"])
        guard installed.ok else { return (false, "Claude Code could not install the plugin:\n\n" + installed.output.suffix(600)) }
        FileManager.default.createFile(atPath: seenMark.path, contents: nil)
        return (true, "Start a new Claude Code session, or run /reload-plugins in an open one. "
                    + "The indicator turns green as soon as a session can see your bench.")
    }
}

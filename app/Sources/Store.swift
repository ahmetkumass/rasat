// Where Rasat keeps its files, and the two things the plugin reads from the app:
// the event log and the status heartbeat.
//
// Everything lives in ~/Library/Application Support/Rasat, outside any project folder, so
// workbench photos never end up in a repository by accident. RASAT_HOME overrides the
// location (used by the tests).

import Foundation

enum Store {
    static let home: URL = {
        let env = ProcessInfo.processInfo.environment["RASAT_HOME"]
        let url: URL
        if let env, !env.isEmpty {
            url = URL(fileURLWithPath: env, isDirectory: true)
        } else {
            url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Rasat", isDirectory: true)
        }
        return directory(url)
    }()

    /// Photos taken while dictating or with the Take Photo button.
    static let frames = directory(home.appendingPathComponent("frames", isDirectory: true))
    /// Photos Claude asked for with the `look` tool.
    static let looks = directory(frames.appendingPathComponent("look", isDirectory: true))
    /// Pictures Claude showed the user with the `show` tool: `<time>.jpg` and its `<time>.json`.
    static let shown = directory(home.appendingPathComponent("shown", isDirectory: true))
    /// Pictures only Claude sees, with a coordinate grid on them. Short-lived.
    static let check = directory(home.appendingPathComponent("check", isDirectory: true))
    /// Requests from the plugin: `<id>.json` in, `<id>.done` out.
    static let requests = directory(home.appendingPathComponent("requests", isDirectory: true))
    /// The question archive, written by the plugin.
    static let archive = directory(home.appendingPathComponent("archive", isDirectory: true))

    static let status = home.appendingPathComponent("status.json")
    static let events = home.appendingPathComponent("events.jsonl")

    private static func directory(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static let isoTime: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f
    }()

    /// Appends one JSON line to events.jsonl: what the app did and when. The plugin copies the
    /// lines between two messages into that question's archive record. Main thread only.
    static func log(_ name: String, _ fields: [String: Any] = [:]) {
        var obj = fields
        let now = Date()
        obj["event"] = name
        obj["t"] = (now.timeIntervalSince1970 * 1000).rounded() / 1000
        obj["time"] = isoTime.string(from: now)
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return }
        if !FileManager.default.fileExists(atPath: events.path) {
            FileManager.default.createFile(atPath: events.path, contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: events) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: data + Data("\n".utf8))
    }

    static func writeJSON(_ obj: [String: Any], to url: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return }
        try? data.write(to: url, options: .atomic)
    }
}

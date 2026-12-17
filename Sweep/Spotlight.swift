import AppKit
import CoreServices
import Foundation

/// Keeps Sweep findable in Spotlight and checks whether apps in general are.
enum Spotlight {
    /// An in-app update swaps in a fresh copy of Sweep, which Spotlight can
    /// miss. Registering on each launch from Applications fixes that.
    static func registerSelf() {
        let url = Bundle.main.bundleURL
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard url.path.hasPrefix("/Applications/") || url.path.hasPrefix(home + "/Applications/") else { return }
        LSRegisterURL(url as CFURL, true)
        run("/usr/bin/mdimport", [url.path])
    }

    /// Apps in /Applications, and how many of them Spotlight can find.
    static func appIndexStatus() -> (indexed: Set<String>, all: [String], enabled: Bool) {
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? [])
            .filter { $0.hasSuffix(".app") }
            .sorted()
        let found = run("/usr/bin/mdfind", ["-onlyin", "/Applications", "kMDItemContentType == 'com.apple.application-bundle'"])
        let indexed = Set(found.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: "/")
            // Only top-level apps, like /Applications/Name.app
            guard parts.count == 2, parts[0] == "Applications" else { return nil }
            return String(parts[1])
        })
        let enabled = run("/usr/bin/mdutil", ["-s", "/"]).contains("Indexing enabled")
        return (indexed, all, enabled)
    }

    /// Turns indexing on and rebuilds the startup disk's index only, leaving
    /// external and backup drives alone. macOS asks for the admin
    /// password in its own window, so Sweep never sees it.
    @MainActor
    static func rebuildIndex() -> Bool {
        let source = "do shell script \"/usr/bin/mdutil -i on /; /usr/bin/mdutil -E /\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

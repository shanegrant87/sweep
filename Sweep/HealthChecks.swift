import AppKit
import Foundation
import SQLite3

// MARK: Types

enum HealthCheckKind: String, CaseIterable, Identifiable, Sendable {
    case updates
    case loginItems
    case privacy
    case extensions
    case spotlight
    case battery

    var id: String { rawValue }

    var title: String {
        switch self {
        case .updates: "Updates"
        case .loginItems: "Login and background items"
        case .privacy: "Privacy permissions"
        case .extensions: "Browser extensions"
        case .spotlight: "Spotlight search"
        case .battery: "Battery health"
        }
    }

    var subtitle: String {
        switch self {
        case .updates: "macOS, App Store, and Homebrew"
        case .loginItems: "Apps that start on their own"
        case .privacy: "Full Disk Access, Screen Recording, camera, and more"
        case .extensions: "Add-ons in each browser you have"
        case .spotlight: "Whether your apps show up when you search"
        case .battery: "Maximum capacity and charge cycles"
        }
    }

    var symbol: String {
        switch self {
        case .updates: "arrow.down.circle"
        case .loginItems: "power"
        case .privacy: "lock"
        case .extensions: "puzzlepiece.extension"
        case .spotlight: "magnifyingglass"
        case .battery: "battery.75percent"
        }
    }

    /// Sweep can only look at these. Their buttons open the place to change them.
    var isReadOnly: Bool { self != .loginItems && self != .spotlight }
}

enum HealthStatus: Sendable {
    case ok, warn, info, none
}

struct HealthAction: Sendable, Hashable {
    enum Kind: Sendable, Hashable {
        case url(URL)
        case urlInApp(URL, app: URL)
        case openApp(URL)
        case terminal(command: String)
        case trash(URL)
        case reveal(URL)
        case rebuildSpotlight
    }

    let label: String
    let kind: Kind
}

struct HealthDetail: Sendable, Identifiable {
    let id = UUID()
    let title: String
    var subtitle: String? = nil
    var isWarning = false
    var action: HealthAction? = nil
}

struct HealthCheck: Sendable {
    var status: HealthStatus
    var statusText: String
    var action: HealthAction?
    var details: [HealthDetail] = []
}

// MARK: Checks

/// Read-only checks. Each runs off the main thread.
enum HealthChecks {
    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private static var appSupport: URL { home.appending(path: "Library/Application Support") }

    static func run(_ kind: HealthCheckKind, fullAccess: Bool) -> HealthCheck {
        switch kind {
        case .updates: updates()
        case .loginItems: loginItems()
        case .privacy: privacy(fullAccess: fullAccess)
        case .extensions: extensions()
        case .spotlight: spotlight()
        case .battery: battery()
        }
    }

    // MARK: Updates

    private static func updates() -> HealthCheck {
        let openUpdates = HealthAction(label: "Open Software Update", kind: .url(SettingsPane.softwareUpdate))
        var details: [HealthDetail] = []
        var available = 0

        // Lines look like: "\tTitle: macOS Tahoe 26.7, Version: 26.7, Size: ..."
        let output = shell("/usr/sbin/softwareupdate", ["--list"])
        let titles = output.split(separator: "\n").compactMap { line -> String? in
            guard let range = line.range(of: "Title: ") else { return nil }
            return line[range.upperBound...].split(separator: ",").first.map(String.init)
        }
        if titles.isEmpty {
            details.append(HealthDetail(title: "macOS", subtitle: "Up to date", action: openUpdates))
        } else {
            available += titles.count
            for title in titles {
                details.append(HealthDetail(title: title, subtitle: "Ready in Software Update", isWarning: true, action: openUpdates))
            }
        }

        details.append(HealthDetail(
            title: "App Store apps",
            subtitle: "Apple doesn't share this list with other apps",
            action: HealthAction(label: "Open App Store Updates", kind: .url(SettingsPane.appStoreUpdates))
        ))

        if let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: FileManager.default.isExecutableFile(atPath:)) {
            let outdated = shell(brew, ["outdated", "--quiet"], environment: ["HOMEBREW_NO_AUTO_UPDATE": "1"])
                .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            available += outdated.count
            let list = outdated.prefix(4).joined(separator: ", ") + (outdated.count > 4 ? ", and more" : "")
            details.append(HealthDetail(
                title: "Homebrew",
                subtitle: outdated.isEmpty ? "Up to date" : "\(outdated.count) outdated: \(list)",
                isWarning: !outdated.isEmpty,
                action: outdated.isEmpty ? nil : HealthAction(label: "Update in Terminal", kind: .terminal(command: "\(brew) upgrade"))
            ))
        }

        return HealthCheck(
            status: available > 0 ? .warn : .ok,
            statusText: available > 0 ? "\(available) available" : "Up to date",
            action: openUpdates,
            details: details
        )
    }

    // MARK: Login and background items

    private static func loginItems() -> HealthCheck {
        let fm = FileManager.default
        let folders: [(url: URL, userOwned: Bool)] = [
            (home.appending(path: "Library/LaunchAgents"), true),
            (URL(filePath: "/Library/LaunchAgents"), false),
            (URL(filePath: "/Library/LaunchDaemons"), false),
        ]
        var leftovers: [HealthDetail] = []
        var active: [HealthDetail] = []

        for folder in folders {
            let files = (try? fm.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: nil)) ?? []
            for plist in files where plist.pathExtension == "plist" {
                guard let dict = NSDictionary(contentsOf: plist) else { continue }
                let label = dict["Label"] as? String ?? plist.deletingPathExtension().lastPathComponent
                let args = dict["ProgramArguments"] as? [String] ?? []
                let program = dict["Program"] as? String ?? args.first
                // Agents that launch an app with /usr/bin/open name the app in their arguments.
                var paths = [program].compactMap { $0 }
                if program == "/usr/bin/open" { paths += args.dropFirst() }
                let absolute = paths.filter { $0.hasPrefix("/") }
                let offline = absolute.contains(where: isOnUnpluggedDrive)
                let missing = !offline && absolute.contains { !fm.fileExists(atPath: $0) }
                let where_ = folder.userOwned ? "runs when you log in" : "runs for all users"

                if offline {
                    active.append(HealthDetail(
                        title: label,
                        subtitle: "Its app is on a drive that isn't connected",
                        action: HealthAction(label: "Show in Finder", kind: .reveal(plist))
                    ))
                } else if missing {
                    leftovers.append(HealthDetail(
                        title: label,
                        subtitle: "App deleted, still in \(prettyPath(folder.url))",
                        isWarning: true,
                        action: folder.userOwned
                            ? HealthAction(label: "Move to Trash", kind: .trash(plist))
                            : HealthAction(label: "Show in Finder", kind: .reveal(plist))
                    ))
                } else {
                    let app = program.flatMap(appName(inPath:))
                    active.append(HealthDetail(
                        title: app ?? label,
                        subtitle: app == nil ? where_.capitalizedFirst : "\(where_.capitalizedFirst), \(label)",
                        action: HealthAction(label: "Show in Finder", kind: .reveal(plist))
                    ))
                }
            }
        }

        let openLoginItems = HealthAction(label: "Open Login Items", kind: .url(SettingsPane.loginItems))
        let header = HealthDetail(
            title: "Apps that open at login",
            subtitle: "Listed and turned off in System Settings",
            action: openLoginItems
        )
        let total = leftovers.count + active.count
        return HealthCheck(
            status: leftovers.isEmpty ? .info : .warn,
            statusText: leftovers.isEmpty
                ? "\(total) background item\(total == 1 ? "" : "s")"
                : "\(leftovers.count) from deleted apps",
            action: openLoginItems,
            details: [header] + leftovers + active.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        )
    }

    /// A path on /Volumes/Name where that drive isn't mounted.
    private static func isOnUnpluggedDrive(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard parts.count >= 2, parts[0] == "Volumes" else { return false }
        return !FileManager.default.fileExists(atPath: "/Volumes/\(parts[1])")
    }

    private static func appName(inPath path: String) -> String? {
        path.split(separator: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
    }

    // MARK: Privacy permissions

    private static let privacyServices: [(key: String, name: String, anchor: String)] = [
        ("kTCCServiceSystemPolicyAllFiles", "Full Disk Access", "Privacy_AllFiles"),
        ("kTCCServiceScreenCapture", "Screen Recording", "Privacy_ScreenCapture"),
        ("kTCCServiceAccessibility", "Accessibility", "Privacy_Accessibility"),
        ("kTCCServiceListenEvent", "Input Monitoring", "Privacy_ListenEvent"),
        ("kTCCServiceCamera", "Camera", "Privacy_Camera"),
        ("kTCCServiceMicrophone", "Microphone", "Privacy_Microphone"),
        ("kTCCServiceAppleEvents", "Automation", "Privacy_Automation"),
        ("kTCCServiceDeveloperTool", "Developer Tools", "Privacy_DevTools"),
    ]

    private static func privacy(fullAccess: Bool) -> HealthCheck {
        let openPrivacy = HealthAction(label: "Open Privacy and Security", kind: .url(SettingsPane.privacy("Privacy")))
        guard fullAccess else {
            return HealthCheck(
                status: .none,
                statusText: "Needs Full Disk Access",
                action: HealthAction(label: "Grant Access", kind: .url(SettingsPane.privacy("Privacy_AllFiles"))),
                details: []
            )
        }

        let rows = tccRows(appSupport.appending(path: "com.apple.TCC/TCC.db").path)
            + tccRows("/Library/Application Support/com.apple.TCC/TCC.db")

        var details: [HealthDetail] = []
        var missingTotal = 0
        for service in privacyServices {
            var clients: [String: Int] = [:]
            for row in rows where row.service == service.key { clients[row.client] = row.type }
            guard !clients.isEmpty else { continue }
            let missing = clients.filter { !isInstalled(client: $0.key, type: $0.value) }.keys.sorted()
            missingTotal += missing.count
            var subtitle = "\(clients.count) app\(clients.count == 1 ? "" : "s") allowed"
            if !missing.isEmpty {
                subtitle += ". Not installed: " + missing.map(displayName(client:)).joined(separator: ", ")
            }
            details.append(HealthDetail(
                title: service.name,
                subtitle: subtitle,
                isWarning: !missing.isEmpty,
                action: HealthAction(label: "Open \(service.name)", kind: .url(SettingsPane.privacy(service.anchor)))
            ))
        }

        return HealthCheck(
            status: missingTotal > 0 ? .warn : .ok,
            statusText: missingTotal > 0 ? "\(missingTotal) app\(missingTotal == 1 ? "" : "s") no longer installed" : "Looks fine",
            action: openPrivacy,
            details: details
        )
    }

    private static func tccRows(_ path: String) -> [(service: String, client: String, type: Int)] {
        var db: OpaquePointer?
        let uri = URL(filePath: path).absoluteString + "?immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let sql = "SELECT service, client, client_type FROM access WHERE auth_value = 2"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        var rows: [(String, String, Int)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let service = sqlite3_column_text(stmt, 0), let client = sqlite3_column_text(stmt, 1) else { continue }
            rows.append((String(cString: service), String(cString: client), Int(sqlite3_column_int(stmt, 2))))
        }
        return rows
    }

    /// Type 0 is a bundle ID, type 1 is a path to a tool.
    private static func isInstalled(client: String, type: Int) -> Bool {
        if type == 1 { return FileManager.default.fileExists(atPath: client) }
        if client.hasPrefix("com.apple.") { return true }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: client) != nil
    }

    private static func displayName(client: String) -> String {
        client.hasPrefix("/") ? URL(filePath: client).lastPathComponent : client
    }

    // MARK: Browser extensions

    private struct Browser {
        let name: String
        let bundleID: String
        let dataPath: String
        let extensionsPage: String
    }

    private static let chromiumBrowsers = [
        Browser(name: "Google Chrome", bundleID: "com.google.Chrome", dataPath: "Google/Chrome", extensionsPage: "chrome://extensions"),
        Browser(name: "Brave", bundleID: "com.brave.Browser", dataPath: "BraveSoftware/Brave-Browser", extensionsPage: "brave://extensions"),
        Browser(name: "Microsoft Edge", bundleID: "com.microsoft.edgemac", dataPath: "Microsoft Edge", extensionsPage: "edge://extensions"),
        Browser(name: "Arc", bundleID: "company.thebrowser.Browser", dataPath: "Arc/User Data", extensionsPage: "arc://extensions"),
    ]

    private static func extensions() -> HealthCheck {
        var details: [HealthDetail] = []
        var total = 0

        func add(_ browser: String, app: URL, names: [String], action: HealthAction) {
            let unique = Array(Set(names)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            total += unique.count
            let list = unique.prefix(5).joined(separator: ", ") + (unique.count > 5 ? ", and \(unique.count - 5) more" : "")
            details.append(HealthDetail(
                title: browser,
                subtitle: unique.isEmpty ? "No extensions" : "\(unique.count): \(list)",
                action: action
            ))
        }

        for browser in chromiumBrowsers {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else { continue }
            let root = appSupport.appending(path: browser.dataPath)
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            add(browser.name, app: app, names: chromiumExtensionNames(root: root),
                action: HealthAction(label: "Open Extensions", kind: .urlInApp(URL(string: browser.extensionsPage)!, app: app)))
        }

        if let firefox = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.mozilla.firefox") {
            add("Firefox", app: firefox, names: firefoxExtensionNames(),
                action: HealthAction(label: "Open Add-ons", kind: .urlInApp(URL(string: "about:addons")!, app: firefox)))
        }

        if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
            add("Safari", app: safari, names: safariExtensionNames(),
                action: HealthAction(label: "Open Safari", kind: .openApp(safari)))
            if let index = details.indices.last {
                details[index] = HealthDetail(
                    title: details[index].title,
                    subtitle: (details[index].subtitle ?? "") + ". In Safari, choose Settings, then Extensions.",
                    action: details[index].action
                )
            }
        }

        let browsers = details.count
        return HealthCheck(
            status: total > 0 ? .info : .ok,
            statusText: total > 0 ? "\(total) in \(browsers) browser\(browsers == 1 ? "" : "s")" : "No extensions",
            action: nil,
            details: details
        )
    }

    private static func chromiumExtensionNames(root: URL) -> [String] {
        let fm = FileManager.default
        let profiles = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { $0 == "Default" || $0.hasPrefix("Profile ") }
        var names: [String] = []
        for profile in profiles {
            let extRoot = root.appending(path: "\(profile)/Extensions")
            for id in (try? fm.contentsOfDirectory(atPath: extRoot.path)) ?? [] where !id.hasPrefix(".") {
                let versions = ((try? fm.contentsOfDirectory(atPath: extRoot.appending(path: id).path)) ?? []).sorted()
                guard let version = versions.last(where: { !$0.hasPrefix(".") }) else { continue }
                let dir = extRoot.appending(path: "\(id)/\(version)")
                guard let data = try? Data(contentsOf: dir.appending(path: "manifest.json")),
                      let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      manifest["theme"] == nil,
                      var name = manifest["name"] as? String else { continue }
                if name.hasPrefix("__MSG_") {
                    name = localized(name, in: dir, defaultLocale: manifest["default_locale"] as? String) ?? id
                }
                names.append(name)
            }
        }
        return names
    }

    /// Resolves "__MSG_appName__" from the extension's message files.
    private static func localized(_ token: String, in dir: URL, defaultLocale: String?) -> String? {
        let key = token.replacingOccurrences(of: "__MSG_", with: "").replacingOccurrences(of: "__", with: "").lowercased()
        for locale in [defaultLocale, "en", "en_US"].compactMap({ $0 }) {
            let file = dir.appending(path: "_locales/\(locale)/messages.json")
            guard let data = try? Data(contentsOf: file),
                  let messages = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (k, v) in messages where k.lowercased() == key {
                if let message = (v as? [String: Any])?["message"] as? String { return message }
            }
        }
        return nil
    }

    private static func firefoxExtensionNames() -> [String] {
        let profiles = appSupport.appending(path: "Firefox/Profiles")
        var names: [String] = []
        for profile in (try? FileManager.default.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: profile.appending(path: "extensions.json")),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let addons = json["addons"] as? [[String: Any]] else { continue }
            for addon in addons where addon["type"] as? String == "extension" && addon["location"] as? String == "app-profile" {
                if let name = (addon["defaultLocale"] as? [String: Any])?["name"] as? String { names.append(name) }
            }
        }
        return names
    }

    /// Safari extensions ship inside apps, so name each by its app.
    private static func safariExtensionNames() -> [String] {
        let output = ["com.apple.Safari.web-extension", "com.apple.Safari.content-blocker", "com.apple.Safari.extension"]
            .map { shell("/usr/bin/pluginkit", ["-mAv", "-p", $0]) }
            .joined(separator: "\n")
        return output.split(separator: "\n").compactMap { line in
            guard let path = line.split(separator: "\t").last(where: { $0.contains(".appex") }) else { return nil }
            return appName(inPath: String(path).trimmingCharacters(in: .whitespaces))
        }
    }

    // MARK: Spotlight

    private static func spotlight() -> HealthCheck {
        let rebuild = HealthAction(label: "Rebuild Spotlight Index", kind: .rebuildSpotlight)
        let status = Spotlight.appIndexStatus()
        guard status.enabled else {
            return HealthCheck(
                status: .warn,
                statusText: "Indexing is off",
                action: rebuild,
                details: [HealthDetail(
                    title: "Spotlight indexing is turned off",
                    subtitle: "Apps and files won't show up in search. Rebuilding turns it back on.",
                    isWarning: true
                )]
            )
        }

        let missing = status.all.filter { !status.indexed.contains($0) }
        // A few missing is normal while Spotlight catches up.
        guard !status.all.isEmpty, Double(missing.count) / Double(status.all.count) > 0.1 else {
            return HealthCheck(status: .ok, statusText: "Apps can be found", action: nil, details: [
                HealthDetail(title: "\(status.all.count - missing.count) of \(status.all.count) apps show up in search")
            ])
        }

        let names = missing.prefix(6).map { String($0.dropLast(4)) }.joined(separator: ", ")
            + (missing.count > 6 ? ", and \(missing.count - 6) more" : "")
        return HealthCheck(
            status: .warn,
            statusText: "\(missing.count) apps missing",
            action: rebuild,
            details: [
                HealthDetail(
                    title: "Only \(status.all.count - missing.count) of \(status.all.count) apps show up in search",
                    subtitle: "Missing: \(names)",
                    isWarning: true
                ),
                HealthDetail(
                    title: "Rebuilding fixes this",
                    subtitle: "macOS asks for your password, then rebuilds in the background. It can take up to an hour."
                ),
            ]
        )
    }

    // MARK: Battery

    private static func battery() -> HealthCheck {
        let openBattery = HealthAction(label: "Open Battery Settings", kind: .url(SettingsPane.battery))
        let output = shell("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"])
        guard let data = output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = json["SPPowerDataType"] as? [[String: Any]],
              let info = sections.lazy.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else {
            return HealthCheck(status: .none, statusText: "No battery", action: nil,
                               details: [HealthDetail(title: "This Mac doesn't have a battery")])
        }

        let cycles = info["sppower_battery_cycle_count"] as? Int
        let condition = info["sppower_battery_health"] as? String ?? "Unknown"
        let capacity = info["sppower_battery_health_maximum_capacity"] as? String
        let healthy = ["good", "normal"].contains(condition.lowercased())
            && (capacity.flatMap { Int($0.filter(\.isNumber)) } ?? 100) >= 80

        let summary = [capacity, cycles.map { "\($0) cycles" }].compactMap { $0 }.joined(separator: ", ")
        return HealthCheck(
            status: healthy ? .ok : .warn,
            statusText: summary.isEmpty ? condition : summary,
            action: openBattery,
            details: [
                HealthDetail(title: "Condition", subtitle: condition, isWarning: !healthy),
                HealthDetail(title: "Maximum capacity", subtitle: capacity ?? "Unknown"),
                HealthDetail(title: "Charge cycles", subtitle: cycles.map(String.init) ?? "Unknown"),
            ]
        )
    }

    // MARK: Helpers

    private static func shell(_ path: String, _ args: [String], environment: [String: String] = [:]) -> String {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private static func prettyPath(_ url: URL) -> String {
        url.path.replacingOccurrences(of: home.path, with: "~")
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: Actions

@MainActor
enum HealthActions {
    static func perform(_ action: HealthAction) {
        let workspace = NSWorkspace.shared
        switch action.kind {
        case .url(let url):
            workspace.open(url)
        case .urlInApp(let url, let app):
            workspace.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        case .openApp(let app):
            workspace.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        case .terminal(let command):
            // A .command file opens in Terminal and runs, with no extra permission prompt.
            let script = FileManager.default.temporaryDirectory.appending(path: "Sweep-update.command")
            let body = "#!/bin/zsh\n\(command)\necho\necho 'Done. You can close this window.'\n"
            try? body.write(to: script, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            workspace.open(script)
        case .trash(let url):
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        case .reveal(let url):
            workspace.activateFileViewerSelecting([url])
        case .rebuildSpotlight:
            _ = Spotlight.rebuildIndex()
        }
    }
}

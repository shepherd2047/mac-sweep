import AppKit
import Foundation

/// One thing an app left on disk, found by bundle ID or name.
struct AppFile: Identifiable, Hashable {
    enum Kind: String { case app, data, cache, prefs, startup, system, counted }
    let url: URL
    let kind: Kind
    var size: Int64 = 0
    /// Probably shared with other apps from the same maker; not ticked by default.
    var shared = false
    var id: String { url.path }

    var label: String {
        switch kind {
        case .app: tr("应用本身", "The app")
        case .data: tr("数据和设置", "Data")
        case .cache: tr("缓存和日志", "Caches & logs")
        case .prefs: tr("偏好设置", "Preferences")
        case .startup: tr("开机启动项", "Startup items")
        case .system: tr("系统级文件（需要密码）", "System-wide (needs password)")
        case .counted: tr("空间分析也算在它名下（请自行确认）", "Also counted for it in Space (check before removing)")
        }
    }
}

/// Finds an app and everything it has spread around the disk, like AppCleaner does.
enum Uninstaller {
    struct Identity {
        var ids: Set<String> = []     // lowercased bundle IDs of the app and its helpers/extensions
        var names: Set<String> = []   // normalized names, 4+ characters
        var teamID: String?
    }

    static func identity(of app: URL) -> Identity {
        var who = Identity()
        func add(_ url: URL, depth: Int) {
            guard let b = Bundle(url: url) else { return }
            if let id = b.bundleIdentifier { who.ids.insert(id.lowercased()) }
            if depth == 0 {
                for n in [url.deletingPathExtension().lastPathComponent,
                          b.object(forInfoDictionaryKey: "CFBundleName") as? String,
                          b.object(forInfoDictionaryKey: "CFBundleExecutable") as? String].compactMap({ $0 }) {
                    let k = AppInventory.normalize(n)
                    if k.count >= 4 { who.names.insert(k) }
                }
            }
            guard depth < 3 else { return }
            let contents = url.appendingPathComponent("Contents")
            for sub in ["PlugIns", "Library/LoginItems", "XPCServices", "Library/LaunchServices", "Helpers",
                        "Library/SystemExtensions", "Extensions", "Frameworks"] {
                for c in FS.children(contents.appendingPathComponent(sub))
                where ["app", "appex", "xpc", "systemextension"].contains(c.pathExtension) {
                    add(c, depth: depth + 1)
                }
            }
        }
        add(app, depth: 0)
        let (_, out) = FS.run("/usr/bin/codesign", ["-dv", app.path])
        if let line = out.split(separator: "\n").first(where: { $0.hasPrefix("TeamIdentifier=") }) {
            let t = String(line.dropFirst("TeamIdentifier=".count))
            if t != "not set" { who.teamID = t }
        }
        return who
    }

    private static let userLocations: [(String, AppFile.Kind)] = [
        ("Application Support", .data), ("Containers", .data), ("Group Containers", .data),
        ("Application Scripts", .data), ("Cookies", .data),
        ("Caches", .cache), ("HTTPStorages", .cache), ("WebKit", .cache), ("Logs", .cache),
        ("Saved Application State", .cache), ("Logs/DiagnosticReports", .cache),
        ("Preferences", .prefs), ("Preferences/ByHost", .prefs),
        ("LaunchAgents", .startup),
    ]
    private static let systemLocations = [
        "/Library/Application Support", "/Library/Caches", "/Library/Preferences", "/Library/Logs",
        "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools",
        "/private/var/db/receipts",
    ]

    /// Everything that belongs to `app`, the bundle itself first. Sizes are filled in.
    static func files(for app: URL, extra: [URL] = []) -> [AppFile] {
        let who = identity(of: app)
        let fda = FS.hasFullDiskAccess()
        var found: [AppFile] = [AppFile(url: app, kind: .app)]
        var seen: Set<String> = [app.path]

        func consider(_ url: URL, _ kind: AppFile.Kind) {
            guard !seen.contains(url.path), let m = match(url.lastPathComponent, who) else { return }
            seen.insert(url.path)
            found.append(AppFile(url: url, kind: kind, shared: m == .shared))
        }
        for (dir, kind) in userLocations {
            if !fda && dir.hasSuffix("Containers") { continue }
            for c in FS.children(FS.library.appendingPathComponent(dir)) { consider(c, kind) }
        }
        for dir in systemLocations {
            for c in FS.children(URL(fileURLWithPath: dir)) { consider(c, .system) }
        }
        for u in extra where !seen.contains(u.path) && FS.exists(u) && u.path != app.path {
            seen.insert(u.path)
            found.append(AppFile(url: u, kind: .counted))
        }
        // A folder inside a folder that is already listed adds nothing.
        found = found.filter { f in !found.contains { $0.url != f.url && f.url.path.hasPrefix($0.url.path + "/") } }
        return found.map { var f = $0; f.size = FS.size(f.url); return f }
    }

    private enum Match { case own, shared }

    private static func match(_ fileName: String, _ who: Identity) -> Match? {
        var n = fileName.lowercased()
        for ext in [".plist", ".savedstate", ".binarycookies", ".log", ".ips", ".crash", ".diag", ".bom", ".helper"]
        where n.hasSuffix(ext) { n = String(n.dropLast(ext.count)) }
        if n.hasPrefix("group.") { n = String(n.dropFirst(6)) }
        // Team-ID prefixed group containers ("UBF8T346G9.Office") are shared by a vendor's apps.
        if let team = who.teamID?.lowercased(), n.hasPrefix(team + ".") {
            let rest = String(n.dropFirst(team.count + 1))
            if who.ids.contains(where: { rest == $0 || rest.hasPrefix($0 + ".") }) { return .own }
            return .shared
        }
        for id in who.ids where n == id || n.hasPrefix(id + ".") { return .own }
        // Crash reports: "AppName-2026-12-01-101010"
        let base = String(n.split(separator: "-").first ?? Substring(n))
        let norm = AppInventory.normalize(n)
        for name in who.names where norm == name || AppInventory.normalize(base) == name { return .own }
        return nil
    }

    static func isRunning(_ app: URL) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == app.standardizedFileURL }
    }
}

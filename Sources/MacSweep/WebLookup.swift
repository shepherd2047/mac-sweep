import AppKit

/// "What is this and can I delete it?" — opens a web search for a file or folder.
/// The query only uses the meaningful tail of the path (e.g. "Claude/vm_bundles"),
/// never the home folder or user name.
enum WebLookup {
    /// Folders that say where something lives but not what it is.
    private static let generic: Set<String> = [
        "Users", "Library", "Application Support", "Caches", "Containers", "Group Containers",
        "Data", "Documents", "Preferences", "Logs", "private", "var", "System", "Volumes",
        "Developer", "Downloads", "Desktop", "Saved Application State", "WebKit", "HTTPStorages",
    ]

    static func query(for url: URL, hint: String? = nil) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var p = url.standardizedFileURL.path
        if p.hasPrefix(home) { p = String(p.dropFirst(home.count)) }
        let parts = p.split(separator: "/").map(String.init).filter { !generic.contains($0) }
        let tail = parts.suffix(2).joined(separator: "/")
        var terms = tail.isEmpty ? url.lastPathComponent : tail
        if let hint, !hint.isEmpty, !terms.localizedCaseInsensitiveContains(hint) { terms = hint + " " + terms }
        return tr("mac \"\(terms)\" 是什么 可以删除吗", "mac \"\(terms)\" what is it safe to delete")
    }

    static func open(_ url: URL, hint: String? = nil) {
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query(for: url, hint: hint))]
        if let u = c.url { NSWorkspace.shared.open(u) }
    }
}

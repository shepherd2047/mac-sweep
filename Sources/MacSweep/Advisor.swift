import Foundation
import Security

/// Asks Claude (with web search) what a file or folder is and whether deleting it is safe,
/// so the answer shows up inside MacSweep instead of a browser tab.
struct Verdict: Codable, Equatable {
    enum Call: String, Codable { case safe, caution, keep }
    var verdict: Call
    var what: String
    var effect: String
    var sources: [String]
    var date = Date()
}

enum AdvisorError: LocalizedError {
    case noEngine, failed(String)
    var errorDescription: String? {
        switch self {
        case .noEngine:
            return tr("没有可用的 AI：请登录 Claude Code，或在设置（⌘,）里填 Anthropic API 密钥。",
                      "No AI available: sign in to Claude Code, or add an Anthropic API key in Settings (⌘,).")
        case .failed(let m): return m
        }
    }
}

enum Advisor {
    // MARK: Engines

    enum Engine: String, CaseIterable, Identifiable {
        case auto, claudeCode, apiKey
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: tr("自动", "Automatic")
            case .claudeCode: "Claude Code"
            case .apiKey: tr("Anthropic API 密钥", "Anthropic API key")
            }
        }
    }

    static var engine: Engine {
        Engine(rawValue: UserDefaults.standard.string(forKey: "advisorEngine") ?? "") ?? .auto
    }

    static var claudeBinary: String? {
        let home = NSHomeDirectory()
        return [home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                home + "/.claude/local/claude"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: Cache (answers are kept so asking again is instant and free)

    private static let cacheKey = "advisorCache"
    static func cached(_ path: String) -> Verdict? {
        guard let d = UserDefaults.standard.data(forKey: cacheKey),
              let all = try? JSONDecoder().decode([String: Verdict].self, from: d) else { return nil }
        return all[path]
    }
    private static func store(_ v: Verdict, for path: String) {
        var all: [String: Verdict] = [:]
        if let d = UserDefaults.standard.data(forKey: cacheKey),
           let old = try? JSONDecoder().decode([String: Verdict].self, from: d) { all = old }
        all[path] = v
        if let d = try? JSONEncoder().encode(all) { UserDefaults.standard.set(d, forKey: cacheKey) }
    }

    // MARK: Ask

    static func ask(path: URL, size: Int64, lastUsed: Date?, note: String) async throws -> Verdict {
        let prompt = prompt(path: path, size: size, lastUsed: lastUsed, note: note)
        let v: Verdict
        switch engine {
        case .claudeCode: v = try await viaClaudeCode(prompt)
        case .apiKey: v = try await viaAPI(prompt)
        case .auto:
            if Keychain.apiKey != nil { v = try await viaAPI(prompt) }
            else if claudeBinary != nil { v = try await viaClaudeCode(prompt) }
            else { throw AdvisorError.noEngine }
        }
        store(v, for: path.path)
        return v
    }

    /// The home folder becomes "~" so the user name is never sent.
    static func prompt(path: URL, size: Int64, lastUsed: Date?, note: String) -> String {
        let shown = FS.tilde(path)
        let used = lastUsed.map { tr("最后使用 \(formatAge($0))", "last used \(formatAge($0))") } ?? ""
        let lang = isChinese ? "Simplified Chinese" : "English"
        return """
        A Mac user wants to free disk space and is deciding whether to delete this item:

        Path: \(shown)
        Kind: \(path.hasDirectoryPath || FS.isDir(path) ? "folder" : "file")
        Size: \(formatBytes(size)) \(used)
        What a disk cleaner guessed: \(note)

        Search the web to find out which app or system part creates it, what it holds, and what happens \
        if it is deleted (lost data? re-downloaded? app breaks?). Prefer the app maker's docs and \
        well-known forums. Then answer with ONLY a JSON object, no other text:
        {"verdict": "safe" | "caution" | "keep",
         "what": "one or two sentences: what this is",
         "effect": "one or two sentences: what happens after deleting it, and what to do first if anything",
         "sources": ["up to 3 URLs you relied on"]}
        "safe" = nothing is lost (cache, re-downloads by itself). "caution" = fine in some cases, explain which. \
        "keep" = deleting loses user data or breaks something. Write "what" and "effect" in \(lang).
        """
    }

    // MARK: Claude Code (uses the user's existing Claude login)

    private static let schema = #"{"type":"object","properties":{"verdict":{"type":"string","enum":["safe","caution","keep"]},"what":{"type":"string"},"effect":{"type":"string"},"sources":{"type":"array","items":{"type":"string"}}},"required":["verdict","what","effect","sources"]}"#

    private static func viaClaudeCode(_ prompt: String) async throws -> Verdict {
        guard let bin = claudeBinary else { throw AdvisorError.noEngine }
        return try await Task.detached {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MacSweepAdvisor")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let (status, out) = FS.run(bin, ["-p", prompt, "--tools", "WebSearch,WebFetch",
                                            "--allowedTools", "WebSearch,WebFetch", "--no-session-persistence",
                                            "--output-format", "json", "--json-schema", schema], cwd: dir)
            // stderr is mixed in, so take the last line that parses as the JSON result.
            let obj = out.split(separator: "\n").reversed().lazy.compactMap {
                try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
            }.first
            guard let obj else {
                throw AdvisorError.failed(tr("Claude Code 没有返回结果（\(status)）", "Claude Code returned nothing (\(status))"))
            }
            if obj["is_error"] as? Bool == true {
                let msg = obj["result"] as? String ?? ""
                if msg.localizedCaseInsensitiveContains("auth") || msg.localizedCaseInsensitiveContains("login") {
                    throw AdvisorError.failed(tr("Claude Code 登录已过期：在终端运行 claude 重新登录，或在设置里改用 API 密钥。",
                                                 "Claude Code's login has expired: run claude in Terminal to sign in, or use an API key in Settings."))
                }
                throw AdvisorError.failed("Claude Code: \(msg)")
            }
            if let s = obj["structured_output"], let v = decode(s) { return v }
            if let text = obj["result"] as? String, let v = decode(text) { return v }
            throw AdvisorError.failed(tr("看不懂 Claude 的回答", "Couldn't read Claude's answer"))
        }.value
    }

    // MARK: Anthropic API (key stored in the Keychain)

    private static func viaAPI(_ prompt: String) async throws -> Verdict {
        guard let key = Keychain.apiKey else { throw AdvisorError.noEngine }
        var messages: [[String: Any]] = [["role": "user", "content": prompt]]
        // Server tools can pause a long turn; send it back to let Claude finish.
        for _ in 0..<4 {
            let body: [String: Any] = [
                "model": "claude-opus-5-5",
                "max_tokens": 16000,
                "output_config": ["effort": "low"],
                "fallbacks": "default",
                "tools": [["type": "web_search_20260209", "name": "web_search", "max_uses": 4]],
                "messages": messages,
            ]
            var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            req.httpMethod = "POST"
            req.timeoutInterval = 300
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AdvisorError.failed(tr("API 没有返回结果", "The API returned nothing"))
            }
            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                let msg = (obj["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(http.statusCode)"
                throw AdvisorError.failed(http.statusCode == 401 ? tr("API 密钥无效", "Invalid API key") : msg)
            }
            let content = obj["content"] as? [[String: Any]] ?? []
            switch obj["stop_reason"] as? String {
            case "pause_turn":
                messages.append(["role": "assistant", "content": content])
                continue
            case "refusal":
                throw AdvisorError.failed(tr("Claude 拒绝回答这个问题", "Claude declined to answer"))
            default:
                let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
                if let v = decode(text) { return v }
                throw AdvisorError.failed(tr("看不懂 Claude 的回答", "Couldn't read Claude's answer"))
            }
        }
        throw AdvisorError.failed(tr("Claude 没能在时限内回答", "Claude didn't finish in time"))
    }

    /// Accepts a dictionary or a string that contains a JSON object somewhere in it.
    nonisolated static func decode(_ any: Any) -> Verdict? {
        var obj = any as? [String: Any]
        if obj == nil, let s = any as? String,
           let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b,
           let d = String(s[a...b]).data(using: .utf8) {
            obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        guard let obj, let raw = obj["verdict"] as? String, let call = Verdict.Call(rawValue: raw) else { return nil }
        return Verdict(verdict: call, what: obj["what"] as? String ?? "", effect: obj["effect"] as? String ?? "",
                       sources: (obj["sources"] as? [String] ?? []).prefix(3).map { $0 })
    }
}

/// The API key lives in the login Keychain, never in a file or UserDefaults.
enum Keychain {
    private static let service = "MacSweep Anthropic API key"

    static var apiKey: String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let s = String(data: d, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    static func setAPIKey(_ key: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(base as CFDictionary)
        guard let key, !key.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

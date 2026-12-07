import AppKit
import Foundation

/// Checks GitHub Releases for a newer MacSweep, downloads its DMG and replaces this copy of the app.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String, dmg: URL)
        case downloading
        case installing
        case failed(String)
    }

    static let repo = "shepherd2047/mac-sweep"
    @Published var state: State = .idle

    /// "1.1" from the bundle; "dev" when run from `swift run`.
    nonisolated static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    var isBusy: Bool { [.checking, .downloading, .installing].contains(state) }

    func check(silent: Bool = false) async {
        guard !isBusy else { return }
        state = .checking
        do {
            var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("MacSweep", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await URLSession.shared.data(for: req)
            struct Release: Decodable {
                struct Asset: Decodable { let name: String; let browser_download_url: URL }
                let tag_name: String
                let assets: [Asset]
            }
            let r = try JSONDecoder().decode(Release.self, from: data)
            let latest = r.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            if let dmg = r.assets.first(where: { $0.name.hasSuffix(".dmg") })?.browser_download_url,
               Self.isNewer(latest, than: Self.currentVersion) {
                state = .available(version: latest, dmg: dmg)
            } else {
                state = silent ? .idle : .upToDate
            }
        } catch {
            state = silent ? .idle : .failed(tr("无法连接 GitHub", "Couldn't reach GitHub"))
        }
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        func nums(_ s: String) -> [Int] {
            s.split(separator: "-").first.map { $0.split(separator: ".").compactMap { Int($0) } } ?? []
        }
        let x = nums(a), y = nums(b)
        guard !y.isEmpty else { return false } // dev build: never nag
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    func install() async {
        guard case .available(_, let dmgURL) = state else { return }
        state = .downloading
        do {
            let (tmp, _) = try await URLSession.shared.download(from: dmgURL)
            state = .installing
            let script = try await Task.detached { try Self.prepare(dmg: tmp) }.value
            // The script waits for us to quit, swaps the app and opens the new one.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = [script.path, "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
            try p.run()
            NSApp.terminate(nil)
        } catch {
            state = .failed(tr("更新失败：\(error.localizedDescription)", "Update failed: \(error.localizedDescription)"))
        }
    }

    /// Mounts the DMG, copies the app out and writes the swap script. Returns the script.
    nonisolated private static func prepare(dmg: URL) throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("MacSweepUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let mount = work.appendingPathComponent("mnt").path
        let (st, out) = FS.run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-mountpoint", mount])
        guard st == 0 else { throw NSError(domain: "MacSweep", code: 1, userInfo: [NSLocalizedDescriptionKey: out]) }
        defer { _ = FS.run("/usr/bin/hdiutil", ["detach", mount, "-force"]) }
        let newApp = work.appendingPathComponent("MacSweep.app")
        let (cst, err) = FS.run("/usr/bin/ditto", [mount + "/MacSweep.app", newApp.path])
        guard cst == 0 else { throw NSError(domain: "MacSweep", code: 2, userInfo: [NSLocalizedDescriptionKey: err]) }

        let script = work.appendingPathComponent("swap.sh")
        try """
        pid=$1; dest=$2
        while kill -0 $pid 2>/dev/null; do sleep 0.2; done
        rm -rf "$dest" && /usr/bin/ditto "\(newApp.path)" "$dest"
        /usr/bin/xattr -dr com.apple.quarantine "$dest" 2>/dev/null
        /usr/bin/open "$dest"
        rm -rf "\(work.path)"
        """.write(to: script, atomically: true, encoding: .utf8)
        return script
    }
}

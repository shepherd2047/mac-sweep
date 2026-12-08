import SwiftUI

/// "Can I delete this?" button: asks Claude with web search and shows the verdict in a popover.
struct AskButton: View {
    let path: URL
    let size: Int64
    var lastUsed: Date? = nil
    var note: String = ""
    var compact = false

    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            if compact {
                Image(systemName: "sparkle.magnifyingglass")
            } else {
                Label(tr("能删吗？", "Can I delete?"), systemImage: "sparkle.magnifyingglass")
                    .font(.caption.weight(.medium))
            }
        }
        .help(tr("让 Claude 上网查这是什么、删了有什么影响", "Ask Claude to search the web for what this is and whether it's safe to delete"))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VerdictPanel(path: path, size: size, lastUsed: lastUsed, note: note)
        }
    }
}

struct VerdictPanel: View {
    let path: URL
    let size: Int64
    let lastUsed: Date?
    let note: String

    @State private var verdict: Verdict?
    @State private var error: String?
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(nsImage: IconCache.icon(path)).resizable().frame(width: 20, height: 20)
                Text(path.lastPathComponent).font(.headline).lineLimit(1)
                Spacer()
                Text(formatBytes(size)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(FS.tilde(path)).font(.caption).foregroundStyle(.tertiary).lineLimit(2).truncationMode(.middle)
            Divider()

            if asking {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Claude 正在上网查…", "Claude is searching the web…")).font(.callout)
                        Text(tr("通常需要 20–60 秒", "Usually takes 20–60 seconds")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            } else if let v = verdict {
                VerdictBody(v: v)
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if let v = verdict, !asking {
                    Text(tr("查询于 \(v.date.formatted(date: .abbreviated, time: .shortened))",
                            "Checked \(v.date.formatted(date: .abbreviated, time: .shortened))"))
                        .font(.caption2).foregroundStyle(.tertiary)
                    Button(tr("重新查", "Ask again")) { Task { await ask() } }
                        .buttonStyle(.borderless).font(.caption)
                }
                Spacer()
                Button(tr("用 Google 搜", "Search Google")) { WebLookup.open(path) }
                    .buttonStyle(.borderless).font(.caption)
            }
        }
        .padding(16)
        .frame(width: 400)
        .task {
            if let c = Advisor.cached(path.path) { verdict = c } else { await ask() }
        }
    }

    private func ask() async {
        asking = true
        error = nil
        defer { asking = false }
        do {
            verdict = try await Advisor.ask(path: path, size: size, lastUsed: lastUsed, note: note)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct VerdictBody: View {
    let v: Verdict

    private var look: (title: String, symbol: String, color: Color) {
        switch v.verdict {
        case .safe: (tr("可以删", "Safe to delete"), "checkmark.circle.fill", .green)
        case .caution: (tr("看情况", "Depends"), "exclamationmark.circle.fill", .orange)
        case .keep: (tr("别删", "Keep it"), "xmark.octagon.fill", .red)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(look.title, systemImage: look.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(look.color)
            section(tr("这是什么", "What it is"), v.what)
            section(tr("删了会怎样", "If you delete it"), v.effect)
            if !v.sources.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr("来源", "Sources")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(v.sources, id: \.self) { s in
                        if let u = URL(string: s) {
                            Link(u.host() ?? s, destination: u).font(.caption).lineLimit(1)
                        }
                    }
                }
            }
            Text(tr("AI 的判断可能出错；清理的东西会先进废纸篓。", "AI can be wrong; cleaned items go to the Trash first."))
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

/// Settings (⌘,): which AI answers "Can I delete?".
struct AdvisorSettings: View {
    @AppStorage("advisorEngine") private var engine = Advisor.Engine.auto.rawValue
    @State private var key = ""
    @State private var hasKey = Keychain.apiKey != nil

    var body: some View {
        Form {
            Picker(tr("用哪个 AI 回答「能删吗？」", "AI for “Can I delete?”"), selection: $engine) {
                ForEach(Advisor.Engine.allCases) { Text($0.title).tag($0.rawValue) }
            }
            LabeledContent("Claude Code") {
                Text(Advisor.claudeBinary.map { FS.tilde(URL(fileURLWithPath: $0)) } ?? tr("未安装", "Not installed"))
                    .foregroundStyle(.secondary)
            }
            LabeledContent(tr("API 密钥", "API key")) {
                HStack {
                    SecureField(hasKey ? tr("已保存在钥匙串", "Saved in Keychain") : "sk-ant-…", text: $key)
                    Button(tr("保存", "Save")) { Keychain.setAPIKey(key); key = ""; hasKey = Keychain.apiKey != nil }
                        .disabled(key.isEmpty)
                    if hasKey {
                        Button(tr("删除", "Remove")) { Keychain.setAPIKey(nil); hasKey = false }
                    }
                }
            }
            Text(tr("自动：有 API 密钥就用密钥，否则用本机 Claude Code 的登录。只会发送路径（家目录显示为 ~）、大小和最后使用时间。",
                    "Automatic uses the API key if there is one, otherwise this Mac's Claude Code login. Only the path (home shown as ~), size and last-used date are sent."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}

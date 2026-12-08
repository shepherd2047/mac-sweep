import SwiftUI

/// Sheet opened from an app in Space › By app: everything the app has on disk, removed in one go.
struct AppRemoval: View {
    let app: InstalledApp
    /// Folders Space analysis counted for this app that the finder didn't match; listed, not ticked.
    var extra: [URL] = []
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var files: [AppFile] = []
    @State private var picked: Set<String> = []
    @State private var loading = true
    @State private var working = false
    @State private var confirm = false
    @State private var message: String?

    private var pickedSize: Int64 { files.filter { picked.contains($0.id) }.reduce(0) { $0 + $1.size } }
    private var groups: [(AppFile.Kind, [AppFile])] {
        let order: [AppFile.Kind] = [.app, .data, .cache, .prefs, .startup, .system, .counted]
        return order.compactMap { k in
            let fs = files.filter { $0.kind == k }
            return fs.isEmpty ? nil : (k, fs.sorted { $0.size > $1.size })
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: IconCache.icon(app.url)).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.title2.weight(.semibold))
                    Text(app.bundleID ?? FS.tilde(app.url)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !loading {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(formatBytes(files.reduce(0) { $0 + $1.size })).font(.rounded(26, .bold)).monospacedDigit()
                        Text(tr("\(files.count) 处", "\(files.count) location\(files.count == 1 ? "" : "s")"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)

            if loading {
                ProgressView(tr("正在查找相关文件…", "Finding related files…")).frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups, id: \.0) { kind, list in
                        Section(kind.rawValue == "app" ? tr("应用", "App") : list[0].label) {
                            ForEach(list) { f in FileRow(file: f, isOn: binding(f.id)) }
                        }
                    }
                    if !FS.hasFullDiskAccess() {
                        Text(tr("没有完全磁盘访问权限：Containers 里的数据没法检查，可能有遗漏。",
                                "Without Full Disk Access, Containers can't be checked, so some data may be missed."))
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                .listStyle(.inset)
            }

            Divider()
            HStack {
                if let message {
                    Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button(tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    confirm = true
                } label: {
                    Label(tr("卸载（\(formatBytes(pickedSize))）", "Uninstall (\(formatBytes(pickedSize)))"), systemImage: "trash.fill")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                .disabled(loading || working || picked.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 720, height: 560)
        .confirmationDialog(tr("卸载 \(app.name)？", "Uninstall \(app.name)?"), isPresented: $confirm) {
            Button(tr("移到废纸篓", "Move to Trash"), role: .destructive) { Task { await uninstall() } }
        } message: {
            Text(tr("选中的 \(picked.count) 处（\(formatBytes(pickedSize))）会移到废纸篓，清倒之前都能恢复。应用正在运行的话会先退出它。系统级文件可能需要输入管理员密码。",
                    "The \(picked.count) selected locations (\(formatBytes(pickedSize))) go to the Trash and can be restored until you empty it. The app is quit first if it's running. System-wide files may ask for your admin password."))
        }
        .task {
            let more = extra
            let found = await Task.detached { Uninstaller.files(for: app.url, extra: more) }.value
            files = found
            picked = Set(found.filter { !$0.shared && $0.kind != .counted }.map(\.id))
            loading = false
        }
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { picked.contains(id) }, set: { if $0 { picked.insert(id) } else { picked.remove(id) } })
    }

    private func uninstall() async {
        working = true
        defer { working = false }
        if let running = Uninstaller.isRunning(app.url) {
            running.terminate()
            for _ in 0..<50 where !running.isTerminated { try? await Task.sleep(for: .milliseconds(100)) }
            if !running.isTerminated {
                message = tr("\(app.name) 没有退出，请先手动退出它。", "\(app.name) didn't quit; quit it first.")
                return
            }
        }
        let chosen = files.filter { picked.contains($0.id) }
        let r = await Cleaner.trash(chosen.map(\.url))
        let left = chosen.filter { FS.exists($0.url) }
        let freed = chosen.filter { !FS.exists($0.url) }.reduce(0) { $0 + $1.size }
        store.record(LogEntry(ok: r.ok, title: tr("卸载 \(app.name)", "Uninstalled \(app.name)"), detail: r.detail, freed: freed))
        if left.isEmpty {
            dismiss()
        } else {
            files = left
            picked = Set(left.map(\.id))
            message = r.detail
        }
    }
}

private struct FileRow: View {
    let file: AppFile
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $isOn).toggleStyle(.checkbox).labelsHidden()
            Image(nsImage: IconCache.icon(file.url)).resizable().frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    if file.shared {
                        Text(tr("同厂商共用", "Shared by vendor")).font(.caption2.weight(.medium))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.orange.opacity(0.15), in: Capsule()).foregroundStyle(.orange)
                    }
                }
                Text(FS.tilde(file.url.deletingLastPathComponent())).font(.caption).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(formatBytes(file.size)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help(tr("在访达中显示", "Show in Finder"))
        }
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}

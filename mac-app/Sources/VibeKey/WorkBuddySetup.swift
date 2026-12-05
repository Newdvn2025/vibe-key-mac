import AppKit
import Foundation
import SwiftUI
import VibeKeyCore

/// WorkBuddy 接入：把生命周期事件接到与 Codex 相同的本机链路上，
/// 但带上 agent_kind=workbuddy，Mac 与设备据此区分“谁正在工作”。
enum WorkBuddyInstaller {
    static let events = CodexHook.events
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VibeKey/integration")
    }
    static var helper: URL { directory.appendingPathComponent("VibeKeyHook") }
    static var adapter: URL { directory.appendingPathComponent("vibekey-workbuddy-hook") }
    static var settings: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".workbuddy/settings.json") }
    static var bundledHelper: URL? { Bundle.main.url(forResource: "VibeKeyHook", withExtension: nil) }
    static var bundledAdapter: URL? { Bundle.main.url(forResource: "vibekey-workbuddy-hook", withExtension: nil) }

    /// 每个受支持的事件都指向本机适配器，且适配器可执行，才算接入完成。
    static func isInstalled() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: adapter.path),
              FileManager.default.isExecutableFile(atPath: helper.path),
              let data = try? Data(contentsOf: settings),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else { return false }
        for event in events {
            guard let groups = hooks[event] as? [[String: Any]] else { return false }
            let found = groups.contains { group in
                ((group["hooks"] as? [[String: Any]]) ?? []).contains {
                    ($0["command"] as? String)?.contains("vibekey-workbuddy-hook") == true
                }
            }
            guard found else { return false }
        }
        return true
    }

    /// 返回备份文件路径；无变化返回 nil。
    @discardableResult
    static func install() throws -> URL? {
        let fm = FileManager.default
        guard let source = bundledHelper, fm.isReadableFile(atPath: source.path) else { throw BridgeError.message("应用内的状态组件缺失，请重新安装完整 Vibe Key 应用。") }
        guard let script = bundledAdapter, fm.isReadableFile(atPath: script.path) else { throw BridgeError.message("应用内的 WorkBuddy 适配器缺失，请重新安装完整 Vibe Key 应用。") }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // 组件可能正被 Hook 调用占用：先写临时文件再原子替换，避免写入失败。
        let bytes = try Data(contentsOf: source)
        let staged = directory.appendingPathComponent("VibeKeyHook.\(UUID().uuidString)")
        try bytes.write(to: staged)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staged.path)
        guard CodexHook.digest(try Data(contentsOf: staged)) == CodexHook.digest(bytes) else {
            try? fm.removeItem(at: staged); throw BridgeError.message("组件校验失败，请重试安装。")
        }
        _ = try? fm.replaceItemAt(helper, withItemAt: staged)
        if !fm.fileExists(atPath: helper.path) { try fm.copyItem(at: staged, to: helper) }
        try? fm.removeItem(at: staged)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        let scriptBytes = try Data(contentsOf: script)
        try scriptBytes.write(to: adapter, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adapter.path)

        let original = fm.fileExists(atPath: settings.path) ? try Data(contentsOf: settings) : nil
        let updated = try CodexHook.merge(original, helper: adapter, suffix: { " " + $0 })
        // 写回前自检：确保产出的仍是合法 JSON 且保留原有字段。
        guard (try? JSONSerialization.jsonObject(with: updated)) != nil else { throw BridgeError.message("生成的配置无法解析，已放弃写入。") }
        var backup: URL?
        if let original, original != updated {
            backup = settings.deletingLastPathComponent().appendingPathComponent("settings.json.vibekey-backup-" + UUID().uuidString)
            try original.write(to: backup!, options: .atomic)
        }
        try updated.write(to: settings, options: .atomic)
        return backup
    }
}

final class WorkBuddySetup: ObservableObject {
    @Published var installed = false
    @Published var busy = false
    @Published var message = "点一次接入，自动写入事件适配器并合并 WorkBuddy 配置。"
    @Published var backup: String?
    @Published var lastEvent: Date?
    @Published var lastEventName = ""
    private var checked = false
    var configPath: String { WorkBuddyInstaller.settings.path }
    func refresh() { installed = WorkBuddyInstaller.isInstalled() }
    func refreshOnce() { guard !checked else { return }; checked = true; refresh() }
    func install() {
        guard !busy else { return }
        busy = true; backup = nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let backup = try WorkBuddyInstaller.install()
                DispatchQueue.main.async { [weak self] in
                    self?.busy = false; self?.installed = true
                    self?.backup = backup?.path
                    self?.message = backup == nil ? "已接入。WorkBuddy 工作时，设备会显示 WorkBuddy 正在工作。" : "已接入，原配置已备份。WorkBuddy 工作时，设备会显示 WorkBuddy 正在工作。"
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.busy = false; self?.message = error.localizedDescription
                }
            }
        }
    }
    func observe(_ event: AgentEvent) {
        guard event.kind == .workbuddy, abs(event.timestamp.timeIntervalSinceNow) < 30 else { return }
        lastEvent = event.timestamp; lastEventName = event.event; installed = true
    }
    func revealConfig() { NSWorkspace.shared.activateFileViewerSelecting([WorkBuddyInstaller.settings]) }
}

struct WorkBuddySetupPanel: View {
    @ObservedObject var setup: WorkBuddySetup
    private let tint = VibeStyle.mint
    @State private var showDetails = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: setup.installed ? "checkmark.circle.fill" : "point.3.connected.trianglepath.dotted").foregroundStyle(tint)
                Text(setup.installed ? "WorkBuddy 已接入" : "接入 WorkBuddy").font(.system(size: 15, weight: .semibold))
                Spacer()
                if setup.busy { ProgressView().controlSize(.small) }
            }
            Text(setup.message).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(setup.installed ? "重新安装 / 修复" : "一键接入") { setup.install() }
                    .buttonStyle(.borderedProminent).tint(tint).disabled(setup.busy)
                Button("重新检测") { setup.refresh() }.disabled(setup.busy)
            }
            if let last = setup.lastEvent, !setup.lastEventName.isEmpty {
                Text("最近事件 \(setup.lastEventName) · \(last.formatted(.dateTime.hour().minute().second()))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            DisclosureGroup("接入内容与隐私", isExpanded: $showDetails) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("复用 Codex 的同一套原生组件：只记录事件名、摘要后的会话标识、时间和来源标记。不保存对话、工具参数、结果或录音，也不会读取正文。")
                    Text("配置：" + setup.configPath).textSelection(.enabled)
                    if let backup = setup.backup { Text("备份：" + backup).textSelection(.enabled) }
                    Button("查看配置文件") { setup.revealConfig() }
                }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 8)
            }.font(.system(size: 12))
        }
        .padding(16).background(VibeStyle.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .onAppear { setup.refreshOnce() }
    }
}

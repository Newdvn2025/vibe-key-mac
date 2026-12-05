import AppKit
import SwiftUI
import VibeKeyCore

final class CodexSetup: ObservableObject {
    enum Stage { case idle, running, approval, waiting, connected, problem }
    @Published var stage: Stage = .idle
    @Published var completed = -1
    @Published var message = "点一次安装，自动检查环境、准备组件、合并配置并自检。"
    @Published var lastEvent: Date?
    @Published var lastEventName = ""
    @Published var backup: String?
    @Published var busy = false
    let steps = ["检测 Codex", "安装状态组件", "组件自检", "合并并备份配置", "检查 Codex 授权", "接收真实状态"]
    private let queue = DispatchQueue(label: "cn.aigchong.vibekey.codex-setup", qos: .utility)
    private var generation = UUID()
    var configPath: String { CodexInstaller.current().config.path }
    var title: String {
        switch stage {
        case .idle: return "连接 Codex"
        case .running: return "正在自动安装"
        case .approval: return "安装完成 · 等待 Codex 确认"
        case .waiting: return "组件已就绪 · 等待新任务"
        case .connected: return "已收到 Codex 真实状态"
        case .problem: return "需要处理一个问题"
        }
    }
    func install() {
        guard !busy else { return }
        busy = true; stage = .running; completed = -1; backup = nil
        let token = UUID(); generation = token
        queue.async { [weak self] in
            do {
                let result = try CodexInstaller.current().install { index, text in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.completed = index; self.message = text
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.busy = false; self.backup = result.backup?.path; self.finish(result.trust, detail: result.detail)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.busy = false; self.stage = .problem; self.message = error.localizedDescription
                }
            }
        }
    }
    func refresh() {
        guard !busy else { return }
        let installer = CodexInstaller.current()
        guard FileManager.default.fileExists(atPath: installer.directory.appendingPathComponent("receipt.json").path),
              FileManager.default.isExecutableFile(atPath: installer.helper.path), let codex = installer.codex else { return }
        busy = true
        queue.async { [weak self] in
            let result = CodexHookProbe.inspect(codex: codex, configHome: installer.config.deletingLastPathComponent(), helper: installer.helper)
            DispatchQueue.main.async { [weak self] in self?.busy = false; self?.finish(result.0, detail: result.1) }
        }
    }
    private func finish(_ trust: CodexTrust, detail: String) {
        completed = 4
        if let lastEvent, Date().timeIntervalSince(lastEvent) < 30 { stage = .connected; completed = 5; message = "状态已自动同步；设备连接后会一起显示。"; return }
        switch trust {
        case .approval: stage = .approval
        case .waiting: stage = .waiting
        case .blocked, .unavailable: stage = .problem
        }
        message = detail
    }
    func observe(_ event: AgentEvent) {
        guard CodexHook.events.contains(event.event), event.session.count == 32,
              abs(event.timestamp.timeIntervalSinceNow) < 30 else { return }
        lastEvent = event.timestamp; lastEventName = event.event; completed = 5; stage = .connected
        message = "真实状态正在同步到 Vibe Key。"
    }
    func openCodex() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
    func openApprovalWindow() {
        guard let codex = CodexInstaller.locateCodex() else { return }
        do {
            let engine = CodexInstaller.current()
            try FileManager.default.createDirectory(at: engine.directory, withIntermediateDirectories: true)
            let launcher = engine.directory.appendingPathComponent("确认-Codex-Hook.command")
            let script = "#!/bin/sh\n" +
                "printf '%s\\n' 'Vibe Key 状态组件已安装。请在下方 Codex 中输入 /hooks，审阅并信任 Vibe Key。完成后可关闭此窗口。'\n" +
                "cd " + CodexHook.quote(engine.home.path) + " || exit 1\n" +
                "exec " + CodexHook.quote(codex.path) + "\n"
            try script.write(to: launcher, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
            NSWorkspace.shared.open(launcher)
        } catch { message = "无法打开确认窗口，请在 Codex CLI 中输入 /hooks 完成信任。" }
    }
    func copyHooksCommand() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("/hooks", forType: .string) }
    func revealConfig() { NSWorkspace.shared.activateFileViewerSelecting([CodexInstaller.current().config]) }
}

struct CodexSetupPanel: View {
    @ObservedObject var setup: CodexSetup
    private let mint = VibeStyle.mint
    @State private var showDetails = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: setup.stage == .connected ? "checkmark.circle.fill" : "point.3.connected.trianglepath.dotted").foregroundStyle(mint)
                Text(setup.title).font(.system(size: 15, weight: .semibold))
                Spacer()
                if setup.busy { ProgressView().controlSize(.small) }
            }
            Text(setup.message).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if setup.stage != .idle {
                ForEach(Array(setup.steps.enumerated()), id: \.offset) { index, title in
                    HStack(spacing: 9) {
                        Image(systemName: index <= setup.completed ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(index <= setup.completed ? mint : Color.secondary)
                        Text(title).font(.system(size: 12))
                        if index == 4 && setup.stage == .approval { Text("待确认").font(.system(size: 11)).foregroundStyle(.orange) }
                    }
                }
            }
            HStack {
                Button(setup.stage == .idle ? "一键安装并接入" : "重新安装 / 修复") { setup.install() }
                    .buttonStyle(.borderedProminent).tint(mint).disabled(setup.busy)
                Button("重新检测") { setup.refresh() }.disabled(setup.busy)
                if setup.stage == .approval || setup.stage == .problem {
                    Button("打开授权窗口") { setup.openApprovalWindow() }
                    Button("复制 /hooks") { setup.copyHooksCommand() }
                }
            }
            if setup.stage == .approval {
                Text("安装已自动完成。Codex 要求你确认这份 Hook：点击“打开授权窗口”，在 Codex CLI 输入 /hooks，找到 Vibe Key 并信任；随后运行一个本地任务，Vibe Key 会自动完成连接。")
                    .font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("安装内容与隐私", isExpanded: $showDetails) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("只安装本应用自带的状态组件，保留并备份已有 Hook。记录事件名、摘要后的会话/轮次标识和时间，不记录对话、工具参数、结果或录音。无需 Python、API Key 或终端安装命令。")
                    Text("配置：" + setup.configPath).textSelection(.enabled)
                    if let backup = setup.backup { Text("备份：" + backup).textSelection(.enabled) }
                    Button("查看配置文件") { setup.revealConfig() }
                    Link("官方 Hook 授权说明", destination: URL(string: "https://learn.chatgpt.com/docs/hooks#review-and-trust-hooks")!)
                }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 8)
            }.font(.system(size: 12))
        }.padding(16).background(VibeStyle.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }
}

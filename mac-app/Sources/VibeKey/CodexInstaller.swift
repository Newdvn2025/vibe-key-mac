import AppKit
import Foundation
import Darwin
import VibeKeyCore

enum CodexTrust: String { case approval, waiting, unavailable, blocked }
struct CodexInstallResult {
    var config: URL
    var helper: URL
    var backup: URL?
    var trust: CodexTrust
    var detail: String
}
struct CodexInstaller {
    var home: URL = FileManager.default.homeDirectoryForCurrentUser
    var codexHome: URL?
    var source: URL
    var codex: URL?
    var directory: URL { home.appendingPathComponent("Library/Application Support/VibeKey/integration") }
    var helper: URL { directory.appendingPathComponent("VibeKeyHook") }
    var config: URL { (codexHome ?? home.appendingPathComponent(".codex")).appendingPathComponent("hooks.json") }
    private var fm: FileManager { .default }

    static func locateCodex() -> URL? {
        var candidates = [URL]()
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
            candidates += [app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"), app.appendingPathComponent("Contents/Resources/codex")]
        }
        candidates += ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"].map { URL(fileURLWithPath: $0) }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    static func bundledSource() -> URL { Bundle.main.resourceURL!.appendingPathComponent("VibeKeyHook") }
    static func current() -> Self {
        let custom = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        return Self(codexHome: custom, source: bundledSource(), codex: locateCodex())
    }
    func install(progress: (Int, String) -> Void) throws -> CodexInstallResult {
        guard let codex, fm.isExecutableFile(atPath: codex.path) else { throw BridgeError.message("未找到 Codex。请先安装或打开电脑上的 Codex，再点一键安装。") }
        guard fm.isExecutableFile(atPath: source.path) else { throw BridgeError.message("应用内的状态组件缺失，请重新安装完整 Vibe Key 应用。") }
        progress(0, "已找到 Codex；状态组件无需 Python 或额外下载")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = Darwin.open(directory.appendingPathComponent("install.lock").path, O_WRONLY | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw BridgeError.message("无法创建安装锁，请检查应用数据目录权限。") }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw BridgeError.message("另一次安装正在进行，请稍后重试。") }
        let original = fm.fileExists(atPath: config.path) ? try Data(contentsOf: config) : nil
        let updated = try CodexHook.merge(original, helper: helper)
        let sourceBytes = try Data(contentsOf: source)
        progress(1, "检查并准备内置原生状态组件")
        try sourceBytes.write(to: helper, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        guard CodexHook.digest(try Data(contentsOf: helper)) == CodexHook.digest(sourceBytes) else { throw BridgeError.message("组件校验失败，请重试安装。") }
        progress(2, "验证组件；测试事件只写临时目录")
        try selfTest()
        try fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let current = fm.fileExists(atPath: config.path) ? try Data(contentsOf: config) : nil
        guard current == original else { throw BridgeError.message("Codex 配置刚被其他程序修改，已保留该修改，请重试。") }
        var backup: URL?
        if let original, original != updated {
            let path = config.deletingLastPathComponent().appendingPathComponent("hooks.json.vibekey-backup-" + UUID().uuidString)
            try original.write(to: path, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path); backup = path
        }
        progress(3, original == updated ? "已有配置正确，无需重复写入" : "合并状态同步配置，保留其他 Hook")
        if original != updated {
            try updated.write(to: config, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        }
        let receipt: [String: Any] = ["installedAt": Date().timeIntervalSince1970, "helperSHA256": CodexHook.digest(sourceBytes), "config": config.path]
        try JSONSerialization.data(withJSONObject: receipt).write(to: directory.appendingPathComponent("receipt.json"), options: .atomic)
        progress(4, "配置已保存，检查 Codex 是否发现组件")
        let status = CodexHookProbe.inspect(codex: codex, configHome: config.deletingLastPathComponent(), helper: helper)
        return CodexInstallResult(config: config, helper: helper, backup: backup, trust: status.0, detail: status.1)
    }
    func selfTest() throws {
        let temporary = fm.temporaryDirectory.appendingPathComponent("vibekey-probe-" + UUID().uuidString)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temporary) }
        let destination = temporary.appendingPathComponent("events.jsonl")
        let input = try JSONSerialization.data(withJSONObject: ["hook_event_name": "SessionStart", "session_id": "vibekey-local-self-test", "prompt": "must-not-be-persisted"])
        let child = Process(), pipe = Pipe(); child.executableURL = helper
        child.standardInput = pipe; child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment; environment["VIBEKEY_EVENTS"] = destination.path; child.environment = environment
        let done = DispatchSemaphore(value: 0); child.terminationHandler = { _ in done.signal() }
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try child.run(); try pipe.fileHandleForWriting.write(contentsOf: input); try pipe.fileHandleForWriting.close()
        guard done.wait(timeout: .now() + 4) == .success else { child.terminate(); throw BridgeError.message("状态组件自检超时，请重新安装。") }
        guard child.terminationStatus == 0, let bytes = try? Data(contentsOf: destination),
              let event = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              event["event"] as? String == "SessionStart", (event["session"] as? String)?.count == 32,
              event["prompt"] == nil, !String(decoding: bytes, as: UTF8.self).contains("must-not-be-persisted") else { throw BridgeError.message("状态组件没有写入有效测试事件，请重试。") }
    }
}

// Read-only, public app-server protocol. Never edits trust state or auto-approves hooks.
enum CodexHookProbe {
    static func classify(_ response: [String: Any], helper: URL) -> (CodexTrust, String) {
        let entries = response["data"] as? [[String: Any]] ?? []
        let owned = entries.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.filter {
            $0["statusMessage"] as? String == CodexHook.marker && $0["command"] as? String == CodexHook.quote(helper.path)
        }
        guard owned.count == CodexHook.events.count else { return (.blocked, "Codex 未加载全部状态组件。请检查 Hook 开关或管理策略，随后重新检测。") }
        if owned.contains(where: { ($0["enabled"] as? Bool) != true }) { return (.blocked, "Vibe Key Hook 已被禁用，请在 Codex 的 /hooks 中启用后重新检测。") }
        if owned.contains(where: { !["trusted", "managed"].contains($0["trustStatus"] as? String ?? "") }) {
            return (.approval, "安装和自检已完成。请在 Codex 的 /hooks 中确认 Vibe Key；确认后会自动接收真实状态。")
        }
        return (.waiting, "Codex 已加载并信任状态组件。下一次本地任务产生事件后将自动显示已连通。")
    }
    static func inspect(codex: URL, configHome: URL, helper: URL) -> (CodexTrust, String) {
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = codex; child.arguments = ["app-server", "--stdio"]
        child.standardInput = input; child.standardOutput = output; child.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment; environment["CODEX_HOME"] = configHome.path; child.environment = environment
        child.currentDirectoryURL = configHome.deletingLastPathComponent()
        defer { try? input.fileHandleForWriting.close(); if child.isRunning { child.terminate() } }
        do {
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try child.run()
            func send(_ object: [String: Any]) throws {
                var data = try JSONSerialization.data(withJSONObject: object); data.append(0x0a)
                try input.fileHandleForWriting.write(contentsOf: data)
            }
            try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "vibekey", "version": "0.1.6"], "capabilities": ["experimentalApi": true]]])
            let deadline = Date().addingTimeInterval(8)
            var buffer = Data(), sent = false
            while Date() < deadline {
                var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
                if poll(&descriptor, 1, 100) <= 0 { continue }
                var bytes = [UInt8](repeating: 0, count: 8192)
                let n = Darwin.read(descriptor.fd, &bytes, bytes.count)
                if n <= 0 { break }; buffer.append(contentsOf: bytes.prefix(n))
                if buffer.count > 1_048_576 { break }
                while let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                    guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    if message["id"] as? Int == 1, !sent, message["result"] != nil {
                        try send(["method": "initialized"])
                        try send(["id": 2, "method": "hooks/list", "params": ["cwds": [configHome.deletingLastPathComponent().path]]]); sent = true
                    }
                    if message["id"] as? Int == 2, let result = message["result"] as? [String: Any] { return classify(result, helper: helper) }
                    if message["error"] != nil { return (.unavailable, "组件已安装并通过自检；当前 Codex 的状态检测接口不可用，请在 /hooks 检查后开始一个本地任务。") }
                }
            }
        } catch {}
        return (.unavailable, "组件已安装；未能读取 Codex 授权状态，请打开 /hooks 确认，然后开始一个本地任务。")
    }
}

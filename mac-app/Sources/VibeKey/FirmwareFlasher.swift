import AppKit
import CryptoKit
import Foundation

/// 已验证固件的元信息。expectedSHA256 来自同目录的 provenance JSON（若有）。
struct FirmwareImage: Identifiable {
    let url: URL
    let name: String
    let size: Int
    let expectedSHA256: String?
    var id: String { url.path }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

/// 一键烧录：先把本机串口让出来，再用 esptool 把已验证的合并镜像写到 0x0。
/// 本类不猜测设备状态：端口由用户/自动发现提供，成功与否以 esptool 退出码和输出为准。
final class FirmwareFlasher: ObservableObject {
    enum Phase: Equatable {
        case idle
        case preparing
        case verifying
        case flashing(Double)
        case succeeded
        case failed(String)
        var busy: Bool {
            switch self { case .preparing, .verifying, .flashing: return true; default: return false }
        }
        var title: String {
            switch self {
            case .idle: return "就绪"
            case .preparing: return "正在释放串口…"
            case .verifying: return "正在校验镜像…"
            case .flashing(let p): return "正在写入 \(Int(p * 100))%"
            case .succeeded: return "烧录完成，设备已重启"
            case .failed(let reason): return "未完成：\(reason)"
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lines: [String] = []
    private var process: Process?
    private var resumeAutoConnect = true
    private unowned var coordinator: Coordinator

    init(coordinator: Coordinator) { self.coordinator = coordinator }

    // MARK: - 可用镜像

    static func bundledImages() -> [FirmwareImage] {
        let fm = FileManager.default
        var directories: [URL] = []
        if let resources = Bundle.main.resourceURL { directories.append(resources.appendingPathComponent("firmware")) }
        directories.append(fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VibeKey/firmware"))
        var images: [FirmwareImage] = []
        for directory in directories {
            let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            for file in files where file.pathExtension == "bin" && file.lastPathComponent.contains("full") {
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let provenance = directory.appendingPathComponent(
                    (file.lastPathComponent as NSString).deletingPathExtension + ".json")
                images.append(FirmwareImage(url: file, name: file.lastPathComponent, size: size,
                                            expectedSHA256: expectedHash(in: provenance)))
            }
        }
        return images.sorted { $0.name > $1.name }
    }

    private static func expectedHash(in provenance: URL) -> String? {
        guard let data = try? Data(contentsOf: provenance),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (object["full_bin_sha256"] ?? object["full_image_sha256"] ?? object["sha256"]) as? String
    }

    // MARK: - 烧录

    /// port 必须是当前真实存在的串口路径；烧录期间会暂停自动连接并断开连接。
    func flash(_ image: FirmwareImage, port: String) {
        guard !phase.busy else { return }
        lines = []
        append("镜像：\(image.name)（\(image.sizeText)）")
        guard coordinator.phase == .idle else { fail("请先结束当前录音再烧录"); return }
        guard let tool = Self.locateTool() else {
            fail("未找到 esptool；可安装 ESP-IDF，或用环境变量 VIBEKEY_ESPTOOL 指定可执行文件路径")
            return
        }
        phase = .preparing
        resumeAutoConnect = coordinator.autoConnectEnabled
        coordinator.autoConnectEnabled = false
        coordinator.disconnectDevice()
        // 给系统一点时间释放端口，避免 esptool 报 port is busy。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.run(image: image, port: port, tool: tool)
        }
    }

    func cancel() {
        guard phase.busy, let process else { return }
        process.terminate()
        fail("已由用户取消")
    }

    private func run(image: FirmwareImage, port: String, tool: Tool) {
        phase = .verifying
        if let expected = image.expectedSHA256 {
            let actual = Self.sha256(image.url) ?? ""
            guard actual == expected else {
                fail("镜像哈希与记录不一致，已中止（期望 \(expected.prefix(12))…）")
                restore()
                return
            }
            append("镜像哈希一致：\(expected.prefix(12))…")
        } else {
            append("该镜像没有随附哈希记录，按原样写入")
        }
        phase = .flashing(0)
        append("写入端口 \(((port as NSString).lastPathComponent))…")
        let process = Process()
        process.executableURL = tool.command
        process.arguments = tool.prefix + [
            "--chip", "esp32c3",
            "-p", port,
            "-b", "460800",
            "--before", "default_reset",
            "--after", "hard_reset",
            "write_flash",
            "--flash_mode", "dio",
            "--flash_size", "8MB",
            "--flash_freq", "80m",
            "0x0", image.url.path
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            self?.consume(text)
        }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            fail("无法启动 esptool：\(error.localizedDescription)")
            restore()
            return
        }
        self.process = process
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            process.waitUntilExit()
            pipe.fileHandleForReading.readabilityHandler = nil
            let code = process.terminationStatus
            DispatchQueue.main.async { self?.didExit(code) }
        }
    }

    private func didExit(_ code: Int32) {
        process = nil
        if code == 0, case .failed = phase { return } // 已由用户取消
        if code == 0 {
            phase = .succeeded
            append("设备已复位，可重新连接")
        } else {
            fail(exitReason(code))
        }
        restore()
    }

    private func exitReason(_ code: Int32) -> String {
        let tail = lines.suffix(6).joined(separator: " ")
        if tail.localizedCaseInsensitiveContains("port is busy") || tail.localizedCaseInsensitiveContains("could not open") {
            return "串口被占用或设备未就绪；请拔插 USB 线、确认设备开机后重试"
        }
        if tail.localizedCaseInsensitiveContains("no serial data received") {
            return "设备没响应：请确认已开机（必要时在烧录瞬间按住 BOOT 键）"
        }
        return "esptool 退出码 \(code)"
    }

    private func restore() {
        coordinator.autoConnectEnabled = resumeAutoConnect
    }

    private func fail(_ reason: String) {
        phase = .failed(reason)
        append("错误：\(reason)")
    }

    private func append(_ text: String) {
        DispatchQueue.main.async { self.lines.append(text) }
    }

    /// esptool 输出里没有标准进度，这里只取它自己打印的百分比。
    private func consume(_ text: String) {
        let pieces = text.split(whereSeparator: { $0.isNewline || $0 == "\r" }).map(String.init)
        guard !pieces.isEmpty else { return }
        DispatchQueue.main.async {
            for piece in pieces {
                let trimmed = piece.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                self.lines.append(trimmed)
                if let percent = Self.percent(in: trimmed) {
                    self.phase = .flashing(min(max(percent / 100, 0), 1))
                } else if trimmed.localizedCaseInsensitiveContains("hash of data verified") {
                    self.phase = .flashing(1)
                }
            }
        }
    }

    private static func percent(in line: String) -> Double? {
        guard let range = line.range(of: #"\((\d{1,3}) %\)"#, options: .regularExpression) else { return nil }
        return Double(line[range].trimmingCharacters(in: CharacterSet(charactersIn: "() %")))
    }

    // MARK: - 工具与哈希

    private struct Tool { let command: URL; let prefix: [String] }

    private static func locateTool() -> Tool? {
        var candidates: [Tool] = []
        if let override = ProcessInfo.processInfo.environment["VIBEKEY_ESPTOOL"], !override.isEmpty {
            let url = URL(fileURLWithPath: override)
            candidates.append(Tool(command: url, prefix: looksLikePython(url) ? ["-m", "esptool"] : []))
        }
        let fm = FileManager.default
        let environments = (try? fm.contentsOfDirectory(atPath: fm.homeDirectoryForCurrentUser
            .appendingPathComponent(".espressif/python_env").path)) ?? []
        for environment in environments where environment.hasPrefix("idf") {
            candidates.append(Tool(command: fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".espressif/python_env/\(environment)/bin/python"),
                                    prefix: ["-m", "esptool"]))
        }
        candidates.append(Tool(command: URL(fileURLWithPath: "/usr/bin/python3"), prefix: ["-m", "esptool"]))
        candidates.append(Tool(command: URL(fileURLWithPath: "/opt/homebrew/bin/esptool"), prefix: []))
        candidates.append(Tool(command: URL(fileURLWithPath: "/usr/local/bin/esptool"), prefix: []))
        return candidates.first { probe($0) }
    }

    private static func looksLikePython(_ url: URL) -> Bool { url.lastPathComponent.contains("python") }

    private static func probe(_ tool: Tool) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: tool.command.path) else { return false }
        let process = Process()
        process.executableURL = tool.command
        process.arguments = tool.prefix + ["version"]
        process.standardOutput = Pipe(); process.standardError = Pipe()
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

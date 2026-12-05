import Foundation
import VibeKeyCore

final class HookMonitor {
    private let url: URL
    private var skipFirstLine = false
    private var offset: UInt64 = 0
    private var identity: UInt64?
    private var tail = Data()
    private var timer: Timer?
    private let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()
    var onEvent: ((AgentEvent) -> Void)?
    static var path: String { ProcessInfo.processInfo.environment["VIBEKEY_EVENTS"] ?? NSHomeDirectory() + "/.vibekey/events.jsonl" }
    var hasReceivedEvent = false
    init(url: URL = URL(fileURLWithPath: HookMonitor.path)) { self.url = url }
    func start() {
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
    }
    func stop() { timer?.invalidate(); timer = nil }
    func poll() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let length = (attrs[.size] as? NSNumber)?.uint64Value,
              let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value,
              let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        if identity != inode || length < offset {
            offset = length > 65536 ? length - 65536 : 0
            skipFirstLine = offset > 0; tail = Data(); identity = inode
        }
        guard length > offset else { return }
        do {
            try handle.seek(toOffset: offset)
            let bytes = try handle.read(upToCount: 65536) ?? Data()
            offset += UInt64(bytes.count); tail.append(bytes)
            if skipFirstLine, let newline = tail.firstIndex(of: 0x0a) {
                tail = Data(tail[(newline + 1)...]); skipFirstLine = false
            }
            while !skipFirstLine, let newline = tail.firstIndex(of: 0x0a) {
                let line = Data(tail[..<newline]); tail = Data(tail[(newline + 1)...])
                if line.count <= 4096, let event = try? decoder.decode(AgentEvent.self, from: line),
                   CodexHook.events.contains(event.event), event.session.count == 32,
                   event.session.allSatisfy({ $0.isHexDigit && $0.isASCII }) {
                    if abs(event.timestamp.timeIntervalSinceNow) < 30 { hasReceivedEvent = true }
                    onEvent?(event)
                }
            }
            if tail.count > 4096 { tail = Data() }
        } catch { return }
    }
}

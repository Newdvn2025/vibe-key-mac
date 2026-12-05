import Foundation
import Darwin
import VibeKeyCore

// No output or nonzero exit on failure: the bridge cannot steer/block an AI turn.
func main() throws {
    var data = Data()
    while let block = try FileHandle.standardInput.read(upToCount: 65536), !block.isEmpty {
        data.append(block); if data.count > 1_048_576 { return }
    }
    guard let event = CodexHook.sanitize(data) else { return }
    let environment = ProcessInfo.processInfo.environment
    let path = environment["VIBEKEY_EVENTS"] ?? NSHomeDirectory() + "/.vibekey/events.jsonl"
    let url = URL(fileURLWithPath: path)
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let lock = Darwin.open(path + ".lock", O_WRONLY | O_CREAT | O_CLOEXEC, 0o600)
    guard lock >= 0 else { return }; defer { Darwin.close(lock) }
    guard flock(lock, LOCK_EX) == 0 else { return }
    if let attrs = try? fm.attributesOfItem(atPath: path), let size = attrs[.size] as? NSNumber, size.intValue > 4_194_304 {
        let previous = path + ".previous"
        if fm.fileExists(atPath: previous) { try fm.removeItem(atPath: previous) }
        try fm.moveItem(atPath: path, toPath: previous)
    }
    let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
    var line = try encoder.encode(event); line.append(0x0a)
    let fd = Darwin.open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return }; defer { Darwin.close(fd) }
    try line.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return }; offset += n
        }
    }
}
try? main()

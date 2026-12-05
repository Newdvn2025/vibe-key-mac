import Foundation
import CryptoKit

public enum CodexHook {
    public static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop", "Interrupt", "SessionEnd"]
    public static let marker = "Vibe Key lifecycle metadata"
    public static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    public static func sanitize(_ data: Data, now: Date = Date()) -> AgentEvent? {
        guard data.count <= 1_048_576,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = object["hook_event_name"] as? String, events.contains(event),
              let session = (object["session_id"] ?? object["thread_id"]) as? String, !session.isEmpty,
              (object["agent_id"] as? String)?.isEmpty != false, (object["is_subagent"] as? Bool) != true else { return nil }
        func hashed(_ s: String) -> String { String(digest(Data(s.utf8)).prefix(32)) }
        let turn = object["turn_id"] as? String
        // 适配器显式标注来源；缺省按 Codex 处理，未知取值同样回落 Codex。
        let kind = AgentKind(rawValue: (object["agent_kind"] as? String) ?? "") ?? .codex
        return AgentEvent(event: event, session: hashed(session), turn: turn.flatMap { $0.isEmpty ? nil : hashed($0) }, timestamp: now, kind: kind)
    }
    public static func quote(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    /// 合并 Hook 配置。`suffix` 用于需要把事件名作为命令行参数传出去的宿主（如 WorkBuddy）。
    public static func merge(_ data: Data?, helper: URL, suffix: ((String) -> String)? = nil, remove: Bool = false) throws -> Data {
        var root: [String: Any] = [:]
        if let data {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw HookConfigError.invalid }
            root = parsed
        }
        if let value = root["hooks"], !(value is [String: Any]) { throw HookConfigError.invalid }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for event in events {
            if let value = hooks[event], !(value is [[String: Any]]) { throw HookConfigError.invalid }
            var groups = [[String: Any]]()
            for var group in hooks[event] as? [[String: Any]] ?? [] {
                guard let handlers = group["hooks"] as? [[String: Any]] else { throw HookConfigError.invalid }
                let kept = handlers.filter { item in
                    guard item["statusMessage"] as? String == marker, let command = item["command"] as? String else { return true }
                    return !command.contains("vibekey-hook") && !command.contains("VibeKeyHook")
                }
                if !kept.isEmpty || handlers.isEmpty { group["hooks"] = kept; groups.append(group) }
            }
            if !remove {
                let command = quote(helper.path) + (suffix?(event) ?? "")
                groups.append(["hooks": [["type": "command", "command": command, "timeout": 2, "statusMessage": marker]]])
            }
            if groups.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = groups }
        }
        root["hooks"] = hooks
        var result = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        result.append(0x0a); return result
    }
}
public enum HookConfigError: LocalizedError {
    case invalid
    public var errorDescription: String? { "Codex Hook 配置格式异常，已保留原文件，请修复后重试。" }
}

import Foundation

public enum AgentState: UInt8, Codable {
    case unknown = 0, idle, working, waiting, completed, failed, interrupted
    public var title: String {
        switch self { case .unknown: return "尚未收到状态"; case .idle: return "等待新任务"; case .working: return "正在工作"; case .waiting: return "等待你的操作"; case .completed: return "本轮已结束"; case .failed: return "发生错误"; case .interrupted: return "已中断" }
    }
}
/// 状态来源。多个 AI 同时接入时按来源分别归并，屏幕上显示“谁正在工作”。
public enum AgentKind: String, Codable, CaseIterable {
    case codex, workbuddy
    public var title: String { self == .codex ? "Codex" : "WorkBuddy" }
    /// 线上包里的编码，固件端据此显示来源名。
    public var code: UInt8 { self == .codex ? 0 : 1 }
    public init(code: UInt8) { self = code == 1 ? .workbuddy : .codex }
}
public struct AgentEvent: Codable {
    public var event: String
    public var session: String
    public var turn: String?
    public var timestamp: Date
    public var kind: AgentKind
    public init(event: String, session: String, turn: String? = nil, timestamp: Date = Date(), kind: AgentKind = .codex) {
        self.event = event; self.session = session; self.turn = turn; self.timestamp = timestamp; self.kind = kind
    }
    private enum Keys: String, CodingKey { case event, session, turn, timestamp, kind }
    // 旧版本的事件行没有 kind 字段：一律按 Codex 解释，保证历史文件可读。
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        event = try box.decode(String.self, forKey: .event)
        session = try box.decode(String.self, forKey: .session)
        turn = try box.decodeIfPresent(String.self, forKey: .turn)
        timestamp = try box.decode(Date.self, forKey: .timestamp)
        kind = (try? box.decode(AgentKind.self, forKey: .kind)) ?? .codex
    }
}
public struct AgentSession {
    public var state: AgentState
    public var updated: Date
    public var turn: String?
}
public struct AgentReducer {
    public private(set) var sessions = [String: AgentSession]()
    private var completed = Set<String>()
    public init() {}
    private func key(_ e: AgentEvent) -> String { e.kind.rawValue + ":" + e.session }
    private func prefix(_ kind: AgentKind) -> String { kind.rawValue + ":" }
    // Returns an ID only for an explicit, deduplicated main-turn Stop with a turn ID.
    public mutating func apply(_ e: AgentEvent, now: Date = Date()) -> String? {
        guard !e.session.isEmpty, e.session.count <= 128, e.timestamp.timeIntervalSince(now) > -86400, e.timestamp.timeIntervalSince(now) <= 5 else { return nil }
        let id = key(e)
        if let previous = sessions[id], previous.updated > e.timestamp { return nil }
        let previous = sessions[id]
        if ["Stop", "PreToolUse", "PostToolUse", "PermissionRequest"].contains(e.event),
           let expected = previous?.turn, let received = e.turn,
           expected != received, previous?.state == .working || previous?.state == .waiting { return nil }
        let state: AgentState
        switch e.event {
        case "SessionStart", "SessionEnd": state = .idle
        case "UserPromptSubmit", "PreToolUse", "PostToolUse": state = .working
        case "PermissionRequest": state = .waiting
        case "Stop": state = .completed
        case "Interrupt": state = .interrupted
        default: return nil
        }
        sessions[id] = AgentSession(state: state, updated: e.timestamp, turn: e.turn ?? previous?.turn)
        if sessions.count > 128, let key = sessions.min(by: { $0.value.updated < $1.value.updated })?.key { sessions.removeValue(forKey: key) }
        if e.event == "Stop", let turn = e.turn, !turn.isEmpty {
            let id = key(e) + ":" + turn
            if completed.insert(id).inserted { return id }
        }
        return nil
    }
    private func recent(_ kind: AgentKind, now: Date) -> [AgentSession] {
        let mark = prefix(kind)
        return sessions.filter { $0.key.hasPrefix(mark) && now.timeIntervalSince($0.value.updated) < 900 }.map(\.value)
    }
    public func state(of kind: AgentKind, now: Date = Date()) -> AgentState {
        let list = recent(kind, now: now)
        if list.contains(where: { $0.state == .waiting }) { return .waiting }
        if list.contains(where: { $0.state == .working }) { return .working }
        return list.max(by: { $0.updated < $1.updated })?.state ?? .unknown
    }
    public func state(now: Date = Date()) -> AgentState { active(now: now).state }
    /// 谁该被显示：在最近活跃的来源里，等待确认 > 正在工作 > 其他；同级时取更近的那一个。
    public func active(now: Date = Date()) -> (kind: AgentKind, state: AgentState) {
        func rank(_ s: AgentState) -> Int { s == .waiting ? 3 : s == .working ? 2 : 1 }
        var best: (AgentKind, AgentState, Date)?
        for kind in AgentKind.allCases {
            let value = state(of: kind, now: now)
            guard value != .unknown else { continue }
            let stamp = recent(kind, now: now).map(\.updated).max() ?? .distantPast
            if best == nil || rank(value) > rank(best!.1) || (rank(value) == rank(best!.1) && stamp > best!.2) { best = (kind, value, stamp) }
        }
        guard let best else { return (.codex, .unknown) }
        return (best.0, best.1)
    }
    public func lastUpdate(of kind: AgentKind, now: Date = Date()) -> Date? { recent(kind, now: now).map(\.updated).max() }
}
public struct DailyStats: Codable, Equatable {
    public var presses = 0
    public var voices = 0
    public var audioSeconds: Double = 0
    public var interrupted = 0
    public var turnIDs = Set<String>()
    public init() {}
}
public struct StatsBook: Codable {
    public var days = [String: DailyStats]()
    public init() {}
    public static func day(_ date: Date = Date()) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    public mutating func press(at date: Date = Date()) { days[Self.day(date), default: DailyStats()].presses += 1 }
    public mutating func voice(seconds: Double, forced: Bool, at date: Date = Date()) {
        guard seconds.isFinite, seconds >= 0 else { return }
        let key = Self.day(date)
        days[key, default: DailyStats()].voices += 1
        days[key, default: DailyStats()].audioSeconds += seconds
        if forced { days[key, default: DailyStats()].interrupted += 1 }
    }
    public mutating func turn(_ id: String, at date: Date = Date()) { days[Self.day(date), default: DailyStats()].turnIDs.insert(id) }
    public var today: DailyStats { days[Self.day()] ?? DailyStats() }
}
public struct VoiceOrder {
    public private(set) var session: UInt32?
    public private(set) var sequence: UInt32 = 0
    public private(set) var samples = 0
    public init() {}
    public mutating func start(_ id: UInt32) -> Bool { guard session == nil, id != 0 else { return false }; session = id; sequence = 0; samples = 0; return true }
    /// 校验并记账一个语音包。`adpcm` 为真时净荷是 4-bit 码流（1 字节 = 2 样本）。
    public mutating func audio(_ packet: Packet, adpcm: Bool = false) -> Bool {
        guard packet.session == session, packet.sequence == sequence, packet.payload.count > 0 else { return false }
        guard adpcm ? packet.payload.count <= 320 : (packet.payload.count <= 640 && packet.payload.count % 2 == 0) else { return false }
        sequence &+= 1
        samples += adpcm ? packet.payload.count * 2 : packet.payload.count / 2
        return true
    }
    public func validEnd(_ packet: Packet) -> Bool { session != nil && packet.session == session && packet.sequence == sequence && packet.payload.isEmpty }
    public mutating func clear() { session = nil; sequence = 0; samples = 0 }
}

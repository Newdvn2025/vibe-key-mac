import Foundation

public enum CompanionMood: String, CaseIterable {
    case idle, working, listening, waiting, done, concern, sleeping
    public var title: String {
        switch self {
        case .idle: return "小 V，随时陪你开口"
        case .working: return "我在认真想这件事"
        case .listening: return "嗯，我在听"
        case .waiting: return "这一步，需要你帮个忙"
        case .done: return "这一轮，做完啦"
        case .concern: return "遇到一点小问题，一起看看"
        case .sleeping: return "等你把我连上"
        }
    }
    public static func resolve(connected: Bool, recording: Bool, agent: AgentState) -> Self {
        if recording { return .listening }
        if !connected { return .sleeping }
        switch agent {
        case .working: return .working
        case .waiting: return .waiting
        case .completed: return .done
        case .failed, .interrupted: return .concern
        case .unknown, .idle: return .idle
        }
    }
}
public struct SetupReadiness {
    public var connected, accessibility, audioPermission, routeAvailable, imeInstalled, imeEnabled, trialConfirmed: Bool
    public init(connected: Bool, accessibility: Bool, audioPermission: Bool, routeAvailable: Bool, imeInstalled: Bool, imeEnabled: Bool, trialConfirmed: Bool) {
        self.connected=connected; self.accessibility=accessibility; self.audioPermission=audioPermission
        self.routeAvailable=routeAvailable; self.imeInstalled=imeInstalled; self.imeEnabled=imeEnabled; self.trialConfirmed=trialConfirmed
    }
    public var voiceReady: Bool { connected && accessibility && audioPermission && routeAvailable && imeInstalled && imeEnabled }
    public var complete: Bool { voiceReady && trialConfirmed }
    public var completedChecks: Int { [connected,accessibility,audioPermission,routeAvailable,imeInstalled,imeEnabled,trialConfirmed].filter { $0 }.count }
}
public enum VoiceTrial {
    public static func receivedCompleteVoice(voices: Int, interrupted: Int, seconds: Double, baselineVoices: Int, baselineInterrupted: Int, baselineSeconds: Double) -> Bool {
        seconds > baselineSeconds && voices - interrupted > baselineVoices - baselineInterrupted
    }
    public static func signature(route: String?, key: String) -> String { route.map { $0 + "|" + key } ?? "" }
}

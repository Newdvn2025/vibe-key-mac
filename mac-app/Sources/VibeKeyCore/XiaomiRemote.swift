import Foundation

public enum InputDeviceKind: String, CaseIterable {
    case passport, xiaomi
    public var title: String { self == .passport ? "AI Passport" : "小米蓝牙 2 Pro" }
}
public enum XiaomiKey: String, CaseIterable, Identifiable {
    case power, voice, up, down, left, right, ok, back, home, menu, tv, volumeUp, volumeDown
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .power:return "电源";case .voice:return "语音";case .up:return "上";case .down:return "下"
        case .left:return "左";case .right:return "右";case .ok:return "OK"
        case .back:return "返回";case .home:return "主页";case .menu:return "菜单";case .tv:return "TV"
        case .volumeUp:return "音量 +";case .volumeDown:return "音量 −"
        }
    }
    public var usage: UInt32 {
        switch self {
        case .power:return 0x66;case .voice:return 0x3e;case .up:return 0x52;case .down:return 0x51
        case .left:return 0x50;case .right:return 0x4f;case .ok:return 0x28;case .back:return 0xf1
        case .home:return 0x4a;case .menu:return 0x65;case .tv:return 0x35;case .volumeUp:return 0x80;case .volumeDown:return 0x81
        }
    }
    public static func from(usage: UInt32) -> XiaomiKey? { allCases.first { $0.usage == usage } }
    public func defaultAction(_ gesture: KeyGesture) -> ButtonAction {
        guard gesture == .short else { return .none }
        switch self {
        case .ok:return .enter;case .up:return .arrowUp;case .down:return .arrowDown
        case .left:return .arrowLeft;case .right:return .arrowRight;case .back:return .escape
        case .home:return .focus;case .tv:return .sendOrStop
        default:return .none
        }
    }
}
/// Monotonic time; repeats never re-arm a hold or emit both gestures.
public struct RemoteGestures {
    private var held: [XiaomiKey: (time: Double, fired: Bool)] = [:]
    public var threshold: Double = 0.55
    public init() {}
    public mutating func event(_ key: XiaomiKey, down: Bool, now: Double) -> KeyGesture? {
        if down { if held[key] == nil { held[key] = (now,false) };return nil }
        guard let press=held.removeValue(forKey:key),!press.fired else { return nil }
        return now-press.time >= threshold ? .long : .short
    }
    public mutating func advance(now: Double) -> [XiaomiKey] {
        let ready=held.filter { !$0.value.fired && now-$0.value.time >= threshold }.map(\.key)
        for key in ready { held[key]?.fired=true }
        return ready
    }
    public mutating func reset() { held.removeAll() }
}
/// ATVV wire values independently implemented from the MiRemote protocol reference.
public enum ATVV {
    public static let service="AB5E0001-5A21-4F05-BC7D-AF01F617B664"
    public static let tx="AB5E0002-5A21-4F05-BC7D-AF01F617B664"
    public static let audio="AB5E0003-5A21-4F05-BC7D-AF01F617B664"
    public static let control="AB5E0004-5A21-4F05-BC7D-AF01F617B664"
    public static let getCapabilities=Data([0x0a,1,0,0,3,3])
    public struct Capabilities: Equatable {
        public let version: UInt16
        public let frameBytes: Int
        public init?(data: Data) {
            let b=[UInt8](data)
            guard b.count>=7,b[0]==0x0b,(b[3]&2 != 0 || b[4]&2 != 0) else { return nil }
            version=UInt16(b[1])<<8 | UInt16(b[2])
            let size=Int(b[5])<<8 | Int(b[6]);frameBytes=size==0 ? 120 : size
            guard frameBytes>0,frameBytes<=320 else { return nil }
        }
        public var open: Data { version>=0x100 ? Data([0x0c,0]) : Data([0x0c,0,2]) }
        public func close(session: UInt8) -> Data { version>=0x100 ? Data([0x0d,session]) : Data([0x0d]) }
    }
}
public struct ATVVAudio {
    private var state=ADPCM.State()
    private var buffer=Data()
    private var headered: Bool?
    private var frameBytes: Int
    public init(frameBytes: Int=120) { self.frameBytes=frameBytes }
    public mutating func sync(_ data: Data) throws {
        let b=[UInt8](data)
        guard b.count>=7,b[0]==0x0a,b[6]<=88 else { throw ActionError.message("小米音频同步数据异常") }
        buffer.removeAll();state.predictor=Int32(Int16(bitPattern:UInt16(b[4])<<8 | UInt16(b[5])));state.index=Int(b[6])
    }
    public mutating func feed(_ data: Data) throws -> [Data] {
        guard !data.isEmpty else { return [] };buffer.append(data)
        guard buffer.count<=4096 else { throw ActionError.message("小米音频缓冲异常") }
        if headered == nil {
            guard buffer.count>=frameBytes else { return [] }
            if buffer.count % (frameBytes+6)==0 && buffer.count % frameBytes != 0 { headered=true }
            else if buffer.count % frameBytes==0 { headered=false }
            else { return [] }
        }
        let size=frameBytes+(headered == true ? 6 : 0)
        var pcm=[Data]()
        while buffer.count>=size {
            let frame=[UInt8](buffer.prefix(size));buffer.removeFirst(size)
            let offset=headered == true ? 6 : 0
            if offset>0 {
                guard frame[5]<=88 else { throw ActionError.message("小米音频帧头异常") }
                state.predictor=Int32(Int16(bitPattern:UInt16(frame[3])<<8 | UInt16(frame[4])));state.index=Int(frame[5])
            }
            // Passport uses low nibble first; ATVV uses high nibble first.
            pcm.append(ADPCM.decodePCM(frame.dropFirst(offset).map { ($0<<4)|($0>>4) },&state))
        }
        return pcm
    }
    public var hasPartialFrame: Bool { !buffer.isEmpty }
}

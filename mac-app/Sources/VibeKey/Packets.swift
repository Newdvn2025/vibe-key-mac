import Foundation
import VibeKeyCore

/// 线上包类型。0x01–0x0F 为设备→Mac，0x10–0x1F 为 Mac→设备。
enum PacketType {
    static let hello: UInt8 = 0x01       // 设备上线：payload [版本 u8, 电量 u8(百分比, 255=未知)]
    static let button: UInt8 = 0x02      // 按键事件：payload [键 u8(1=上,2=中,3=下), 1=按下/0=松开]
    static let audio: UInt8 = 0x03       // 语音 PCM16 单声道 16kHz，payload ≤ 640 字节(20ms)
    static let audioADPCM: UInt8 = 0x06   // 语音 IMA ADPCM 4-bit 16kHz：160 字节 = 320 样本(20ms)，BLE 链路使用
    static let voiceEnd: UInt8 = 0x04    // 本次语音正常结束，sequence = 期望的下一个序号
    static let voiceAbort: UInt8 = 0x05  // 设备侧中止（松键过早、采集失败等）
    static let diag: UInt8 = 0x07        // 链路诊断：payload [链路 u8, MTU u16 LE, 已发帧 u32, 已收帧 u32, 发送失败 u32]
    static let keyGesture: UInt8 = 0x08 // [button 1/3, gesture 0/1, host-handled 0/1]
    static let keyConfigAck: UInt8 = 0x09 // [remote short mask]
    static let keyConfig: UInt8 = 0x14 // [remote short mask], boot session
    static let page: UInt8 = 0x15 // [previous=0, next=1], boot session
    static let state: UInt8 = 0x10       // Codex 状态：payload [AgentState.rawValue u8]
    static let helloAck: UInt8 = 0x11    // Mac 应答设备上线：payload [协议版本 u8]
    static let voiceReady: UInt8 = 0x13 // Host has prepared the loopback and pressed the voice trigger.
    static let stats: UInt8 = 0x12       // 今日统计：payload UTF8 JSON
    static let error: UInt8 = 0x1F       // Mac 侧错误：payload UTF8 原因
}

/// 传输层抽象：第一版只有 USB 串口；后续 BLE 实现同一协议即可替换。
protocol PacketTransport: AnyObject {
    var onPacket: ((Packet) -> Void)? { get set }
    var onFailure: ((String) -> Void)? { get set }
    static var addresses: [String] { get }
    func connect(_ address: String)
    func disconnect()
    func send(_ packet: Packet)
}

extension SerialTransport: PacketTransport {
    static var addresses: [String] { ports }
}

/// 设备上报的链路体检结果，蓝牙调参时看它最直接。
struct LinkDiag: Equatable {
    let link: LinkKind
    let mtu: Int
    let tx: UInt32
    let rx: UInt32
    let dropped: UInt32
    var summary: String {
        let unit = link == .ble ? "蓝牙" : "USB"
        return mtu > 0 ? "\(unit) · 收 \(rx) 发 \(tx) · 丢包 \(dropped) · MTU \(mtu)" : "\(unit) · 收 \(rx) 发 \(tx) · 丢包 \(dropped)"
    }
}

enum PacketCodec {
    /// 按键包解析；格式非法返回 nil。
    static func button(_ payload: Data) -> (button: UInt8, down: Bool)? {
        guard payload.count == 2, (1...3).contains(payload[0]), payload[1] <= 1 else { return nil }
        return (payload[payload.startIndex], payload[payload.startIndex + 1] == 1)
    }
    /// 设备上线包解析。
    static func hello(_ payload: Data) -> (version: UInt8, battery: Int?) {
        guard payload.count >= 2 else { return (0, nil) }
        let b = payload[payload.startIndex + 1]
        return (payload[payload.startIndex], b == 255 ? nil : Int(b))
    }
    /// 链路诊断包解析（设备→Mac）。
    static func diag(_ payload: Data) -> LinkDiag? {
        guard payload.count == 15 else { return nil }
        let bytes = [UInt8](payload)
        func u32(_ at: Int) -> UInt32 {
            UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        let link: LinkKind = bytes[0] == 1 ? .ble : .usb
        return LinkDiag(link: link, mtu: Int(bytes[1]) | Int(bytes[2]) << 8, tx: u32(3), rx: u32(7), dropped: u32(11))
    }
    /// 今日统计包（Mac→设备）。
    static func statsPayload(_ today: DailyStats) -> Data {
        let object: [String: Any] = [
            "presses": today.presses,
            "voices": today.voices,
            "seconds": (today.audioSeconds * 10).rounded() / 10,
            "interrupted": today.interrupted,
            "turns": today.turnIDs.count
        ]
        if let data = try? JSONSerialization.data(withJSONObject: object) { return data }
        return Data("{}".utf8)
    }
}

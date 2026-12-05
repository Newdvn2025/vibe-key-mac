import Foundation

public struct Packet: Equatable {
    public var type: UInt8
    public var session: UInt32
    public var sequence: UInt32
    public var payload: Data
    public init(_ type: UInt8, session: UInt32 = 0, sequence: UInt32 = 0, payload: Data = Data()) {
        self.type = type; self.session = session; self.sequence = sequence; self.payload = payload
    }
    public func encoded() -> Data {
        precondition(payload.count <= 1024)
        var d = Data([0x56, 0x4b, 1, type])
        d.appendLE(UInt16(payload.count)); d.appendLE(session); d.appendLE(sequence); d.append(payload)
        d.appendLE(crc32(d)); return d
    }
}
public func crc32(_ data: Data) -> UInt32 {
    var c: UInt32 = 0xffffffff
    for b in data { c ^= UInt32(b); for _ in 0..<8 { c = (c >> 1) ^ (c & 1 == 1 ? 0xedb88320 : 0) } }
    return ~c
}
extension Data {
    public mutating func appendLE<T: FixedWidthInteger>(_ x: T) { var x = x.littleEndian; Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) } }
    public func u32(_ offset: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | (UInt32(self[startIndex + offset + $1]) << ($1 * 8)) } }
}
public struct WireDecoder {
    private var buffer = Data()
    public private(set) var corruptFrames = 0
    public init() {}
    public mutating func feed(_ data: Data) -> [Packet] {
        buffer.append(data); var packets = [Packet]()
        while buffer.count >= 14 {
            if buffer[0] != 0x56 || buffer[1] != 0x4b || buffer[2] != 1 { buffer.removeFirst(); buffer = Data(buffer); continue }
            let n = Int(buffer[4]) | Int(buffer[5]) << 8
            if n > 1024 { corruptFrames += 1; buffer.removeFirst(); buffer = Data(buffer); continue }
            if buffer.count < n + 18 { break }
            let frame = Data(buffer.prefix(n + 18))
            if crc32(Data(frame.prefix(n + 14))) != frame.u32(n + 14) {
                corruptFrames += 1; buffer.removeFirst(); buffer = Data(buffer); continue
            }
            packets.append(Packet(frame[3], session: frame.u32(6), sequence: frame.u32(10), payload: Data(frame[14..<(n + 14)])))
            buffer.removeFirst(n + 18); buffer = Data(buffer)
        }
        return packets
    }
}

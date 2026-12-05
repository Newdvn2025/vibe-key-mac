import Foundation

/// IMA ADPCM 4-bit 语音编解码，与固件 `main/vibe_adpcm.c` 逐位对齐。
///
/// 存在的原因：BLE 吃不下 16kHz/PCM16 的 256 kbps。4-bit ADPCM 把 20 ms
/// （320 样本）压成 160 字节 → 64 kbps，与蓝牙免提 mSBC 的宽带语音同档；
/// 160 字节 + 18 字节帧头 = 178 字节，小于默认 ATT MTU 净荷上限 182，
/// 一帧正好一个 notification，不需要分片。
///
/// 状态（predictor / 步长下标）跨包连续，语音会话开始时两侧一起复位。
/// 丢包由序列号校验判中断，不会带着错位的状态继续解。
public struct ADPCM {
    public struct State {
        public var predictor: Int32 = 0
        public var index: Int = 0
        public init() {}
        public mutating func reset() { predictor = 0; index = 0 }
    }
    /// 20 ms @16kHz。
    public static let frameSamples = 320
    /// 4-bit 下 320 样本 = 160 字节。
    public static let frameBytes = 160

    private static let steps: [Int32] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
        19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
        130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
        5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]
    private static let adjust: [Int] = [-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8]

    private static func clamp(_ value: Int32) -> Int32 { min(32767, max(-32768, value)) }
    private static func clampIndex(_ index: Int) -> Int { min(88, max(0, index)) }

    /// 解码：count 字节 → count*2 个 int16 样本（低半字节在前）。
    public static func decode(_ bytes: [UInt8], _ state: inout State) -> [Int16] {
        var out = [Int16]()
        out.reserveCapacity(bytes.count * 2)
        var predictor = state.predictor
        var index = state.index
        for i in 0..<(bytes.count * 2) {
            let code = (i & 1) == 0 ? Int(bytes[i >> 1] & 0x0F) : Int((bytes[i >> 1] >> 4) & 0x0F)
            let step = steps[index]
            var diffq = step >> 3
            if code & 1 != 0 { diffq += step >> 2 }
            if code & 2 != 0 { diffq += step >> 1 }
            if code & 4 != 0 { diffq += step }
            predictor = clamp((code & 8) != 0 ? predictor - diffq : predictor + diffq)
            index = clampIndex(index + adjust[code & 7])
            out.append(Int16(truncatingIfNeeded: predictor))
        }
        state.predictor = predictor
        state.index = index
        return out
    }

    /// 编码：count 个样本 → (count+1)/2 字节（低半字节放第 0 个样本）。
    public static func encode(_ samples: [Int16], _ state: inout State) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: (samples.count + 1) / 2)
        var predictor = state.predictor
        var index = state.index
        for i in 0..<samples.count {
            var diff = Int32(samples[i]) - predictor
            var code = 0
            if diff < 0 { code = 8; diff = -diff }
            let step = steps[index]
            var diffq = step >> 3
            if diff >= step { code |= 4; diff -= step; diffq += step }
            if diff >= (step >> 1) { code |= 2; diff -= step >> 1; diffq += step >> 1 }
            if diff >= (step >> 2) { code |= 1; diffq += step >> 2 }
            predictor = clamp((code & 8) != 0 ? predictor - diffq : predictor + diffq)
            index = clampIndex(index + adjust[code & 7])
            if (i & 1) == 0 { out[i >> 1] = UInt8(code & 0x0F) }
            else { out[i >> 1] = (out[i >> 1] & 0x0F) | (UInt8(code << 4) & 0xF0) }
        }
        state.predictor = predictor
        state.index = index
        return out
    }

    /// 解码并直接产出送给音频回环的 PCM16 小端字节流。
    public static func decodePCM(_ bytes: [UInt8], _ state: inout State) -> Data {
        let samples = decode(bytes, &state)
        var data = Data(count: samples.count * 2)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            for (i, sample) in samples.enumerated() {
                let value = UInt16(bitPattern: sample)
                base.storeBytes(of: value.littleEndian, toByteOffset: i * 2, as: UInt16.self)
            }
        }
        return data
    }
}

import XCTest
@testable import VibeKeyCore

final class ADPCMTests: XCTestCase {
    // 固件 tests/test_vibe_adpcm.c 用同一组输入（-32000 起、步长 200 的 16 样本斜坡）
    // 打印出的黄金向量。两侧必须逐位一致，否则 BLE 上会全程爆音。
    private let goldenBytes: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x09, 0x08, 0x08]
    private let goldenSamples: [Int16] = [-11, -41, -104, -240, -533, -1164, -2521, -5431,
                                          -11667, -25039, -30772, -29035, -30614, -29179, -30484, -29298]

    func testBitrateContractFitsOneNotification() {
        XCTAssertEqual(ADPCM.frameSamples, 320)
        XCTAssertEqual(ADPCM.frameBytes, 160)
        // 160 净荷 + 18 帧头必须小于默认 ATT MTU 的净荷上限，保证一帧一个 notification。
        XCTAssertLessThan(ADPCM.frameBytes + 18, 183)
    }

    func testDecodeMatchesFirmwareGoldenVector() {
        var state = ADPCM.State()
        XCTAssertEqual(ADPCM.decode(goldenBytes, &state), goldenSamples)
        XCTAssertEqual(state.predictor, -29298)
        XCTAssertEqual(state.index, 74)
    }

    func testEncodeMatchesFirmwareGoldenVector() {
        var input: [Int16] = []
        for i in 0..<16 { input.append(Int16(-32000 + i * 200)) }
        var state = ADPCM.State()
        XCTAssertEqual(ADPCM.encode(input, &state), goldenBytes)
        XCTAssertEqual(state.predictor, -29298)
        XCTAssertEqual(state.index, 74)
    }

    func testSilenceAndRoundTripQuality() {
        var enc = ADPCM.State(), dec = ADPCM.State()
        let silence = [Int16](repeating: 0, count: ADPCM.frameSamples)
        let bytes = ADPCM.encode(silence, &enc)
        XCTAssertEqual(bytes, [UInt8](repeating: 0, count: ADPCM.frameBytes))
        XCTAssertEqual(ADPCM.decode(bytes, &dec), silence)

        // 440Hz 正弦两包连续：状态跨包延续，接缝处不应出现新台阶。
        var source: [Int16] = []
        for i in 0..<(ADPCM.frameSamples * 2) {
            source.append(Int16(12000 * sin(2 * Double.pi * 440 * Double(i) / 16000)))
        }
        var e = ADPCM.State(), d = ADPCM.State()
        var stream: [UInt8] = []
        stream += ADPCM.encode(Array(source[0..<ADPCM.frameSamples]), &e)
        stream += ADPCM.encode(Array(source[ADPCM.frameSamples..<(ADPCM.frameSamples * 2)]), &e)
        var restored: [Int16] = []
        restored += ADPCM.decode(Array(stream[0..<ADPCM.frameBytes]), &d)
        restored += ADPCM.decode(Array(stream[ADPCM.frameBytes..<(ADPCM.frameBytes * 2)]), &d)
        XCTAssertEqual(restored.count, source.count)
        var worst = 0
        for i in 32..<source.count {
            let error = abs(Int(restored[i]) - Int(source[i]))
            if error > worst { worst = error }
        }
        XCTAssertLessThanOrEqual(worst, 2048)
        var seam = 0
        for i in ADPCM.frameSamples..<(ADPCM.frameSamples + 8) {
            let error = abs(Int(restored[i]) - Int(source[i]))
            if error > seam { seam = error }
        }
        XCTAssertLessThanOrEqual(seam, 2048)
    }

    func testDecodePCMProducesLittleEndianFrames() {
        var state = ADPCM.State()
        let pcm = ADPCM.decodePCM(goldenBytes, &state)
        XCTAssertEqual(pcm.count, goldenSamples.count * 2)
        for (i, sample) in goldenSamples.enumerated() {
            let bits = UInt16(bitPattern: sample)
            XCTAssertEqual(pcm[pcm.startIndex + i * 2], UInt8(bits & 0xFF))
            XCTAssertEqual(pcm[pcm.startIndex + i * 2 + 1], UInt8(bits >> 8))
        }
    }
}

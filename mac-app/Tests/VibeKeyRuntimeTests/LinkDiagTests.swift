import XCTest
@testable import VibeKey

final class LinkDiagTests: XCTestCase {
    // 设备端按小端拼：链路 u8、MTU u16、已发/已收/丢包各 u32。
    private func payload(link: UInt8, mtu: UInt16, tx: UInt32, rx: UInt32, dropped: UInt32) -> Data {
        var bytes: [UInt8] = [link, UInt8(mtu & 0xFF), UInt8(mtu >> 8)]
        for value in [tx, rx, dropped] {
            for shift in 0..<4 { bytes.append(UInt8((value >> (8 * shift)) & 0xFF)) }
        }
        return Data(bytes)
    }

    func testDiagDecodesLittleEndianCounters() {
        let diag = PacketCodec.diag(payload(link: 1, mtu: 247, tx: 0x0102_0304, rx: 900, dropped: 7))
        XCTAssertEqual(diag?.link, .ble)
        XCTAssertEqual(diag?.mtu, 247)
        XCTAssertEqual(diag?.tx, 0x0102_0304)
        XCTAssertEqual(diag?.rx, 900)
        XCTAssertEqual(diag?.dropped, 7)
        XCTAssertTrue(diag?.summary.contains("蓝牙") == true)
        XCTAssertTrue(diag?.summary.contains("MTU 247") == true)
    }

    func testUSBDiagHasNoMtu() {
        let diag = PacketCodec.diag(payload(link: 0, mtu: 0, tx: 12, rx: 34, dropped: 0))
        XCTAssertEqual(diag?.link, .usb)
        XCTAssertEqual(diag?.mtu, 0)
        XCTAssertFalse(diag?.summary.contains("MTU") == true)
    }

    func testMalformedDiagIsRejected() {
        XCTAssertNil(PacketCodec.diag(Data([0x01, 0x00])))
        XCTAssertNil(PacketCodec.diag(Data()))
    }

    func testLinkPreferenceDefaultsToUSB() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let coordinator = Coordinator(transport: FakeTransport(), defaults: defaults, routes: { [] }, devices: { [] })
        XCTAssertEqual(coordinator.preferredLink, .usb)
        XCTAssertNil(coordinator.bleRemembered)
        XCTAssertTrue(coordinator.bleAutoReconnect, "蓝牙自动重连默认开")
        coordinator.forgetBLEDevice()
        XCTAssertEqual(coordinator.preferredLink, .usb)
        XCTAssertNil(coordinator.bleLinkSummary, "未连蓝牙时不该显示链路体检")
    }
}

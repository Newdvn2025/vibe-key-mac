import XCTest
import VibeKeyCore
@testable import VibeKey
final class XiaomiVoiceTests:XCTestCase {
    func testHIDVoiceStartsWithoutATVVRequestAndDuplicateDoesNotRestart() {
        let t=XiaomiTransport(startBluetooth:false);var packets=[Packet]()
        t.onPacket={packets.append($0)}
        t.control(Data([0x0b,1,0,2,0,0,120]))
        t.handleKey(.voice,down:true);t.handleKey(.voice,down:true);t.control(Data([8]))
        XCTAssertEqual(packets.filter{$0.type==PacketType.button}.count,1)
        XCTAssertTrue(t.pressedKeys.contains(.voice))
        t.control(Data([0]));t.handleKey(.voice,down:false)
        XCTAssertFalse(t.pressedKeys.contains(.voice))
        XCTAssertEqual(packets.filter{$0.type==PacketType.voiceEnd}.count,1)
    }
    func testDisabledVoiceOnlyReportsKeyState() {
        let t=XiaomiTransport(startBluetooth:false);t.voiceEnabled=false;var packets=[Packet]()
        t.onPacket={packets.append($0)};t.control(Data([0x0b,1,0,2,0,0,120]))
        t.handleKey(.voice,down:true);t.control(Data([8]))
        XCTAssertFalse(packets.contains{$0.type==PacketType.button})
        t.handleKey(.right,down:true);XCTAssertTrue(t.pressedKeys.contains(.right))
        t.handleKey(.right,down:false);XCTAssertFalse(t.pressedKeys.contains(.right))
    }
}

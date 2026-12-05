import XCTest
import VibeKeyCore
@testable import VibeKey

final class ButtonConfigurationTests:XCTestCase {
    var dir:URL!, defaults:UserDefaults!, transport:FakeTransport!, keys:FakeKeyboard!, audio:FakeAudio!, c:Coordinator!
    override func setUp() {
        dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defaults=UserDefaults(suiteName:UUID().uuidString)!
        defaults.set("test-route",forKey:"audioRoute")
        transport=FakeTransport();keys=FakeKeyboard();audio=FakeAudio()
        c=Coordinator(transport:transport,keyboard:keys,bridge:audio,stats:StatsStore(directory:dir),defaults:defaults,
                      routes:{[AudioRoute(id:1,name:"Test",uid:"test-route")]})
    }
    override func tearDown() { c.shutdown();try? FileManager.default.removeItem(at:dir) }
    func hello(capable:Bool=true) {
        c.connect("test-port")
        c.handle(Packet(PacketType.hello,session:99,payload:Data([1,80,1])+Data("VibeKey/2".utf8)+(capable ? Data([1]) : Data())))
    }
    func ack(_ mask:UInt8,session:UInt32=99) { c.handle(Packet(PacketType.keyConfigAck,session:session,payload:Data([mask]))) }
    func gesture(_ button:UInt8=1,_ kind:UInt8=0,_ remote:UInt8=1,session:UInt32=99) {
        c.handle(Packet(PacketType.keyGesture,session:session,payload:Data([button,kind,remote])))
    }
    func testCapabilityHandshakeAndMatchingAcknowledgement() {
        hello();XCTAssertTrue(c.supportsKeyConfiguration)
        XCTAssertEqual(transport.packets.last(where:{$0.type==PacketType.keyConfig}),Packet(PacketType.keyConfig,session:99,payload:Data([0])))
        c.setButtonAction(button:1,gesture:.short,action:.enter)
        XCTAssertFalse(c.keyConfigurationApplied)
        gesture();XCTAssertTrue(keys.actions.isEmpty)
        ack(1,session:98);XCTAssertFalse(c.keyConfigurationApplied)
        ack(0);XCTAssertFalse(c.keyConfigurationApplied)
        ack(1);XCTAssertTrue(c.keyConfigurationApplied)
        gesture();XCTAssertEqual(keys.actions,["enter"])
    }
    func testHeartbeatsPreserveAcknowledgedConfigurationButRebootResendsIt() {
        hello();ack(0)
        let payload=Data([1,80,1])+Data("VibeKey/2".utf8)+Data([1])
        transport.packets.removeAll()
        for _ in 0..<60 { c.handle(Packet(PacketType.hello,session:99,payload:payload)) }
        XCTAssertTrue(c.keyConfigurationApplied)
        XCTAssertFalse(transport.packets.contains(where:{$0.type==PacketType.keyConfig}))
        c.handle(Packet(PacketType.hello,session:100,payload:payload))
        XCTAssertFalse(c.keyConfigurationApplied)
        XCTAssertTrue(transport.packets.contains(where:{$0.type==PacketType.keyConfig && $0.session==100}))
    }
    func testNativeShortNavigationDoesNotExecuteTwiceAndLongPressIsIndependent() {
        hello();ack(0);gesture(1,0,0)
        XCTAssertTrue(keys.actions.isEmpty)
        XCTAssertFalse(transport.packets.contains(where:{$0.type==PacketType.page}))
        c.setButtonAction(button:1,gesture:.long,action:.escape)
        gesture(1,1,1);XCTAssertEqual(keys.actions,["escape"])
        XCTAssertEqual(c.buttonAction(button:1,gesture:.short),.previousPage)
    }
    func testReversedNavigationUsesFirmwarePageCommandRatherThanAComputerKey() {
        hello();c.setButtonAction(button:1,gesture:.short,action:.nextPage);ack(1);gesture()
        XCTAssertTrue(keys.actions.isEmpty)
        XCTAssertEqual(transport.packets.last(where:{$0.type==PacketType.page}),Packet(PacketType.page,session:99,payload:Data([1])))
    }
    func testOldFirmwareDoesNotClaimShortMappingSupport() {
        hello(capable:false);XCTAssertFalse(c.supportsKeyConfiguration)
        c.setButtonAction(button:1,gesture:.short,action:.enter);gesture()
        XCTAssertFalse(c.keyConfigurationApplied);XCTAssertTrue(keys.actions.isEmpty)
        XCTAssertFalse(transport.packets.contains(where:{$0.type==PacketType.keyConfig}))
        c.handle(Packet(PacketType.button,payload:Data([1,1])))
        XCTAssertEqual(keys.actions,["enter"])
    }
    func testMalformedStaleAndVoiceInterleavedGesturesCannotTriggerActions() {
        hello();c.setButtonAction(button:1,gesture:.short,action:.enter);ack(1)
        gesture(session:98);gesture(2,0,1);gesture(1,2,1);gesture(1,1,0)
        XCTAssertTrue(keys.actions.isEmpty)
        c.handle(Packet(PacketType.button,session:5,payload:Data([2,1])))
        XCTAssertTrue(keys.down);gesture();XCTAssertTrue(keys.actions.isEmpty)
    }
    func testOnlyRealFunctionKeysCanBeConfiguredAndDisconnectClearsAcknowledgement() {
        hello();ack(0);c.setButtonAction(button:4,gesture:.short,action:.enter)
        XCTAssertNil(defaults.string(forKey:"buttonDownShort"))
        c.disconnectDevice();XCTAssertFalse(c.supportsKeyConfiguration);XCTAssertFalse(c.keyConfigurationApplied)
    }
}

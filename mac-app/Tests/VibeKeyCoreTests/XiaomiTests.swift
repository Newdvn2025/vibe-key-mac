import XCTest
@testable import VibeKeyCore

final class XiaomiTests:XCTestCase {
    func testModelKeysAreUniqueAndRejectOtherUsages() {
        XCTAssertEqual(XiaomiKey.allCases.count,13)
        XCTAssertEqual(Set(XiaomiKey.allCases.map(\.usage)).count,13)
        XCTAssertNil(XiaomiKey.from(usage:0x04))
        XCTAssertEqual(XiaomiKey.from(usage:0x3e),.voice)
    }
    func testHoldRepeatAndReleaseEmitExactlyOneGesture() {
        var g=RemoteGestures()
        XCTAssertNil(g.event(.ok,down:true,now:0))
        XCTAssertNil(g.event(.ok,down:true,now:0.4))
        XCTAssertEqual(g.advance(now:0.56),[.ok])
        XCTAssertTrue(g.advance(now:1).isEmpty)
        XCTAssertNil(g.event(.ok,down:false,now:1.1))
        XCTAssertNil(g.event(.ok,down:false,now:1.2))
        _=g.event(.ok,down:true,now:2)
        XCTAssertEqual(g.event(.ok,down:false,now:2.1),.short)
        _=g.event(.back,down:true,now:3)
        XCTAssertEqual(g.event(.back,down:false,now:4),.long)
        _=g.event(.home,down:true,now:5);g.reset()
        XCTAssertTrue(g.advance(now:10).isEmpty)
        XCTAssertNil(g.event(.home,down:false,now:10))
    }
    func testCapabilitiesVersionCommandsAndMalformedInput() {
        let caps=ATVV.Capabilities(data:Data([0x0b,1,0,2,0,0,120]))!
        XCTAssertEqual(caps.version,0x100);XCTAssertEqual(caps.frameBytes,120)
        XCTAssertEqual(caps.open,Data([0x0c,0]));XCTAssertEqual(caps.close(session:7),Data([0x0d,7]))
        let old=ATVV.Capabilities(data:Data([0x0b,0,4,0,2,0,0]))!
        XCTAssertEqual(old.open,Data([0x0c,0,2]));XCTAssertEqual(old.frameBytes,120)
        XCTAssertNil(ATVV.Capabilities(data:Data([0x0b,1])))
        XCTAssertNil(ATVV.Capabilities(data:Data([0x0b,1,0,0,0,0,120])))
        XCTAssertNil(ATVV.Capabilities(data:Data([0x0b,1,0,2,0,0xff,0xff])))
    }
    func testAudioUsesHighNibbleFirstAcrossPacketBoundaries() throws {
        var audio=ATVVAudio(frameBytes:2)
        XCTAssertTrue(try audio.feed(Data([0x17])).isEmpty)
        let actual=try audio.feed(Data([0x82]))
        var reference=ADPCM.State()
        XCTAssertEqual(actual,[ADPCM.decodePCM([0x71,0x28],&reference)])
        XCTAssertFalse(audio.hasPartialFrame)
        XCTAssertTrue(try audio.feed(Data([0x17])).isEmpty)
        try audio.sync(Data([0x0a,0,0,0,0,10,0]))
        var reset=ADPCM.State();reset.predictor=10
        XCTAssertEqual(try audio.feed(Data([0x17,0x82])),[ADPCM.decodePCM([0x71,0x28],&reset)])
        XCTAssertThrowsError(try audio.sync(Data([0x0a,0,0,0,0,0,89])))
    }
    func testHeaderedAudioStripsHeaderAndAppliesPerFrameState() throws {
        var audio=ATVVAudio(frameBytes:4)
        let result=try audio.feed(Data([0,1,0,0,10,0,0x17,0x82,0x24,0x90]))
        var expected=ADPCM.State();expected.predictor=10
        XCTAssertEqual(result,[ADPCM.decodePCM([0x71,0x28,0x42,0x09],&expected)])
    }
}

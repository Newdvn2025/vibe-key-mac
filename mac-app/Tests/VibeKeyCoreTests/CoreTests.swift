import XCTest
@testable import VibeKeyCore
final class CoreTests: XCTestCase {
    func testFragmentedAndCorruptedWire() {
        let packet = Packet(3, session: 42, sequence: 9, payload: Data([1,2,3,4]))
        let bytes = packet.encoded(); var decoder = WireDecoder(); var result = [Packet]()
        for b in Data("boot noise".utf8) + bytes { result += decoder.feed(Data([b])) }
        XCTAssertEqual(result, [packet])
        var bad = bytes; bad[14] ^= 1
        XCTAssertEqual(decoder.feed(bad + bytes), [packet]); XCTAssertEqual(decoder.corruptFrames, 1)
        XCTAssertEqual(crc32(Data("123456789".utf8)), 0xcbf43926)
    }
    func testSequenceAndSessionIsolation() {
        var order = VoiceOrder(); XCTAssertTrue(order.start(10)); XCTAssertFalse(order.start(11))
        XCTAssertFalse(order.audio(Packet(3, session: 11, payload: Data([0,0]))))
        XCTAssertFalse(order.audio(Packet(3, session: 10, sequence: 1, payload: Data([0,0]))))
        XCTAssertTrue(order.audio(Packet(3, session: 10, payload: Data([0,0]))))
        XCTAssertFalse(order.validEnd(Packet(4, session: 10))); XCTAssertTrue(order.validEnd(Packet(4, session: 10, sequence: 1)))
    }
    func testAgentOrderingDeduplicationAndStaleness() {
        let now = Date(); var reducer = AgentReducer()
        _ = reducer.apply(AgentEvent(event: "UserPromptSubmit", session: "a", turn: "t", timestamp: now), now: now)
        _ = reducer.apply(AgentEvent(event: "PermissionRequest", session: "a", timestamp: now.addingTimeInterval(1)), now: now)
        XCTAssertEqual(reducer.state(now: now), .waiting)
        XCTAssertNotNil(reducer.apply(AgentEvent(event: "Stop", session: "a", turn: "t", timestamp: now.addingTimeInterval(2)), now: now))
        XCTAssertNil(reducer.apply(AgentEvent(event: "Stop", session: "a", turn: "t", timestamp: now.addingTimeInterval(2)), now: now))
        _ = reducer.apply(AgentEvent(event: "UserPromptSubmit", session: "a", timestamp: now), now: now)
        XCTAssertEqual(reducer.state(now: now), .completed)
        XCTAssertEqual(reducer.state(now: now.addingTimeInterval(1000)), .unknown)
        _ = reducer.apply(AgentEvent(event: "UserPromptSubmit", session: "b", timestamp: now), now: now)
        XCTAssertEqual(reducer.state(now: now), .working)
    }
    func testDayBoundariesAndPersistence() throws {
        var book = StatsBook(); let yesterday = Date().addingTimeInterval(-86400)
        book.press(at: yesterday); book.press(); book.voice(seconds: 1.25, forced: true)
        book.turn("a:t"); book.turn("a:t")
        XCTAssertEqual(book.today.presses, 1); XCTAssertEqual(book.today.turnIDs.count, 1)
        let restored = try JSONDecoder().decode(StatsBook.self, from: JSONEncoder().encode(book))
        XCTAssertEqual(restored.today.audioSeconds, 1.25)
    }
    func testLateStopFromPreviousTurnCannotFinishCurrentTurn() {
        let now = Date(); var r = AgentReducer()
        _ = r.apply(AgentEvent(event:"UserPromptSubmit",session:"a",turn:"new",timestamp:now),now:now)
        _ = r.apply(AgentEvent(event:"PermissionRequest",session:"a",timestamp:now.addingTimeInterval(1)),now:now)
        XCTAssertNil(r.apply(AgentEvent(event:"Stop",session:"a",turn:"old",timestamp:now.addingTimeInterval(2)),now:now))
        XCTAssertEqual(r.state(now:now),.waiting)
        XCTAssertNotNil(r.apply(AgentEvent(event:"Stop",session:"a",turn:"new",timestamp:now.addingTimeInterval(3)),now:now))
    }
    func testSourcesAreTrackedSeparatelyAndWinnerIsExplicit() {
        let now = Date(); var r = AgentReducer()
        _ = r.apply(AgentEvent(event: "UserPromptSubmit", session: "a", timestamp: now, kind: .workbuddy), now: now)
        XCTAssertEqual(r.state(of: .workbuddy, now: now), .working)
        XCTAssertEqual(r.state(of: .codex, now: now), .unknown)
        XCTAssertEqual(r.active(now: now).kind, .workbuddy)
        // Codex 更晚开始工作 → 显示来源切到 Codex。
        _ = r.apply(AgentEvent(event: "UserPromptSubmit", session: "b", timestamp: now.addingTimeInterval(1), kind: .codex), now: now)
        XCTAssertEqual(r.active(now: now).kind, .codex)
        // 等待确认优先于正在工作。
        _ = r.apply(AgentEvent(event: "PermissionRequest", session: "b", timestamp: now.addingTimeInterval(2), kind: .codex), now: now)
        XCTAssertEqual(r.active(now: now).state, .waiting)
        XCTAssertEqual(r.active(now: now.addingTimeInterval(1000)).kind, .codex)
        XCTAssertEqual(r.active(now: now.addingTimeInterval(1000)).state, .unknown)
    }
    func testLegacyEventLineWithoutKindStaysCodex() throws {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        let line = Data("{\"event\":\"Stop\",\"session\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"timestamp\":1700000000}".utf8)
        let event = try decoder.decode(AgentEvent.self, from: line)
        XCTAssertEqual(event.kind, .codex)
        XCTAssertEqual(AgentKind(code: 1), .workbuddy); XCTAssertEqual(AgentKind(code: 0), .codex)
        XCTAssertEqual(AgentKind.workbuddy.code, 1)
    }
    func testFutureTimestampIsNotARealStatusSignal() {
        let now = Date(); var r = AgentReducer()
        _ = r.apply(AgentEvent(event:"UserPromptSubmit",session:"a",turn:"t",timestamp:now.addingTimeInterval(3600)),now:now)
        XCTAssertEqual(r.state(now:now),.unknown)
    }

}

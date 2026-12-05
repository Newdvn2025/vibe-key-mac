import XCTest
import VibeKeyCore
@testable import VibeKey
final class HookMonitorTests: XCTestCase {
    func testLargeLogStartsNearTailAndDoesNotReplayOldConnection() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        let encoder=JSONEncoder();encoder.dateEncodingStrategy = .secondsSince1970
        let old=AgentEvent(event:"Stop",session:String(repeating:"a",count:32),timestamp:Date().addingTimeInterval(-100))
        var data=Data(repeating:0x78,count:100_000);data.append(10)
        data.append(try encoder.encode(old));data.append(10);try data.write(to:url)
        let monitor=HookMonitor(url:url);var received=[AgentEvent]();monitor.onEvent={ received.append($0) }
        monitor.poll();XCTAssertEqual(received.count,1);XCTAssertFalse(monitor.hasReceivedEvent)
        let live=AgentEvent(event:"UserPromptSubmit",session:String(repeating:"b",count:32))
        let handle=try FileHandle(forWritingTo:url);try handle.seekToEnd();try handle.write(contentsOf:encoder.encode(live)+Data([10]));try handle.close()
        monitor.poll();XCTAssertTrue(monitor.hasReceivedEvent);XCTAssertEqual(received.count,2)
        monitor.poll();XCTAssertEqual(received.count,2)
    }
}

import XCTest
@testable import VibeKeyCore
final class InstanceTests: XCTestCase {
    func testOnlyOneProcessLeaseAndRecoveryAfterRelease() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("instance.lock")
        var first: InstanceLease? = InstanceLease(url: url)
        XCTAssertNotNil(first)
        XCTAssertNil(InstanceLease(url: url))
        first = nil
        XCTAssertNotNil(InstanceLease(url: url))
    }
}

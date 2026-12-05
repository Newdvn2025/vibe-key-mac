import XCTest
import UniformTypeIdentifiers
@testable import VibeKey
final class PermissionTests: XCTestCase {
    func testDragProviderContainsActualAppFileURL() {
        let url = URL(fileURLWithPath: "/Users/test/Applications/Vibe Key.app", isDirectory: true)
        let provider = PermissionHelp.dragProvider(url: url)
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        let e = expectation(description: "file URL")
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
            XCTAssertNil(error)
            let loaded: URL?
            if let value = item as? URL { loaded = value }
            else if let data = item as? Data { loaded = URL(dataRepresentation: data, relativeTo: nil) }
            else { loaded = nil }
            XCTAssertEqual(loaded, url); e.fulfill()
        }
        wait(for: [e], timeout: 2)
    }
}

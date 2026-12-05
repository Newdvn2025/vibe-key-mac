import XCTest
import VibeKeyCore
@testable import VibeKey
final class CodexInstallerTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory=FileManager.default.temporaryDirectory.appendingPathComponent("vibekey-install-test-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at:directory) }
    private func installer() throws -> CodexInstaller {
        let helper=Bundle(for:Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("VibeKeyHook")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath:helper.path))
        return CodexInstaller(home:directory,source:helper,codex:URL(fileURLWithPath:"/usr/bin/true"))
    }
    func testInstallRunsRealHelperInIsolatedDirectoryAndBacksUpConfig() throws {
        let engine=try installer()
        try FileManager.default.createDirectory(at:engine.config.deletingLastPathComponent(),withIntermediateDirectories:true)
        let original=Data("{\"keep\":true,\"hooks\":{}}".utf8)
        try original.write(to:engine.config)
        var steps=[Int]()
        let result=try engine.install { index,_ in steps.append(index) }
        XCTAssertEqual(steps,[0,1,2,3,4])
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(result.backup)),original)
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.appendingPathComponent(".vibekey/events.jsonl").path))
        let first=try Data(contentsOf:engine.config)
        let repeated=try engine.install { _,_ in }
        XCTAssertNil(repeated.backup); XCTAssertEqual(first,try Data(contentsOf:engine.config))
        try engine.selfTest()
    }
    func testInvalidUserConfigIsLeftByteForByteUnchanged() throws {
        let engine=try installer()
        try FileManager.default.createDirectory(at:engine.config.deletingLastPathComponent(),withIntermediateDirectories:true)
        let invalid=Data("{ invalid personal config".utf8); try invalid.write(to:engine.config)
        XCTAssertThrowsError(try engine.install { _,_ in })
        XCTAssertEqual(try Data(contentsOf:engine.config),invalid)
        XCTAssertFalse(FileManager.default.fileExists(atPath:engine.helper.path))
    }
    func testUntrustedMissingAndTrustedAreNeverConfusedWithLiveConnection() {
        let helper=URL(fileURLWithPath:"/test/VibeKeyHook")
        func response(_ status:String) -> [String:Any] {
            ["data":[["hooks":CodexHook.events.map { ["eventName":$0,"statusMessage":CodexHook.marker,"command":CodexHook.quote(helper.path),"enabled":true,"trustStatus":status] }]]]
        }
        XCTAssertEqual(CodexHookProbe.classify(response("untrusted"),helper:helper).0,.approval)
        XCTAssertEqual(CodexHookProbe.classify(response("modified"),helper:helper).0,.approval)
        XCTAssertEqual(CodexHookProbe.classify(response("trusted"),helper:helper).0,.waiting)
        XCTAssertEqual(CodexHookProbe.classify(["data":[]],helper:helper).0,.blocked)
    }
}

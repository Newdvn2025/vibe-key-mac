import XCTest
@testable import VibeKeyCore
final class CodexHookTests: XCTestCase {
    func testOnlyMetadataSurvivesAndIDsAreHashed() throws {
        let input: [String: Any] = ["hook_event_name":"UserPromptSubmit", "session_id":"private-session", "turn_id":"private-turn", "agent_id":NSNull(), "prompt":"secret", "tool_input":["token":"secret"], "transcript_path":"private-path"]
        let record = try XCTUnwrap(CodexHook.sanitize(JSONSerialization.data(withJSONObject: input)))
        XCTAssertEqual(record.event,"UserPromptSubmit"); XCTAssertEqual(record.session.count,32)
        let bytes = try JSONEncoder().encode(record)
        let output = String(decoding: bytes,as:UTF8.self)
        for value in ["secret","private-session","private-turn","private-path","tool_input"] { XCTAssertFalse(output.contains(value)) }
        XCTAssertNil(CodexHook.sanitize(Data(repeating:0,count:1_048_577)))
        XCTAssertNil(CodexHook.sanitize(Data("{}".utf8)))
        XCTAssertNil(CodexHook.sanitize(Data("{\"hook_event_name\":\"Stop\",\"session_id\":\"s\",\"agent_id\":\"sub\"}".utf8)))
    }
    func testMergeIsIdempotentPreservesOtherGroupsAndQuotesPath() throws {
        let source=Data("{\"other\":42,\"hooks\":{\"Stop\":[{\"matcher\":\"keep\",\"hooks\":[{\"type\":\"command\",\"command\":\"echo keep\"}]}]}}".utf8)
        let helper=URL(fileURLWithPath:"/Users/O'Brien/Application Support/VibeKeyHook")
        let one=try CodexHook.merge(source,helper:helper)
        XCTAssertEqual(one,try CodexHook.merge(one,helper:helper))
        let config=try XCTUnwrap(JSONSerialization.jsonObject(with:one) as? [String:Any])
        XCTAssertEqual(config["other"] as? Int,42)
        let hooks=try XCTUnwrap(config["hooks"] as? [String:Any]); XCTAssertEqual((hooks["Stop"] as? [Any])?.count,2)
        XCTAssertTrue(String(decoding:one,as:UTF8.self).contains("O'\\\\''Brien") || CodexHook.quote(helper.path).contains("'\\''"))
        let removed=try CodexHook.merge(one,helper:helper,remove:true)
        let cleaned=try XCTUnwrap(JSONSerialization.jsonObject(with:removed) as? [String:Any])
        let groups=try XCTUnwrap((cleaned["hooks"] as? [String:Any])?["Stop"] as? [[String:Any]])
        XCTAssertEqual(groups.count,1); XCTAssertEqual(groups[0]["matcher"] as? String,"keep")
    }
    func testWorkBuddyAdapterIsTaggedAsItsOwnSource() throws {
        let input: [String: Any] = ["hook_event_name":"PreToolUse","session_id":"wb-session","agent_kind":"workbuddy","prompt":"secret","tool_input":["token":"secret"]]
        let record = try XCTUnwrap(CodexHook.sanitize(JSONSerialization.data(withJSONObject: input)))
        XCTAssertEqual(record.kind,.workbuddy); XCTAssertEqual(record.session.count,32)
        let out = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        XCTAssertTrue(out.contains("workbuddy"))
        for value in ["secret","wb-session","tool_input"] { XCTAssertFalse(out.contains(value)) }
        let unknown: [String: Any] = ["hook_event_name":"Stop","session_id":"s","agent_kind":"who-knows"]
        XCTAssertEqual(try CodexHook.sanitize(JSONSerialization.data(withJSONObject: unknown))?.kind,.codex)
    }
    func testMergeCanAppendEventArgumentForWorkBuddy() throws {
        let helper = URL(fileURLWithPath: "/tmp/vibekey-workbuddy-hook")
        let merged = try CodexHook.merge(nil, helper: helper, suffix: { " " + $0 })
        let text = String(decoding: merged, as: UTF8.self)
        XCTAssertTrue(text.contains("vibekey-workbuddy-hook' Stop"))
        XCTAssertTrue(text.contains("vibekey-workbuddy-hook' SessionStart"))
        let plain = String(decoding: try CodexHook.merge(nil, helper: helper), as: UTF8.self)
        XCTAssertFalse(plain.contains("Stop'"))
        XCTAssertTrue(plain.contains("vibekey-workbuddy-hook'"))
    }
    func testMalformedConfigCannotBeReplaced() {
        for text in ["[]","invalid","{\"hooks\":[]}","{\"hooks\":{\"Stop\":{}}}","{\"hooks\":{\"Stop\":[{\"hooks\":[4]}]}}"] {
            XCTAssertThrowsError(try CodexHook.merge(Data(text.utf8),helper:URL(fileURLWithPath:"/tmp/VibeKeyHook")))
        }
    }
}

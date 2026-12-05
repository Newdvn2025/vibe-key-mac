import XCTest
@testable import VibeKeyCore

final class ButtonActionTests:XCTestCase {
    func testDefaultsPreservePageNavigationAndExistingLongActions() {
        XCTAssertEqual(ButtonAction.defaultAction(button:1,gesture:.short),.previousPage)
        XCTAssertEqual(ButtonAction.defaultAction(button:3,gesture:.short),.nextPage)
        XCTAssertEqual(ButtonAction.defaultAction(button:1,gesture:.long),.enter)
        XCTAssertEqual(ButtonAction.defaultAction(button:3,gesture:.long),.none)
    }
    func testOnlyNativeNavigationCanRunLocallyWithoutTheComputer() {
        XCTAssertEqual(ButtonAction.remoteMask(up:.previousPage,down:.nextPage),0)
        XCTAssertEqual(ButtonAction.remoteMask(up:.enter,down:.nextPage),1)
        XCTAssertEqual(ButtonAction.remoteMask(up:.previousPage,down:.none),2)
        XCTAssertEqual(ButtonAction.remoteMask(up:.nextPage,down:.previousPage),3)
    }
    func testStopIsDistinctFromEnterAndDoesNotInventAStoppedState() throws {
        XCTAssertEqual(try ButtonAction.stopAI.executionName(codex:.working),"stopAI")
        XCTAssertEqual(try ButtonAction.enter.executionName(codex:.working),"enter")
        for state in [AgentState.unknown,.idle,.waiting,.completed,.failed,.interrupted] {
            XCTAssertThrowsError(try ButtonAction.stopAI.executionName(codex:state))
        }
    }
    func testSmartSendStopsWorkingButDoesNotApproveAnAuthorizationOrGuessUnknownState() throws {
        XCTAssertEqual(try ButtonAction.sendOrStop.executionName(codex:.working),"stopAI")
        for state in [AgentState.idle,.completed,.failed,.interrupted] {
            XCTAssertEqual(try ButtonAction.sendOrStop.executionName(codex:state),"codexEnter")
        }
        XCTAssertThrowsError(try ButtonAction.sendOrStop.executionName(codex:.waiting))
        XCTAssertThrowsError(try ButtonAction.sendOrStop.executionName(codex:.unknown))
    }
}

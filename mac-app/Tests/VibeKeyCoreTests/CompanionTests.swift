import XCTest
@testable import VibeKeyCore
final class CompanionTests:XCTestCase {
    func testCharacterNeverPretendsDisconnectedAgentIsWorking() {
        XCTAssertEqual(CompanionMood.resolve(connected:false,recording:false,agent:.working),.sleeping)
        XCTAssertEqual(CompanionMood.resolve(connected:true,recording:true,agent:.working),.listening)
        XCTAssertEqual(CompanionMood.resolve(connected:true,recording:false,agent:.waiting),.waiting)
        XCTAssertEqual(CompanionMood.resolve(connected:true,recording:false,agent:.completed),.done)
        XCTAssertEqual(CompanionMood.resolve(connected:true,recording:false,agent:.interrupted),.concern)
    }
    func testSetupNeedsAllRealRequirementsAndUserConfirmation() {
        let all=SetupReadiness(connected:true,accessibility:true,audioPermission:true,routeAvailable:true,imeInstalled:true,imeEnabled:true,trialConfirmed:true)
        XCTAssertTrue(all.complete)
        var permission=all;permission.accessibility=false;XCTAssertFalse(permission.complete)
        var installedOnly=all;installedOnly.imeEnabled=false;XCTAssertFalse(installedOnly.voiceReady)
        var notConfirmed=all;notConfirmed.trialConfirmed=false;XCTAssertTrue(notConfirmed.voiceReady);XCTAssertFalse(notConfirmed.complete)
        var disconnected=all;disconnected.connected=false;XCTAssertFalse(disconnected.complete)
    }
    func testAbortedOrEmptyVoiceCannotPassTrial() {
        XCTAssertFalse(VoiceTrial.receivedCompleteVoice(voices:4,interrupted:1,seconds:20,baselineVoices:3,baselineInterrupted:0,baselineSeconds:10))
        XCTAssertFalse(VoiceTrial.receivedCompleteVoice(voices:4,interrupted:0,seconds:10,baselineVoices:3,baselineInterrupted:0,baselineSeconds:10))
        XCTAssertTrue(VoiceTrial.receivedCompleteVoice(voices:4,interrupted:0,seconds:12,baselineVoices:3,baselineInterrupted:0,baselineSeconds:10))
        XCTAssertNotEqual(VoiceTrial.signature(route:"route-one",key:"fn"),VoiceTrial.signature(route:"route-two",key:"fn"))
        XCTAssertNotEqual(VoiceTrial.signature(route:"route-one",key:"fn"),VoiceTrial.signature(route:"route-one",key:"rightCommand"))
        XCTAssertEqual(VoiceTrial.signature(route:nil,key:"fn"),"")
    }
}

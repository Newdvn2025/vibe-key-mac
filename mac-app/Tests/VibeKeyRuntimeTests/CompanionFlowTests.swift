import XCTest
import CoreBluetooth
@testable import VibeKey
final class CompanionFlowTests:XCTestCase {
    func testBluetoothPermissionFailureIsNotMisreportedAsPowerOff() {
        XCTAssertTrue(BleTransport.availabilityText(.unauthorized).contains("权限"))
        XCTAssertTrue(BleTransport.availabilityText(.poweredOff).contains("关闭"))
        XCTAssertTrue(BleTransport.availabilityText(.unsupported).contains("USB"))
        XCTAssertTrue(BleTransport.availabilityText(.resetting).contains("恢复"))
    }
    func testSkippingSetupCannotMarkIncompleteSetupFinishedOrPersistTrialText() {
        let name="vibekey-flow-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:name)!
        defer { defaults.removePersistentDomain(forName:name) }
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let c=Coordinator(transport:FakeTransport(),keyboard:FakeKeyboard(),bridge:FakeAudio(),stats:StatsStore(directory:directory),defaults:defaults,routes:{[]},devices:{[]})
        let model=OnboardingModel(c,defaults:defaults)
        model.go(.done);model.trialText="private trial phrase";model.finish()
        XCTAssertEqual(defaults.integer(forKey:"companionSetupVersion"),0)
        XCTAssertEqual(defaults.integer(forKey:"companionSetupStep"),SetupStep.device.rawValue)
        XCTAssertEqual(model.trialText,"")
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { ($0 as? String)=="private trial phrase" })
        c.shutdown()
    }
}

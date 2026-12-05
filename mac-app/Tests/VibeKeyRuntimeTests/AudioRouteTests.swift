import XCTest
@testable import VibeKey

final class AudioRouteTests: XCTestCase {
    func testAliasRoundTripsAndClears() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertNil(RouteAlias.name(for: "uid-1", defaults: defaults))
        RouteAlias.set("豆包回环", for: "uid-1", defaults: defaults)
        XCTAssertEqual(RouteAlias.name(for: "uid-1", defaults: defaults), "豆包回环")
        // 只填空格等于恢复原名，不能留下空字符串的别名。
        RouteAlias.set("   ", for: "uid-1", defaults: defaults)
        XCTAssertNil(RouteAlias.name(for: "uid-1", defaults: defaults))
        XCTAssertNil(RouteAlias.name(for: "uid-2", defaults: defaults))
    }

    func testTitleFallsBackToSystemName() {
        var route = AudioRoute(id: 1, name: "MiRemoteV 2ch", uid: "MiRemoteV2ch_UID")
        XCTAssertEqual(route.title, "MiRemoteV 2ch")
        route.alias = "豆包回环"
        XCTAssertEqual(route.title, "豆包回环")
        XCTAssertEqual(route.name, "MiRemoteV 2ch", "系统名必须保留，避免认错设备")
    }

    func testLegacyRouteMigratesToIndependentMicrophone() {
        XCTAssertEqual(MicrophoneDriver.migratedUID(nil),MicrophoneDriver.uid)
        XCTAssertEqual(MicrophoneDriver.migratedUID("MiRemoteV2ch_UID"),MicrophoneDriver.uid)
        XCTAssertEqual(MicrophoneDriver.migratedUID("BlackHole2ch_UID"),MicrophoneDriver.uid)
        XCTAssertEqual(MicrophoneDriver.migratedUID(MicrophoneDriver.uid),MicrophoneDriver.uid)
        XCTAssertEqual(MicrophoneDriver.migratedUID("test-route"),"test-route")
    }
    func testOnlyExplicitLoopbacksAreAccepted() {
        XCTAssertFalse(AudioBridge.isAcceptedLoopback(name: "MiRemoteV 2ch", uid: "MiRemoteV2ch_UID"))
        XCTAssertFalse(AudioBridge.isAcceptedLoopback(name: "BlackHole 2ch", uid: "BlackHole2ch_UID"))
        XCTAssertTrue(AudioBridge.isAcceptedLoopback(name:MicrophoneDriver.name,uid:MicrophoneDriver.uid))
        XCTAssertFalse(AudioBridge.isAcceptedLoopback(name:MicrophoneDriver.name,uid:"MiRemoteV2ch_UID"))
        // 内置扬声器/麦克风绝不能出现：把麦克风送到扬声器会啸叫并外放隐私。
        XCTAssertFalse(AudioBridge.isAcceptedLoopback(name: "MacBook Air扬声器", uid: "BuiltInSpeakerDevice"))
        XCTAssertFalse(AudioBridge.isAcceptedLoopback(name: "MacBook Air麦克风", uid: "BuiltInMicrophoneDevice"))
    }
}

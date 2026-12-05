import XCTest
import VibeKeyCore
@testable import VibeKey
final class FakeTransport: PacketTransport {
    var onPacket: ((Packet) -> Void)?; var onFailure: ((String) -> Void)?
    static var addresses: [String] { [] }; var packets = [Packet]()
    func connect(_ address: String) {}; func disconnect() {}; func send(_ p: Packet) { packets.append(p) }
}
final class FakeKeyboard: KeyboardControlling {
    var permitted = true; var down = false; var actions = [String]()
    func beginVoice(mode: String) throws { guard permitted else { throw BridgeError.message("denied") }; down = true }
    func endVoice() { down = false }; func action(_ name: String) throws { actions.append(name) }; func requestPermission() {}
}
final class FakeAudio: AudioBridging {
    var onFailure: ((String) -> Void)?; var received = 0; var drainCompletion: (() -> Void)?
    func prepare(uid: String) throws {}; func enqueue(_ pcm: Data) throws { received += pcm.count }
    func drain(_ completion: @escaping () -> Void) { drainCompletion = completion }; func stop() { drainCompletion = nil }
}
final class SessionTests: XCTestCase {
    var directory: URL!; var defaults: UserDefaults!; var transport: FakeTransport!; var keys: FakeKeyboard!; var audio: FakeAudio!; var c: Coordinator!
    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defaults = UserDefaults(suiteName: UUID().uuidString)!; defaults.set("test-route", forKey: "audioRoute")
        transport = FakeTransport(); keys = FakeKeyboard(); audio = FakeAudio()
        c = Coordinator(transport: transport, keyboard: keys, bridge: audio, stats: StatsStore(directory: directory), defaults: defaults, routes: { [AudioRoute(id: 1, name: "Test", uid: "test-route")] })
    }
    override func tearDown() { c.shutdown(); try? FileManager.default.removeItem(at: directory) }
    func hello() { c.connect("test-port"); c.handle(Packet(PacketType.hello, session: 99, payload: Data([1, 80, 1]) + Data("VibeKey/2".utf8))) }
    func start(_ id: UInt32 = 5) { c.handle(Packet(PacketType.button, session: id, payload: Data([2,1]))) }
    func testContinuousAudioSurvivesCancelledOlderTimeoutThenActualSilenceTimesOut() {
        hello();start()
        let sustained=expectation(description:"audio beyond original timeout")
        for i in 0..<12 {
            DispatchQueue.main.asyncAfter(deadline:.now()+Double(i)*0.25) { [self] in
                c.handle(Packet(PacketType.audio,session:5,sequence:UInt32(i),payload:Data([0,0])))
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+3.0) { [self] in
            XCTAssertEqual(c.phase,.streaming)
            XCTAssertTrue(keys.down)
            XCTAssertEqual(c.stats.today.interrupted,0)
            sustained.fulfill()
        }
        wait(for:[sustained],timeout:4)
        let silent=expectation(description:"real silence triggers watchdog")
        DispatchQueue.main.asyncAfter(deadline:.now()+2.2) { [self] in
            XCTAssertEqual(c.phase,.idle)
            XCTAssertFalse(keys.down)
            XCTAssertEqual(c.stats.today.interrupted,1)
            XCTAssertTrue(c.lastError?.contains("录音数据超时") == true)
            silent.fulfill()
        }
        wait(for:[silent],timeout:3)
    }
    func testXiaomiBindingsAreIndependentFromPassportAndPersist() {
        c.setButtonAction(button:1,gesture:.short,action:.enter)
        c.setXiaomiAction(.up,gesture:.short,action:.paste)
        c.setXiaomiAction(.up,gesture:.long,action:.stopAI)
        XCTAssertEqual(c.buttonAction(button:1,gesture:.short),.enter)
        XCTAssertEqual(c.xiaomiAction(.up,gesture:.short),.paste)
        XCTAssertEqual(c.xiaomiAction(.up,gesture:.long),.stopAI)
        XCTAssertEqual(c.xiaomiAction(.down,gesture:.short),.arrowDown)
        c.selectInputDevice(.xiaomi,connect:false)
        XCTAssertEqual(c.selectedInputDevice,.xiaomi)
        c.selectInputDevice(.passport,connect:false)
        XCTAssertEqual(c.xiaomiAction(.up,gesture:.short),.paste)
    }
    func testRecordingPreventsDeviceSwitchAndBindingChanges() {
        hello();start()
        c.selectInputDevice(.xiaomi,connect:false)
        c.setXiaomiAction(.ok,gesture:.short,action:.paste)
        XCTAssertEqual(c.selectedInputDevice,.passport)
        XCTAssertEqual(c.xiaomiAction(.ok,gesture:.short),.enter)
        XCTAssertTrue(keys.down)
    }
    func testHandshakeBeforeKeysAndPermissionFailure() {
        start(); XCTAssertFalse(keys.down); XCTAssertEqual(c.phase,.idle)
        hello(); XCTAssertTrue(c.isDeviceConnected); keys.permitted = false
        start(); XCTAssertFalse(keys.down); XCTAssertFalse(transport.packets.contains { $0.type == PacketType.voiceReady })
    }
    func testEndWaitsForTailAndRejectsNextSessionWithoutLosingFirst() {
        hello(); start(); XCTAssertTrue(keys.down)
        c.handle(Packet(PacketType.audio, session: 5, payload: Data([0,0])))
        c.handle(Packet(PacketType.voiceEnd, session: 5, sequence: 1))
        XCTAssertEqual(c.phase,.draining); XCTAssertTrue(keys.down)
        start(6); XCTAssertEqual(c.phase,.draining); XCTAssertTrue(keys.down)
        audio.drainCompletion?()
        let e = expectation(description:"tail guard")
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { e.fulfill() }; wait(for:[e],timeout:1)
        XCTAssertFalse(keys.down); XCTAssertEqual(c.phase,.idle); XCTAssertEqual(c.stats.today.interrupted,0)
    }
    func testPacketLossReleasesKeyAndMarksInterrupted() {
        hello(); start(); c.handle(Packet(PacketType.audio, session:5, sequence:2, payload:Data([0,0])))
        XCTAssertEqual(c.phase,.idle); XCTAssertFalse(keys.down); XCTAssertEqual(c.stats.today.interrupted,1)
    }
    func testStatePacketCarriesTheWorkingSource() throws {
        let dir = directory!.appendingPathComponent("hooks")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("events.jsonl")
        let workbuddy = "{\"event\":\"UserPromptSubmit\",\"session\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"kind\":\"workbuddy\",\"timestamp\":\(Date().timeIntervalSince1970)}"
        let codex = "{\"event\":\"Stop\",\"session\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\"kind\":\"codex\",\"timestamp\":\(Date().timeIntervalSince1970)}"
        try (workbuddy + "\n" + codex + "\n").write(to: file, atomically: true, encoding: .utf8)
        setenv("VIBEKEY_EVENTS", file.path, 1)
        let other = Coordinator(transport: transport, keyboard: keys, bridge: audio, stats: StatsStore(directory: directory), defaults: defaults,
                                routes: { [AudioRoute(id: 1, name: "Test", uid: "test-route")] }, devices: { [] })
        defer { other.shutdown(); unsetenv("VIBEKEY_EVENTS") }
        other.start()
        XCTAssertEqual(other.agentState(of: .workbuddy), .working)
        XCTAssertEqual(other.activeAgent.kind, .workbuddy)
        other.connect("test-port")
        other.handle(Packet(PacketType.hello, session: 99, payload: Data([1, 80, 1]) + Data("VibeKey/2".utf8)))
        let state = transport.packets.last { $0.type == PacketType.state }
        XCTAssertEqual(state?.payload.count, 3)
        XCTAssertEqual(state?.payload[0], AgentState.working.rawValue)
        XCTAssertEqual(state?.payload[2], AgentKind.workbuddy.code)
    }
    func testStaleSessionEndCannotTerminateCurrentOne() {
        hello(); start(); c.handle(Packet(PacketType.voiceEnd, session:4))
        XCTAssertTrue(keys.down); XCTAssertEqual(c.phase,.holding)
        c.handle(Packet(PacketType.voiceAbort,session:5)); XCTAssertFalse(keys.down)
    }
    func testDeviceAbortExplainsQueueOverflowAndReleasesVoiceKey() {
        hello(); start()
        c.handle(Packet(PacketType.voiceAbort,session:5,payload:Data([2])))
        XCTAssertFalse(keys.down)
        XCTAssertEqual(c.phase,.idle)
        XCTAssertEqual(c.lastError,"蓝牙下行队列溢出，录音已中断")
    }
    func testUnknownDeviceAbortRemainsCompatible() {
        hello(); start()
        c.handle(Packet(PacketType.voiceAbort,session:5,payload:Data([255])))
        XCTAssertFalse(keys.down)
        XCTAssertEqual(c.lastError,"设备中止了本次录音")
    }
    func testDefaultSendAndCustomLongPressActionDoNotInterruptVoice() {
        hello()
        c.handle(Packet(PacketType.button, payload: Data([1,1])))
        XCTAssertEqual(keys.actions, ["enter"])
        defaults.set("escape", forKey: "buttonDown")
        c.handle(Packet(PacketType.button, payload: Data([3,1])))
        XCTAssertEqual(keys.actions, ["enter", "escape"])
        start()
        c.handle(Packet(PacketType.button, payload: Data([1,1])))
        XCTAssertEqual(keys.actions.count, 2)
        XCTAssertTrue(keys.down)
        XCTAssertEqual(c.phase, .holding)
    }
    func testOldGestureFirmwareCannotTriggerNewDefaultSend() {
        c.connect("test-port")
        c.handle(Packet(PacketType.hello, session: 99, payload: Data([1,80,1]) + Data("VibeKey/1".utf8)))
        c.handle(Packet(PacketType.button, payload: Data([1,1])))
        XCTAssertTrue(c.isDeviceConnected)
        XCTAssertTrue(c.legacyFirmware)
        XCTAssertTrue(keys.actions.isEmpty)
    }
    func testAutomaticDiscoveryDoesNotGuessOrOverrideManualDisconnect() {
        var candidates = ["a", "b"]
        let local = Coordinator(transport: transport, keyboard: keys, bridge: audio, stats: StatsStore(directory: directory), defaults: defaults, routes: { [] }, devices: { candidates })
        local.attemptAutomaticConnection()
        XCTAssertNil(local.connectedAddress)
        candidates = ["one-matching-device"]
        local.attemptAutomaticConnection(now: Date().addingTimeInterval(3))
        XCTAssertEqual(local.connectedAddress, "one-matching-device")
        local.disconnectDevice()
        local.attemptAutomaticConnection(now: Date().addingTimeInterval(60))
        XCTAssertNil(local.connectedAddress)
        local.shutdown()
    }
    func testInvalidIdentityNeverConnects() {
        c.handle(Packet(PacketType.hello, session:99, payload:Data([1,80])))
        XCTAssertFalse(c.isDeviceConnected)
    }
}

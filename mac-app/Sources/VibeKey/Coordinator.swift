import AppKit
import AVFoundation
import Foundation
import VibeKeyCore

protocol KeyboardControlling: AnyObject {
    var permitted: Bool { get }
    func beginVoice(mode: String) throws
    func endVoice()
    func action(_ name: String) throws
    func requestPermission()
}
extension Keyboard: KeyboardControlling {}
protocol AudioBridging: AnyObject {
    var onFailure: ((String) -> Void)? { get set }
    func prepare(uid: String) throws
    func enqueue(_ pcm: Data) throws
    func drain(_ completion: @escaping () -> Void)
    func stop()
}
extension AudioBridge: AudioBridging {}

enum LinkKind: String { case usb, ble, xiaomi }

final class Coordinator: NSObject {
    enum VoicePhase: Equatable { case idle, holding, streaming, draining }
    private(set) var phase: VoicePhase = .idle
    private var order = VoiceOrder()
    private(set) var audioLevel: Double = 0
    var companionMood: CompanionMood { CompanionMood.resolve(connected:isDeviceConnected || activeAgent.state != .unknown, recording:phase != .idle, agent:activeAgent.state) }
    private var adpcm = ADPCM.State()
    let keyboard: KeyboardControlling
    let bridge: AudioBridging
    let transport: PacketTransport
    let codexSetup = CodexSetup()
    let workbuddySetup = WorkBuddySetup()
    let stats: StatsStore
    private let routeProvider: () -> [AudioRoute]
    private var reducer = AgentReducer()
    private var monitor = HookMonitor()
    private var watchdog: DispatchWorkItem?
    private var ticker: Timer?
    private var lastDeviceSeen: Date?
    private var bootID: UInt32?
    private var verified = false
    private(set) var legacyFirmware = false
    private(set) var supportsKeyConfiguration = false
    private(set) var keyConfigurationApplied = false
    private(set) var lastActionMessage: String?
    private var automaticConnectionPaused = false
    private var nextAutomaticConnection = Date.distantPast
    private var reconnectDelay: TimeInterval = 2
    private let deviceCandidates: () -> [String]
    private var deviceAudioReady = false
    private var audioPathPrepared = false
    private var connectDeadline: Date?
    private var generation = UUID()
    private(set) var linkKind: LinkKind = .usb
    var ble: BleTransport { BleTransport.shared }
    private var bleUsed = false
    private var xiaomiStorage:XiaomiTransport?
    private var xiaomi:XiaomiTransport {
        if let value=xiaomiStorage { return value };let value=XiaomiTransport();xiaomiStorage=value;return value
    }
    private(set) var linkDiag: LinkDiag?
    private(set) var bleThroughputKbps: Double = 0
    private var bleAttempts = 0
    private let bleMaxAttempts = 6
    private var drainingID: UUID?
    private(set) var lastError: String?
    private(set) var battery: Int?
    private(set) var connectedAddress: String?
    private let defaults: UserDefaults
    var onUIChange: (() -> Void)?
    var codexState: AgentState { reducer.state(of: .codex) }
    func agentState(of kind: AgentKind) -> AgentState { reducer.state(of: kind) }
    /// 当前应当在屏幕与设备上展示的那个来源。
    var activeAgent: (kind: AgentKind, state: AgentState) { reducer.active() }
    var isDeviceConnected: Bool { verified && connectedAddress != nil }
    var receivedHook: Bool { monitor.hasReceivedEvent }
    var connectionTitle: String { connectedAddress == nil ? "设备未连接" : verified ? "设备已连接" : "正在验证设备…" }
    var voiceTitle: String {
        switch phase { case .idle: return "按住设备录音键说话"; case .holding: return "录音链路已就绪"; case .streaming: return "正在接收录音"; case .draining: return "正在送出尾音" }
    }
    init(transport: PacketTransport = SerialTransport(), keyboard: KeyboardControlling = Keyboard(),
         bridge: AudioBridging = AudioBridge(), stats: StatsStore = StatsStore(),
         defaults: UserDefaults = .standard, routes: @escaping () -> [AudioRoute] = AudioBridge.routes,
         devices: @escaping () -> [String] = DeviceDiscovery.candidates) {
        self.transport = transport; self.keyboard = keyboard; self.bridge = bridge
        self.stats = stats; self.defaults = defaults; self.routeProvider = routes; self.deviceCandidates = devices
        super.init()
    }
    @objc private func systemWillSleep() { disconnectDevice(silent: true); bridge.stop(); audioPathPrepared = false }
    @objc private func systemDidWake() { prepareConfiguredAudio(); ui() }
    private func prepareConfiguredAudio() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              phase == .idle, let uid = audioRouteUID,
              routeProvider().contains(where: { $0.uid == uid }) else { audioPathPrepared = false; return }
        do { try bridge.prepare(uid: uid); audioPathPrepared = true }
        catch { audioPathPrepared = false; lastError = error.localizedDescription }
    }
    func start() {
        bridge.onFailure = { [weak self] reason in DispatchQueue.main.async { self?.interrupt(reason) } }
        monitor.onEvent = { [weak self] event in self?.applyHook(event) }
        prepareConfiguredAudio()
        monitor.start()
        codexSetup.refresh()
        workbuddySetup.refresh()
        // 上次走蓝牙就先试着免扫描回连，否则维持 USB 自动连接。
        if selectedInputDevice == .xiaomi { connectXiaomi(automatic:true) } else if preferredLink == .ble { attemptBLEAutomaticConnection() } else { attemptAutomaticConnection() }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }
    func connect(_ address: String) {
        if selectedInputDevice != .passport { selectInputDevice(.passport,connect:false) }
        automaticConnectionPaused = false
        disconnectDevice(silent: true)
        lastError = nil; connectedAddress = address; connectDeadline = Date().addingTimeInterval(5)
        linkKind = .usb
        preferredLink = .usb
        attachHandlers(includeBLE: false)
        transport.connect(address); ui()
    }
    /// 蓝牙连接：identifier 是扫描到的外设 UUID 字符串，链路随后切到 BLE。
    /// `automatic` 为真的调用来自重连逻辑，不重置重试预算，也不改用户偏好。
    func connectBLE(_ identifier: String, automatic: Bool = false) {
        if selectedInputDevice != .passport { selectInputDevice(.passport,connect:false) }
        if !automatic { automaticConnectionPaused = false; bleAttempts = 0; bleRemembered = identifier; preferredLink = .ble }
        disconnectDevice(silent: true)
        lastError = nil; connectedAddress = identifier; connectDeadline = Date().addingTimeInterval(10)
        linkKind = .ble
        bleUsed = true
        attachHandlers(includeBLE: true)
        ble.connect(identifier); ui()
    }
    func startBleScan() { bleUsed = true; ble.startScan() }
    func stopBleScan() { guard bleUsed else { return }; ble.stopScan() }
    var bleDevices: [BleTransport.Device] { ble.devices }
    var bleStatus: String { ble.status }
    var bleScanInProgress: Bool { ble.isScanning }
    var linkTitle: String { linkKind == .xiaomi ? "小米蓝牙" : linkKind == .ble ? "蓝牙" : "USB" }
    /// 上次连过的蓝牙外设；应用冷启动后可以免扫描回连。
    var bleRemembered: String? {
        get { defaults.string(forKey: "bleLastIdentifier") }
        set { if let newValue { defaults.set(newValue, forKey: "bleLastIdentifier") } else { defaults.removeObject(forKey: "bleLastIdentifier") } }
    }
    /// 蓝牙意外断线后是否自动重连（默认开；手动断开不会触发）。
    var bleAutoReconnect: Bool {
        get { defaults.object(forKey: "bleAutoReconnect") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "bleAutoReconnect"); bleAttempts = 0; nextAutomaticConnection = .distantPast; ui() }
    }
    func forgetBLEDevice() { bleRemembered = nil; preferredLink = .usb; bleAttempts = bleMaxAttempts; ui() }
    /// 蓝牙链路的一行体检结果：信号、实测吞吐、设备侧丢包。
    var bleLinkSummary: String? {
        guard linkKind == .ble, isDeviceConnected else { return nil }
        var parts: [String] = []
        if let rssi = ble.rssi { parts.append("信号 \(rssi) dBm") }
        if bleThroughputKbps > 0 { parts.append("实测 \(Int(bleThroughputKbps.rounded())) kbps") }
        if let diag = linkDiag { parts.append("设备丢包 \(diag.dropped)") }
        if let limit = ble.writeLimit { parts.append("ATT \(limit + 3) 字节") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// 只断当前链路；切换链路时不能顺手把另一条也断掉。
    private func disconnectActiveLink() {
        if linkKind == .xiaomi { xiaomi.disconnect() } else if linkKind == .ble { ble.disconnect() } else { transport.disconnect() }
    }
    /// 蓝牙意外断线后的退避重连；手动断开会 `automaticConnectionPaused`，不再打扰。
    private func attemptBLEAutomaticConnection(now: Date = Date()) {
        guard selectedInputDevice == .passport, bleAutoReconnect, !automaticConnectionPaused, preferredLink == .ble,
              connectedAddress == nil, bleAttempts < bleMaxAttempts, now >= nextAutomaticConnection,
              let id = bleRemembered else { return }
        bleAttempts += 1
        connectBLE(id, automatic: true)
    }
    private func attachHandlers(includeBLE: Bool) {
        let token = generation
        let deliver: (Packet) -> Void = { [weak self] packet in DispatchQueue.main.async {
            guard let self, token == self.generation else { return }; self.handle(packet)
        } }
        let fail: (String) -> Void = { [weak self] reason in DispatchQueue.main.async {
            guard let self, token == self.generation else { return }
            let wasBLE = self.linkKind == .ble
            self.interrupt(reason); self.clearConnection()
            if wasBLE {
                self.preferredLink = .ble
                if self.scheduleBLERetry() { self.lastError = "蓝牙连接断开，正在自动重连…" }
            }
            self.ui()
        } }
        transport.onPacket = deliver; transport.onFailure = fail
        if includeBLE { ble.onPacket = deliver; ble.onFailure = fail }
        if linkKind == .xiaomi { xiaomi.onPacket=deliver;xiaomi.onFailure=fail }
    }
    /// 蓝牙意外断线：退避重试，直到用尽预算（用户手动断开不会走到这里）。
    private func scheduleBLERetry() -> Bool {
        guard bleAutoReconnect, !automaticConnectionPaused, bleRemembered != nil, bleAttempts < bleMaxAttempts else { return false }
        let delay = min(10, Double(max(1, bleAttempts)) * 2)
        nextAutomaticConnection = Date().addingTimeInterval(delay)
        return true
    }
    func disconnectDevice(silent: Bool = false) {
        if !silent { automaticConnectionPaused = true }
        if phase != .idle { interrupt("设备已断开") }
        disconnectActiveLink()
        clearConnection()
        if !silent { lastError = nil }; ui()
    }
    private func clearConnection() {
        generation = UUID(); connectedAddress = nil; verified = false; legacyFirmware = false; supportsKeyConfiguration=false;keyConfigurationApplied=false;bootID = nil
        linkKind = .usb
        linkDiag = nil; bleThroughputKbps = 0
        nextAutomaticConnection = Date().addingTimeInterval(reconnectDelay)
        reconnectDelay = min(30, reconnectDelay * 2)
        connectDeadline = nil; lastDeviceSeen = nil; deviceAudioReady = false
    }
    func shutdown() {
        ticker?.invalidate(); ticker = nil; monitor.stop(); stopBleScan()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if phase != .idle { interrupt("应用退出，本段中断") }
        keyboard.endVoice(); bridge.stop(); transport.disconnect()
        if bleUsed { ble.disconnect() }
        xiaomiStorage?.disconnect()
        stats.flush()
    }
    func handle(_ packet: Packet) {
        if packet.type == PacketType.hello {
            guard connectedAddress != nil else { return }
            guard [12,13].contains(packet.payload.count), packet.payload[0] == 1,
                  [Data("VibeKey/1".utf8), Data("VibeKey/2".utf8)].contains(Data(packet.payload[3..<12])), packet.session != 0 else {
                lastError = "设备不是匹配的 Vibe Key 固件（需要配套新版按键固件）"; ui(); return
            }
            if let previous = bootID, previous != packet.session { interrupt("设备已重启，本段中断") }
            legacyFirmware = Data(packet.payload[3..<12]) == Data("VibeKey/1".utf8)
            supportsKeyConfiguration = !legacyFirmware && packet.payload.count==13 && packet.payload[12]&1==1
            if bootID != packet.session || !supportsKeyConfiguration { keyConfigurationApplied=false }
            reconnectDelay = 2
            bootID = packet.session; verified = true; connectDeadline = nil; lastDeviceSeen = Date()
            if linkKind != .xiaomi { preferredLink = linkKind }
            if linkKind == .ble, let address = connectedAddress { bleRemembered = address; bleAttempts = 0 }
            battery = packet.payload[1] <= 100 ? Int(packet.payload[1]) : nil
            deviceAudioReady = packet.payload[2] == 1
            emit(Packet(PacketType.helloAck, session: packet.session, payload: Data([1])))
            pushState(); pushStats(); ui(); return
        }
        guard verified else { return }
        lastDeviceSeen = Date()
        switch packet.type {
        case PacketType.keyConfigAck:
            guard supportsKeyConfiguration,packet.session==bootID,packet.payload.count==1 else { return }
            keyConfigurationApplied=packet.payload[0]==shortRemoteMask;ui()
        case PacketType.keyGesture:
            guard supportsKeyConfiguration,packet.session==bootID,packet.payload.count==3,
                  [UInt8(1),3].contains(packet.payload[0]),let gesture=KeyGesture(rawValue:packet.payload[1]),packet.payload[2]<=1,
                  gesture != .long || packet.payload[2]==1 else { return }
            stats.press()
            guard phase == .idle else { return }
            if gesture == .short && (packet.payload[2]==0 || !keyConfigurationApplied) { return }
            executeButtonAction(button:packet.payload[0],gesture:gesture)
        case PacketType.button:
            guard let (button, down) = PacketCodec.button(packet.payload) else { return }
            if down { stats.press() }
            if button == 2 {
                if down { beginVoice(packet.session) }
                // Release is informational. VOICE_END is authoritative after ordered PCM.
            } else if down && phase == .idle && !legacyFirmware && !supportsKeyConfiguration {
                executeButtonAction(button:button,gesture:.long)
            }
        case PacketType.audio, PacketType.audioADPCM:
            guard packet.session == order.session else { return }
            guard phase == .holding || phase == .streaming else { interrupt("排空期间收到额外音频"); return }
            let compressed = packet.type == PacketType.audioADPCM
            guard order.audio(packet, adpcm: compressed) else { interrupt("音频包不完整或顺序错误，本段中断"); return }
            do {
                // BLE 链路送的是 4-bit ADPCM：先解回 PCM16 再送进回环设备。
                let pcm = compressed ? ADPCM.decodePCM([UInt8](packet.payload), &adpcm) : packet.payload
                var sum: Double = 0
                let samples=[UInt8](pcm)
                for i in stride(from:0,to:samples.count-1,by:2) { let v=Int16(bitPattern:UInt16(samples[i]) | UInt16(samples[i+1]) << 8);sum += abs(Double(v)) }
                audioLevel = min(1, sum / Double(max(1, samples.count/2)) / 5000)
                try bridge.enqueue(pcm); phase = .streaming; armWatchdog()
                let now=Date.timeIntervalSinceReferenceDate
                if now-lastAudioUIUpdate < 0.1 { return }
                lastAudioUIUpdate=now
            } catch { interrupt(error.localizedDescription) }
        case PacketType.voiceEnd:
            guard packet.session == order.session else { return }
            guard (phase == .holding || phase == .streaming), order.validEnd(packet) else { interrupt("语音结束包与录音不匹配"); return }
            finishVoice()
        case PacketType.voiceAbort:
            if packet.session == order.session {
                let reasons: [UInt8: String] = [
                    1: "设备按键队列溢出，录音已中断", 2: "蓝牙下行队列溢出，录音已中断",
                    3: "设备心跳或数据校验异常，录音已中断", 4: "电脑拒绝了本次录音",
                    5: "蓝牙连接断开，录音已中断", 6: "设备麦克风读取失败",
                    7: "电脑语音准备超时", 8: "设备音频发送超时，录音已中断"
                ]
                interrupt(packet.payload.first.flatMap { reasons[$0] } ?? "设备中止了本次录音")
            }
        case PacketType.diag:
            linkDiag = PacketCodec.diag(packet.payload)
        default: break
        }
        ui()
    }
    private func beginVoice(_ session: UInt32) {
        guard session != 0, phase == .idle else { sendError("上一段尾音尚未送完，请稍后再说", session: session); return }
        guard deviceAudioReady else { sendError("设备麦克风未就绪", session: session); return }
        do {
            let routes = routeProvider()
            guard let selected = routes.first(where: { $0.uid == audioRouteUID }) else { throw BridgeError.message("请先安装并选择 Vibe Key 麦克风") }
            try bridge.prepare(uid: selected.uid)
            audioPathPrepared = true
            try keyboard.beginVoice(mode: voiceKeyMode)
            guard order.start(session) else { throw BridgeError.message("录音会话无法开始") }
            adpcm.reset()
            phase = .holding; lastError = nil
            emit(Packet(PacketType.voiceReady, session: session))
            armWatchdog()
        } catch {
            keyboard.endVoice(); bridge.stop(); audioPathPrepared = false; order.clear(); phase = .idle
            lastError = error.localizedDescription; sendError(error.localizedDescription, session: session)
        }
    }
    private func finishVoice() {
        watchdog?.cancel(); watchdog = nil; audioLevel = 0; phase = .draining
        let seconds = Double(order.samples) / 16000
        let id = UUID(); drainingID = id
        bridge.drain { [weak self] in
            guard let self, self.phase == .draining, self.drainingID == id else { return }
            // The loopback itself can retain a small final buffer after the player reports playback.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                guard self.phase == .draining, self.drainingID == id else { return }
                self.keyboard.endVoice()
                if seconds > 0 { self.stats.voice(seconds: seconds, forced: false) }
                self.order.clear(); self.drainingID = nil; self.phase = .idle
                self.pushStats(); self.pushState(); self.ui()
            }
        }
    }
    private func interrupt(_ reason: String) {
        watchdog?.cancel(); watchdog = nil; drainingID = nil
        if phase != .idle {
            let session = order.session ?? 0
            keyboard.endVoice(); bridge.stop(); audioPathPrepared = false
            stats.voice(seconds: Double(order.samples) / 16000, forced: true)
            order.clear(); phase = .idle; sendError(reason, session: session); pushStats()
        }
        lastError = reason; ui()
    }
    private func sendError(_ text: String, session: UInt32 = 0) {
        lastError = text
        // Keep the device error vocabulary bounded by its embedded font coverage.
        emit(Packet(PacketType.error, session: session, payload: Data("See Mac app".utf8)))
    }
    private var lastAudioUIUpdate:TimeInterval = 0
    private var audioWatchdogGeneration = UUID()
    private func armWatchdog() {
        watchdog?.cancel()
        let token = order.session
        let watchdogGeneration = UUID();audioWatchdogGeneration=watchdogGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.audioWatchdogGeneration == watchdogGeneration, self.order.session == token, self.phase == .holding || self.phase == .streaming else { return }
            self.interrupt("录音数据超时，本段已中断")
        }
        watchdog = work; DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }
    private func tick() {
        if linkKind == .xiaomi { xiaomi.heartbeat() }
        if let deadline = connectDeadline, Date() > deadline {
            let wasBLE=linkKind == .ble
            disconnectDevice(silent: true); lastError = selectedInputDevice == .xiaomi ? "小米遥控器连接超时，请确认已配对并按键唤醒" : "握手超时，请确认已刷入 Vibe Key 固件"
            if wasBLE { preferredLink = .ble;_ = scheduleBLERetry() }
        } else if verified, let seen = lastDeviceSeen, Date().timeIntervalSince(seen) > 4 {
            let wasBLE = linkKind == .ble
            interrupt("设备心跳超时"); disconnectActiveLink(); clearConnection()
            if wasBLE { preferredLink = .ble; _ = scheduleBLERetry() }
        }
        if isDeviceConnected && linkKind == .ble {
            let traffic = ble.pollTraffic()
            bleThroughputKbps = Double(traffic.bytes) * 8 / 1000
            ble.refreshRSSI()
        }
        if selectedInputDevice == .xiaomi {
            if connectedAddress == nil && !automaticConnectionPaused && Date()>=nextAutomaticConnection { connectXiaomi(automatic:true) }
        } else if preferredLink == .ble { attemptBLEAutomaticConnection() } else { attemptAutomaticConnection() }
        if !audioPathPrepared && phase == .idle { prepareConfiguredAudio() }
        if verified { pushState(); pushStats() }
        ui()
    }
    var autoConnectEnabled: Bool {
        get { defaults.object(forKey: "autoConnectDevice") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoConnectDevice"); automaticConnectionPaused = false; nextAutomaticConnection = .distantPast; attemptAutomaticConnection(); ui() }
    }
    /// 上次成功使用的链路：开机后优先沿这条路回连，省一次选择。
    var preferredLink: LinkKind {
        get { defaults.string(forKey: "preferredLink") == "ble" ? .ble : .usb }
        set { defaults.set(newValue == .ble ? "ble" : "usb", forKey: "preferredLink") }
    }
    func attemptAutomaticConnection(now: Date = Date()) {
        guard selectedInputDevice == .passport, autoConnectEnabled, !automaticConnectionPaused, connectedAddress == nil,
              linkKind == .usb, preferredLink == .usb, now >= nextAutomaticConnection else { return }
        let candidates = deviceCandidates()
        guard candidates.count == 1 else { nextAutomaticConnection = now.addingTimeInterval(2); return }
        connect(candidates[0])
    }
    private func applyHook(_ event: AgentEvent) {
        // 只有 Codex 的事件能证明 Codex 接入成功；WorkBuddy 事件走另一路统计。
        if event.kind == .codex { codexSetup.observe(event) } else { workbuddySetup.observe(event) }
        if let id = reducer.apply(event) { stats.turn(id, at: event.timestamp) }
        pushState(); pushStats(); ui()
    }
    private func pushState() {
        guard verified else { return }
        let configured = audioPathPrepared && keyboard.permitted && routeProvider().contains(where: { $0.uid == audioRouteUID })
        let active = reducer.active()
        emit(Packet(PacketType.state, payload: Data([active.state.rawValue, configured ? 1 : 0, active.kind.code])))
        if supportsKeyConfiguration && !keyConfigurationApplied { pushKeyConfiguration() }
    }
    private func pushStats() { if verified { emit(Packet(PacketType.stats, payload: PacketCodec.statsPayload(stats.today))) } }
    var voiceKeyMode: String {
        get { defaults.string(forKey: "voiceKey") ?? "fn" }
        set { guard phase == .idle else { return }; defaults.set(newValue, forKey: "voiceKey"); ui() }
    }
    var microphonePermitted: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    func requestMicrophonePermission() {
        let status=AVCaptureDevice.authorizationStatus(for:.audio)
        if status == .denied || status == .restricted {
            if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            DispatchQueue.main.async { self?.prepareConfiguredAudio(); self?.pushState(); self?.ui() }
        }
    }
    var audioRouteUID: String? {
        get { MicrophoneDriver.migratedUID(defaults.string(forKey: "audioRoute")) }
        set {
            guard phase == .idle else { lastError = "请在录音结束后切换音频设备"; ui(); return }
            defaults.set(newValue, forKey: "audioRoute"); bridge.stop(); audioPathPrepared = false
            prepareConfiguredAudio(); pushState(); ui()
        }
    }
    func buttonAction(button: UInt8, gesture: KeyGesture) -> ButtonAction {
        let key=(button==1 ? "buttonUp" : "buttonDown")+(gesture == .short ? "Short" : "")
        return defaults.string(forKey:key).flatMap(ButtonAction.init(rawValue:)) ?? .defaultAction(button:button,gesture:gesture)
    }
    var shortRemoteMask: UInt8 { ButtonAction.remoteMask(up:buttonAction(button:1,gesture:.short),down:buttonAction(button:3,gesture:.short)) }
    func setButtonAction(button: UInt8, gesture: KeyGesture, action: ButtonAction) {
        guard phase == .idle,[UInt8(1),3].contains(button) else { return }
        let key=(button==1 ? "buttonUp" : "buttonDown")+(gesture == .short ? "Short" : "")
        defaults.set(action.rawValue,forKey:key)
        if gesture == .short { keyConfigurationApplied=false;pushKeyConfiguration() }
        ui()
    }
    private func pushKeyConfiguration() {
        guard verified,supportsKeyConfiguration,let bootID else { return }
        emit(Packet(PacketType.keyConfig,session:bootID,payload:Data([shortRemoteMask])))
    }
    private func executeButtonAction(button: UInt8, gesture: KeyGesture) {
        performAction(buttonAction(button:button,gesture:gesture).rawValue)
    }
    func performAction(_ name: String) {
        guard phase == .idle else { return }
        do {
            guard let action=ButtonAction(rawValue:name) else { throw BridgeError.message("未识别的按键动作") }
            let execution=try action.executionName(codex:codexState)
            if execution=="previousPage" || execution=="nextPage" {
                guard supportsKeyConfiguration,let bootID,isDeviceConnected else { throw BridgeError.message("翻页动作需要设备0.6.0或更新固件") }
                emit(Packet(PacketType.page,session:bootID,payload:Data([execution=="nextPage" ? 1 : 0])))
            } else { try keyboard.action(execution) }
            lastError=nil
            lastActionMessage=execution=="stopAI" ? "已发送停止指令，等待 Codex 更新状态" : "已执行：\(action.title)"
        } catch { lastError=error.localizedDescription;lastActionMessage=error.localizedDescription }
        ui()
    }
    var selectedInputDevice: InputDeviceKind { InputDeviceKind(rawValue:defaults.string(forKey:"inputDeviceKind") ?? "") ?? .passport }
    func selectInputDevice(_ device: InputDeviceKind, connect: Bool = true) {
        guard phase == .idle,device != selectedInputDevice else { return }
        disconnectDevice(silent:true);stopBleScan()
        defaults.set(device.rawValue,forKey:"inputDeviceKind");automaticConnectionPaused=false;nextAutomaticConnection = .distantPast
        if connect {
            if device == .xiaomi { connectXiaomi() }
            else if preferredLink == .ble { attemptBLEAutomaticConnection() } else { attemptAutomaticConnection() }
        }
        ui()
    }
    func connectXiaomi(_ identifier: String? = nil, automatic: Bool = false) {
        if selectedInputDevice != .xiaomi { selectInputDevice(.xiaomi,connect:false) }
        disconnectDevice(silent:true);automaticConnectionPaused=false;lastError=nil
        linkKind = .xiaomi;connectedAddress=identifier ?? "xiaomi";connectDeadline=Date().addingTimeInterval(15)
        xiaomi.voiceEnabled=xiaomiVoiceEnabled
        xiaomi.onUIChange={ [weak self] in self?.ui() }
        xiaomi.onConnected={ [weak self] identifier in
            guard let self,self.linkKind == .xiaomi else { return }
            self.defaults.set(identifier,forKey:"xiaomiIdentifier");self.connectedAddress=identifier
        }
        xiaomi.onGesture={ [weak self] key,gesture in
            guard let self,self.selectedInputDevice == .xiaomi else { return }
            self.stats.press();self.performAction(self.xiaomiAction(key,gesture:gesture).rawValue)
        }
        attachHandlers(includeBLE:false)
        xiaomi.connect(identifier ?? defaults.string(forKey:"xiaomiIdentifier") ?? "");ui()
    }
    var xiaomiStatus:String { xiaomi.status }
    var xiaomiKeyStatus:String { xiaomi.keyStatus }
    var xiaomiPressedKeys:Set<XiaomiKey> { xiaomi.pressedKeys }
    var xiaomiLastKey:XiaomiKey? { xiaomi.lastKey }
    var xiaomiDevices:[XiaomiTransport.Device] { xiaomi.devices }
    var xiaomiInputPermitted:Bool { xiaomi.inputMonitoringPermitted }
    func requestXiaomiInputPermission() { xiaomi.requestInputPermission() }
    func refreshXiaomiKeys() { xiaomi.refreshKeys();ui() }
    var xiaomiVoiceEnabled:Bool {
        get { defaults.object(forKey:"xiaomiVoiceEnabled") as? Bool ?? true }
        set { guard phase == .idle else { return };defaults.set(newValue,forKey:"xiaomiVoiceEnabled");xiaomi.voiceEnabled=newValue;ui() }
    }
    func xiaomiAction(_ key:XiaomiKey,gesture:KeyGesture) -> ButtonAction {
        defaults.string(forKey:"xiaomi.\(key.rawValue).\(gesture.rawValue)").flatMap(ButtonAction.init(rawValue:)) ?? key.defaultAction(gesture)
    }
    func setXiaomiAction(_ key:XiaomiKey,gesture:KeyGesture,action:ButtonAction) {
        guard phase == .idle else { return }
        defaults.set(action.rawValue,forKey:"xiaomi.\(key.rawValue).\(gesture.rawValue)");ui()
    }
    func requestPermissions() { keyboard.requestPermission(); PermissionHelp.openSettings() }
    func refreshPermissions() { prepareConfiguredAudio(); pushState(); ui() }
    /// 当前链路。BLE 与 USB 共用同一套 wire 帧，切换只改出口。
    private var activeTransport: PacketTransport { linkKind == .xiaomi ? xiaomi : linkKind == .ble ? ble : transport }
    private func emit(_ packet: Packet) { activeTransport.send(packet) }
    private func ui() { onUIChange?() }
}

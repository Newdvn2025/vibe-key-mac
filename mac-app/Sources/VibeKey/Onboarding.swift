import AppKit
import Carbon
import SwiftUI
import VibeKeyCore

enum SetupEnvironment {
    static func doubaoInstalled() -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.bytedance.inputmethod.doubaoime") != nil ||
        ["/Library/Input Methods/DoubaoIme.app", NSHomeDirectory()+"/Library/Input Methods/DoubaoIme.app"].contains { FileManager.default.fileExists(atPath:$0) }
    }
    static func doubaoInputSourceEnabled() -> Bool { enabledInputSources().contains { $0.lowercased().contains("doubao") || $0.contains("豆包") } }
    static func enabledInputSources() -> [String] {
        guard let list=TISCreateInputSourceList(nil,false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list.compactMap { source in
            guard let p=TISGetInputSourceProperty(source,kTISPropertyLocalizedName) else { return nil }
            return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
        }
    }
    static func openDoubaoDownload() { open("https://shurufa.doubao.com/pc") }
    static func openKeyboardSettings() { open("x-apple.systempreferences:com.apple.preference.keyboard") }
    static func openSoundSettings() { open("x-apple.systempreferences:com.apple.preference.sound") }
    static func openBluetoothPrivacy() { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") }
    static func openBluetoothSettings() { open("x-apple.systempreferences:com.apple.BluetoothSettings") }
    static func openDoubaoSettings() {
        let direct=URL(fileURLWithPath:"/Library/Input Methods/DoubaoIme.app/Contents/Applications/DoubaoImeSettings.app")
        if let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.bytedance.inputmethod.doubaoime.settings") ?? (FileManager.default.fileExists(atPath:direct.path) ? direct : nil) {
            NSWorkspace.shared.openApplication(at:url,configuration:NSWorkspace.OpenConfiguration())
        } else { openKeyboardSettings() }
    }
    private static func open(_ text:String) { if let url=URL(string:text) { NSWorkspace.shared.open(url) } }
}

enum SetupStep: Int, CaseIterable, Identifiable {
    case welcome, device, permissions, voice, agents, trial, done
    static let flow:[SetupStep] = [.device,.permissions,.voice,.trial]
    var id:Int { rawValue }
    var title:String { ["认识小 V","连接设备","允许我帮你","把声音变成字","连接 AI","一起试一句","准备出发"][rawValue] }
    var headline:String {
        switch self {
        case .welcome: return "你好，我是小 V。\n你的灵感，我来接住。"
        case .device: return "先让我们\n找到彼此。"
        case .permissions: return "给我一点权限，\n我才能替你按键。"
        case .voice: return "你负责说，\n让豆包负责写。"
        case .agents: return "让 AI 的进度，\n变成看得见的表情。"
        case .trial: return "说一句话，\n看看灵感怎么落地。"
        case .done: return "让每一个想法，\n都有一个好开始。"
        }
    }
    var mood:CompanionMood {
        switch self { case .welcome,.device:return .idle;case .permissions:return .waiting;case .voice,.trial:return .listening;case .agents:return .working;case .done:return .done }
    }
}

final class OnboardingModel: ObservableObject {
    let coordinator:Coordinator
    let defaults:UserDefaults
    @Published var index=0
    @Published var tick=0
    @Published var trialText=""
    private var timer:Timer?
    private var baseline:(voices:Int, interrupted:Int, seconds:Double)?
    init(_ coordinator:Coordinator, defaults:UserDefaults = .standard) {
        self.coordinator=coordinator;self.defaults=defaults
        let saved=SetupStep(rawValue:defaults.integer(forKey:"companionSetupStep")) ?? .device
        index=(SetupStep.flow.contains(saved) ? saved : .device).rawValue
    }
    var step:SetupStep { SetupStep(rawValue:index) ?? .welcome }
    var isLast:Bool { step == .trial || step == .done }
    static var completed:Bool { UserDefaults.standard.integer(forKey:"companionSetupVersion") >= 1 }
    var signature:String { VoiceTrial.signature(route:coordinator.audioRouteUID,key:coordinator.voiceKeyMode) }
    var trialPassed:Bool { !signature.isEmpty && defaults.string(forKey:"voiceTrialSignature") == signature }
    var readiness:SetupReadiness {
        let c=coordinator
        return SetupReadiness(connected:c.isDeviceConnected,accessibility:c.keyboard.permitted,audioPermission:c.microphonePermitted,
            routeAvailable:AudioBridge.routes().contains { $0.uid == c.audioRouteUID },imeInstalled:SetupEnvironment.doubaoInstalled(),
            imeEnabled:SetupEnvironment.doubaoInputSourceEnabled(),trialConfirmed:trialPassed)
    }
    var receivedVoice:Bool {
        guard let baseline else { return false }
        let now=coordinator.stats.today
        return coordinator.phase == .idle && VoiceTrial.receivedCompleteVoice(voices:now.voices,interrupted:now.interrupted,seconds:now.audioSeconds,
            baselineVoices:baseline.voices,baselineInterrupted:baseline.interrupted,baselineSeconds:baseline.seconds)
    }
    func satisfied(_ step:SetupStep) -> Bool {
        switch step {
        case .welcome:return true
        case .device:return readiness.connected
        case .permissions:return readiness.accessibility && readiness.audioPermission
        case .voice:return readiness.routeAvailable && readiness.imeInstalled && readiness.imeEnabled
        case .agents:return coordinator.receivedHook || coordinator.agentState(of:.workbuddy) != .unknown
        case .trial:return trialPassed
        case .done:return readiness.complete
        }
    }
    func start() {
        timer?.invalidate()
        timer=Timer.scheduledTimer(withTimeInterval:0.7,repeats:true) { [weak self] _ in self?.tick &+= 1 }
        if step == .trial { beginTrial() }
    }
    func stop() { timer?.invalidate();timer=nil }
    func go(_ step:SetupStep) {
        index=step.rawValue;defaults.set(index,forKey:"companionSetupStep")
        if step == .trial { beginTrial() }
    }
    func advance(_ delta:Int) { let position=SetupStep.flow.firstIndex(of:step) ?? 0;go(SetupStep.flow[min(max(position+delta,0),3)]) }
    func beginTrial() { let t=coordinator.stats.today;baseline=(t.voices,t.interrupted,t.audioSeconds);trialText="" }
    func confirmTrial() {
        guard readiness.voiceReady,receivedVoice,!trialText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        defaults.set(signature,forKey:"voiceTrialSignature");tick &+= 1
    }
    func finish() {
        if readiness.complete { defaults.set(1,forKey:"companionSetupVersion");defaults.set(true,forKey:"onboardingCompleted") }
        if !readiness.complete,let missing=[SetupStep.device,.permissions,.voice,.trial].first(where:{ !satisfied($0) }) {
            defaults.set(missing.rawValue,forKey:"companionSetupStep")
        }
        trialText="";stop()
    }
}

struct OnboardingView:View {
    @ObservedObject var model:OnboardingModel
    var onFinish:()->Void
    @FocusState private var trialFocused:Bool
    private var c:Coordinator { model.coordinator }
    private let mint=VibeStyle.mint
    var body:some View {
        VStack(alignment:.leading,spacing:22) {
            HStack {
                Text("VIBE KEY").font(.system(size:15,weight:.black,design:.rounded)).tracking(2)
                Spacer()
                Button("稍后继续") { model.stop();onFinish() }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            HStack(spacing:12) {
                ForEach(Array(SetupStep.flow.enumerated()),id:\.element) { position,step in
                    Button { model.go(step) } label: {
                        HStack(spacing:9) {
                            ZStack {
                                Circle().fill(step == model.step ? mint : mint.opacity(0.08)).frame(width:30,height:30)
                                if model.satisfied(step) { Image(systemName:"checkmark").font(.system(size:12,weight:.bold)) }
                                else { Text("\(position+1)").font(.system(size:12,weight:.bold)) }
                            }.foregroundStyle(step == model.step ? Color.black : mint)
                            Text(shortTitle(step)).font(.system(size:12,weight:.medium))
                            Spacer(minLength:0)
                        }.padding(11).background(step == model.step ? mint.opacity(0.06) : .clear,in:RoundedRectangle(cornerRadius:10))
                    }.buttonStyle(.plain)
                }
            }
            HStack {
                VStack(alignment:.leading,spacing:7) {
                    Text(shortTitle(model.step)).font(.system(size:27,weight:.semibold,design:.rounded))
                    Text(helperText).font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer();CompanionView(mood:model.step.mood,level:c.audioLevel).frame(width:38,height:38)
            }
            ScrollView { content.padding(22).frame(maxWidth:.infinity,alignment:.leading).background(VibeStyle.panel,in:RoundedRectangle(cornerRadius:12)) }
            footer
        }.padding(28).frame(minWidth:900,minHeight:680)
            .foregroundStyle(VibeStyle.ink).background(VibeStyle.background)
            .environment(\.colorScheme,.dark).preferredColorScheme(.dark)
            .onAppear { model.start() }.onDisappear { model.stop() }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in c.refreshPermissions();model.tick &+= 1 }
    }
    private func shortTitle(_ step:SetupStep)->String {
        switch step { case .device:return "连接设备";case .permissions:return "开启权限";case .voice:return "设置豆包";default:return "试说一句" }
    }
    private var helperText:String {
        switch model.step {
        case .welcome:return "我住在你的设备里，也会在 Mac 上陪你。先走一小段，之后就轻松了。"
        case .device:return "蓝牙让桌面更自由；USB 也能随时接上。连接结果以真实握手为准。"
        case .permissions:return "开启后，设备就能帮你输入。"
        case .voice:return "选好麦克风，保持触发键一致。"
        case .agents:return "选你正在使用的工具即可。AI 接入可以稍后完成，不影响语音输入。"
        case .trial:return "点输入框 → 按住语音键 → 说话 → 松开。"
        case .done:return model.readiness.complete ? "语音流程已由你确认；以后随时回来调整。" : "还有几项没完成也没关系，小 V 会记住进度。"
        }
    }
    @ViewBuilder private var content:some View {
        switch model.step {
        case .welcome:
            VStack(alignment:.leading,spacing:17) {
                feature("mic.fill","把一句灵感，变成一段文字","按住最下方录音键说话，松开结束。")
                feature("face.smiling","AI 忙不忙，看我就知道","工作、等待、完成，都有不同的小动作。")
                feature("hand.raised","由你掌握每一步","权限只在需要时请求；输入内容不写入使用统计。")
            }
        case .device: deviceContent
        case .permissions:
            VStack(alignment:.leading,spacing:18) {
                status(c.keyboard.permitted,"替你触发按键","辅助功能") {
                    Button("去系统允许") { c.requestPermissions() }.buttonStyle(.borderedProminent).tint(mint)
                }
                Divider().opacity(0.2)
                status(c.microphonePermitted,"接收设备的声音","麦克风") {
                    Button("允许音频访问") { c.requestMicrophonePermission() }.buttonStyle(.bordered)
                }
                if c.selectedInputDevice == .xiaomi {
                    status(c.xiaomiInputPermitted,"遥控器按键", "输入监控") { Button("允许输入监控") { c.requestXiaomiInputPermission() } }
                }
                DisclosureGroup("授权遇到问题？") {
                    Text("把下方应用拖入系统辅助功能列表，并开启开关。返回后会自动检测。").font(.system(size:11)).foregroundStyle(.secondary)
                }
                Label("拖拽应用授权",systemImage:"app.dashed").font(.system(size:12)).foregroundStyle(mint)
                    .padding(12).frame(maxWidth:.infinity).background(mint.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
                    .onDrag { PermissionHelp.dragProvider() }
                Button("重新检测权限") { c.refreshPermissions();model.tick &+= 1 }
            }
        case .voice: voiceContent
        case .agents:
            VStack(spacing:16) { CodexSetupPanel(setup:c.codexSetup);WorkBuddySetupPanel(setup:c.workbuddySetup) }
        case .trial: trialContent
        case .done:
            VStack(alignment:.leading,spacing:12) {
                ForEach([SetupStep.device,.permissions,.voice,.trial],id:\.self) { step in
                    HStack { Image(systemName:model.satisfied(step) ? "checkmark.circle.fill" : "circle").foregroundStyle(model.satisfied(step) ? mint : .orange)
                        Text(step.title).font(.system(size:13));Spacer()
                        if !model.satisfied(step) { Button("继续设置") { model.go(step) } }
                    }.padding(10)
                }
                Text("设备：上下键短按与长按分别设置动作；最下方录音键按住说话。左侧电源键用于开关机。")
                    .font(.system(size:12)).foregroundStyle(.secondary)
            }
        }
    }
    private var deviceContent:some View {
        VStack(alignment:.leading,spacing:14) {
            InputDeviceSelector(c:c,refresh:{model.tick &+= 1})
            if c.selectedInputDevice == .xiaomi { XiaomiConnectionView(c:c,refresh:{model.tick &+= 1}) }
            else { passportDeviceContent }
        }
    }
    private var passportDeviceContent:some View {
        VStack(alignment:.leading,spacing:14) {
            BluetoothGuideView()
            Divider().opacity(0.2)
            if c.isDeviceConnected {
                Label("找到你啦 · 已通过\(c.linkTitle)连接",systemImage:"checkmark.circle.fill").foregroundStyle(mint)
                Text("小 V 会记住这一台；可以按你的习惯开启自动重连。").font(.system(size:12)).foregroundStyle(.secondary)
                Toggle("下次自动找回这台设备",isOn:Binding(get:{ c.linkKind == .ble ? c.bleAutoReconnect : c.autoConnectEnabled },set:{ if c.linkKind == .ble { c.bleAutoReconnect=$0 } else { c.autoConnectEnabled=$0 };model.tick &+= 1 })).font(.system(size:12)).toggleStyle(.switch).tint(mint)
                if c.linkKind == .usb {
                    Button("切换蓝牙并寻找设备") { c.disconnectDevice();c.startBleScan();model.tick &+= 1 }
                        .font(.system(size:12)).buttonStyle(.bordered).disabled(c.phase != .idle)
                }

            } else {
                HStack { Label("用蓝牙，轻松一点",systemImage:"antenna.radiowaves.left.and.right").font(.system(size:14,weight:.semibold));Spacer()
                    Button(c.bleScanInProgress ? "正在寻找…" : "寻找设备") { c.startBleScan() }.buttonStyle(.borderedProminent).tint(mint).disabled(c.bleScanInProgress) }
                Text(c.bleStatus).font(.system(size:12)).foregroundStyle(.secondary)
                if c.bleScanInProgress { ProgressView().controlSize(.small);Button("停止寻找") { c.stopBleScan() } }
                ForEach(c.bleDevices) { device in
                    HStack { Label(device.name,systemImage:"wave.3.right");Spacer();Button("连接这一台") { c.connectBLE(device.id) } }.font(.system(size:12)).padding(10)
                }
                HStack { Button("打开蓝牙设置") { SetupEnvironment.openBluetoothSettings() };Button("打开蓝牙权限") { SetupEnvironment.openBluetoothPrivacy() } }
                Divider().opacity(0.2)
                Text("也可以先用 USB 连上").font(.system(size:13,weight:.medium))
                if SerialTransport.ports.isEmpty { Text("插入可传数据的 USB 线；只有充电功能的线不能连接。").font(.system(size:12)).foregroundStyle(.secondary) }
                ForEach(SerialTransport.ports,id:\.self) { port in
                    HStack { Text((port as NSString).lastPathComponent).font(.system(size:11,design:.monospaced));Spacer();Button("USB 连接") { c.connect(port) } }
                }
            }
        }
    }
    private var voiceContent:some View {
        VStack(alignment:.leading,spacing:14) {
            status(SetupEnvironment.doubaoInstalled(),"豆包输入法","安装后，还需要在系统输入源中启用。") {
                if SetupEnvironment.doubaoInstalled() { Button("打开豆包设置") { SetupEnvironment.openDoubaoSettings() } }
                else { Button("获取豆包输入法") { SetupEnvironment.openDoubaoDownload() } }
            }
            if !SetupEnvironment.doubaoInputSourceEnabled() { Button("在系统里启用豆包输入法") { SetupEnvironment.openKeyboardSettings() } }
            Divider().opacity(0.2)
            Text("1 · 让声音走同一条路").font(.system(size:13,weight:.semibold))
            MicrophoneSetupView { c.audioRouteUID=MicrophoneDriver.uid;model.tick &+= 1 }.disabled(c.phase != .idle)
            Text("2 · 使用同一个语音触发键").font(.system(size:13,weight:.semibold))
            HStack {
                ForEach([("fn","Fn / 地球键"),("rightCommand","右 Command"),("leftOption","左 Option")],id:\.0) { key,title in
                    Button(title) { c.voiceKeyMode=key;model.tick &+= 1 }.tint(c.voiceKeyMode == key ? mint : .gray).buttonStyle(.bordered).disabled(c.phase != .idle)
                }
            }
            HStack { Button("打开豆包，选择麦克风与触发键") { SetupEnvironment.openDoubaoSettings() };Spacer();Button("重新检测") { model.tick &+= 1 } }
        }
    }
    private var trialContent:some View {
        VStack(alignment:.leading,spacing:13) {
            Label(model.receivedVoice ? "收到一段完整语音" : "等你按住设备录音键",systemImage:model.receivedVoice ? "checkmark.circle.fill" : "mic.fill")
                .foregroundStyle(mint).font(.system(size:13,weight:.medium))
            Text("试着说：今天灵感很多，先记录下来。").font(.system(size:12)).foregroundStyle(.secondary)
            TextEditor(text:$model.trialText).font(.system(size:17)).scrollContentBackground(.hidden)
                .padding(10).frame(height:100).background(VibeStyle.ink.opacity(0.04),in:RoundedRectangle(cornerRadius:12)).focused($trialFocused)
            Text("看到完整文字后，确认完成。").font(.system(size:11)).foregroundStyle(.secondary)
            HStack {
                Button(model.trialPassed ? "已确认，可以使用" : "我看到了完整文字") { model.confirmTrial() }
                    .buttonStyle(.borderedProminent).tint(mint)
                    .disabled(!model.readiness.voiceReady || !model.receivedVoice || model.trialText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button("重新试一次") { model.beginTrial();trialFocused=true }
            }
            if !model.readiness.voiceReady { Label("请先完成前 3 步",systemImage:"exclamationmark.circle").font(.system(size:11)).foregroundStyle(.orange) }
            DisclosureGroup("连接 AI（可选）") {
                VStack(spacing:12) { CodexSetupPanel(setup:c.codexSetup);WorkBuddySetupPanel(setup:c.workbuddySetup) }
            }
        }
    }
    private var footer:some View {
        HStack {
            Button("上一步") { model.advance(-1) }.disabled(model.step == .device)
            Spacer()
            Text("\((SetupStep.flow.firstIndex(of:model.step) ?? 0)+1) / 4").font(.system(size:11,design:.rounded)).foregroundStyle(.secondary)
            Spacer()
            Button(model.isLast ? (model.readiness.complete ? "完成设置" : "保存，稍后继续") : "下一步") {
                if model.isLast { model.finish();onFinish() } else { model.advance(1) }
            }.buttonStyle(.borderedProminent).tint(mint)
        }
    }
    private func feature(_ symbol:String,_ title:String,_ detail:String)->some View {
        HStack(alignment:.top,spacing:14) {
            Image(systemName:symbol).foregroundStyle(mint).frame(width:36,height:36).background(mint.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:5) { Text(title).font(.system(size:15,weight:.medium));Text(detail).font(.system(size:12)).foregroundStyle(.secondary) }
        }
    }
    private func status<Actions:View>(_ okay:Bool,_ title:String,_ detail:String,@ViewBuilder action:()->Actions)->some View {
        HStack(alignment:.top,spacing:12) {
            Image(systemName:okay ? "checkmark.circle.fill" : "circle").foregroundStyle(okay ? mint : .secondary).padding(.top,3)
            VStack(alignment:.leading,spacing:5) { Text(title).font(.system(size:14,weight:.medium));Text(detail).font(.system(size:11)).foregroundStyle(.secondary) }
            Spacer();action().font(.system(size:12))
        }
    }
}

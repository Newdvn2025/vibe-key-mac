import AppKit
import SwiftUI
import VibeKeyCore

final class DashboardModel: ObservableObject {
    let coordinator: Coordinator
    lazy var flasher: FirmwareFlasher = FirmwareFlasher(coordinator: coordinator)
    @Published var revision = 0
    init(_ coordinator: Coordinator) { self.coordinator = coordinator }
    func refresh() { revision &+= 1 }
}
struct DashboardView: View {
    @ObservedObject var model: DashboardModel
    @ObservedObject var flasher: FirmwareFlasher
    @State private var page = "概览"
    @State private var selectedHardwareKey = "buttonVoice"
    @State private var selectedFirmware = ""
    private let green = VibeStyle.mint
    private let blue = VibeStyle.mint
    private var c: Coordinator { model.coordinator }
    init(model: DashboardModel, initialPage: String = "概览", initialKey:String = "buttonVoice") {
        self.model = model; _page = State(initialValue: initialPage);_selectedHardwareKey=State(initialValue:initialKey)
        _flasher = ObservedObject(wrappedValue: model.flasher)
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing:10) {
                    CompanionView(mood:.idle,compact:true).frame(width:28,height:28)
                    VStack(alignment:.leading,spacing:4) {
                        Text("VIBE KEY").font(.system(size:16,weight:.black,design:.rounded)).tracking(1)
                        Text("语音 · 按键 · AI").font(.system(size:10)).foregroundStyle(.secondary)
                    }
                }.padding(.top,20)
                VStack(spacing:6) {
                    nav("概览", "square.grid.2x2")
                    nav("连接与语音", "waveform")
                    nav("AI 接入", "sparkles")
                    nav("按键控制", "hand.point.up.left")
                    nav("今日统计", "chart.bar.xaxis")
                    nav("固件升级", "arrow.down.circle")
                }
                Spacer()
                Button { openSetup() } label: {
                    Label("设置向导",systemImage:"slider.horizontal.3")
                        .font(.system(size:12)).padding(12).frame(maxWidth:.infinity,alignment:.leading)
                }.buttonStyle(.plain)
                Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0") · 本机存储")
                    .font(.system(size:10)).foregroundStyle(.secondary).padding(.bottom,18)
            }.frame(width:180).padding(.horizontal,20).background(VibeStyle.ink.opacity(0.03))
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    HStack(alignment:.top) {
                        VStack(alignment:.leading,spacing:7) {
                            Text(page == "概览" ? "工作台" : page).font(.system(size:25,weight:.semibold,design:.rounded))
                        }
                        Spacer()
                        Label(c.isDeviceConnected ? "\(c.linkTitle) 已连接" : "等待设备",systemImage:c.isDeviceConnected ? "link" : "link.badge.plus")
                            .font(.system(size:11,weight:.medium)).foregroundStyle(c.isDeviceConnected ? green : .secondary)
                            .padding(10).background(VibeStyle.ink.opacity(0.04),in:Capsule())
                    }
                    if let error=c.lastError {
                        HStack(alignment:.top,spacing:10) {
                            Image(systemName:"exclamationmark.circle").foregroundStyle(VibeStyle.peach)
                            Text(error).font(.system(size:12)).fixedSize(horizontal:false,vertical:true)
                            Spacer();Button("去检查") { page="连接与语音" }.font(.system(size:11))
                        }.padding(14).background(VibeStyle.peach.opacity(0.07),in:RoundedRectangle(cornerRadius:14))
                    }
                    switch page {
                    case "连接与语音":
                        connectionPanel
                        DisclosureGroup("麦克风与触发键") { VStack(spacing:16) { audioPanel;voicePanel } }
                        DisclosureGroup("权限管理") { permissionPanel }
                    case "AI 接入": agentPanel
                    case "按键控制":
                        if c.selectedInputDevice == .xiaomi { XiaomiKeysView(c:c,refresh:{model.refresh()}) } else { keyPanel }
                    case "固件升级": firmwarePanel
                    case "今日统计": statsPanel; privacyPanel
                    default: companionHero; setupShortcuts; statsPanel
                    }
                }.padding(28)
            }
        }.frame(minWidth:940,minHeight:700)
            .foregroundStyle(VibeStyle.ink).background(VibeStyle.background)
            .environment(\.colorScheme,.dark).preferredColorScheme(.dark)
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in c.refreshPermissions();model.refresh() }
    }
    private var pageSubtitle:String {
        switch page {
        case "连接与语音":return "设备与语音"
        case "AI 接入":return "连接你常用的 AI，让进度有表情。"
        case "按键控制":return "点选按键，设置动作"
        case "今日统计":return "记录一点点发生过的事，不记录你的输入内容。"
        case "固件升级":return "给设备里的小 V，换上新本领。"
        default:return "想到什么就说出来，剩下的一起慢慢完成。"
        }
    }
    private func openSetup() { NotificationCenter.default.post(name:Notification.Name("cn.aigchong.vibekey.open-setup"),object:nil) }
    private var companionHero:some View {
        HStack(spacing:16) {
            CompanionView(mood:c.companionMood,level:c.audioLevel).frame(width:38,height:38)
            VStack(alignment:.leading,spacing:6) {
                Text(c.phase != .idle ? c.voiceTitle : c.companionMood.title).font(.system(size:20,weight:.semibold,design:.rounded))
                Text(c.phase != .idle ? "松开语音键结束" : "按住语音键，开始说话").font(.system(size:12)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("设置") { openSetup() }.buttonStyle(.bordered)
        }.padding(22).background(VibeStyle.panel,in:RoundedRectangle(cornerRadius:12))
    }
    private var setupShortcuts:some View {
        HStack(spacing:12) {
            quickCard("设备",c.isDeviceConnected ? c.selectedInputDevice.title : "未连接",c.isDeviceConnected,"antenna.radiowaves.left.and.right") { page="连接与语音" }
            quickCard("语音",c.keyboard.permitted && c.microphonePermitted && c.audioRouteUID != nil ? "已就绪" : "待设置",c.keyboard.permitted && c.microphonePermitted && c.audioRouteUID != nil,"mic.fill") { openSetup() }
            quickCard("AI",c.activeAgent.state == .unknown ? "未接入" : "\(c.activeAgent.kind.title) · \(c.activeAgent.state.title)",c.activeAgent.state != .unknown,"sparkles") { page="AI 接入" }
        }
    }
    private func quickCard(_ title:String,_ detail:String,_ ready:Bool,_ symbol:String,action:@escaping()->Void)->some View {
        Button(action:action) {
            VStack(alignment:.leading,spacing:10) {
                HStack { Image(systemName:symbol).foregroundStyle(green);Spacer();Image(systemName:"arrow.up.right").font(.system(size:10)).foregroundStyle(.secondary) }
                Text(title).font(.system(size:13,weight:.medium))
                Text(detail).font(.system(size:10)).foregroundStyle(.secondary).lineLimit(2).frame(height:28,alignment:.topLeading)
                Image(systemName:ready ? "checkmark.circle.fill" : "circle").font(.system(size:11)).foregroundStyle(ready ? green : VibeStyle.peach)
            }.padding(15).frame(maxWidth:.infinity,alignment:.leading).background(VibeStyle.panel,in:RoundedRectangle(cornerRadius:8))
        }.buttonStyle(.plain)
    }
    private func nav(_ title: String, _ symbol: String) -> some View {
        Button { page = title } label: {
            Label(title, systemImage: symbol).font(.system(size: 14, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 12)
                .foregroundStyle(page == title ? green : Color.secondary)
                .background(page == title ? green.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }
    private func card<Content: View>(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 15, weight: .semibold, design: .rounded))
            if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            content()
        }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
            .background(VibeStyle.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(VibeStyle.ink.opacity(0.10), lineWidth: 1))
    }
    private var agentPanel: some View {
        card("AI 状态") {
            HStack(spacing: 14) {
                agentTile(.workbuddy)
                agentTile(.codex)
            }
            DisclosureGroup("配置 Codex") { CodexSetupPanel(setup:c.codexSetup) }
            DisclosureGroup("配置 WorkBuddy") { WorkBuddySetupPanel(setup:c.workbuddySetup) }
        }
    }
    private func agentTile(_ kind: AgentKind) -> some View {
        let state = c.agentState(of: kind)
        let tint = kind == .workbuddy ? blue : green
        let live = state == .working || state == .waiting
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                CompanionView(mood:CompanionMood.resolve(connected:state != .unknown,recording:false,agent:state),compact:true).frame(width:28,height:28)
                Text(kind.title).font(.system(size: 13, weight: .semibold)).tracking(0.6)
                Spacer()
                Circle().fill(tint.opacity(live ? 1 : 0.25)).frame(width: 7, height: 7)
            }.foregroundStyle(tint)
            Text(state == .unknown ? "暂无信号" : "\(kind.title) \(state.title)")
                .font(.system(size: 17, weight: .medium)).foregroundStyle(state == .unknown ? Color.secondary : VibeStyle.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(tileHint(kind, state)).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(live ? 0.10 : 0.03), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(tint.opacity(live ? 0.45 : 0.08), lineWidth: 1))
    }
    private func tileHint(_ kind: AgentKind, _ state: AgentState) -> String {
        if state == .unknown { return kind == .workbuddy ? "点下方一键接入后开始同步" : "接入后自动同步" }
        if state == .waiting { return "等你确认后继续" }
        if state == .working { return "正在推进你的任务" }
        return "最近一次状态已同步"
    }
    private var statsPanel: some View {
        let t = c.stats.today
        return card("今日") {
            HStack(spacing: 0) {
                metric("按键次数", "\(t.presses)", "次")
                metric("语音会话", "\(t.voices)", "次")
                metric("录音时长", String(format:"%.1f", t.audioSeconds / 60), "分钟")
                metric("结束轮数", "\(t.turnIDs.count)", "轮")
            }
            Text("异常中断 \(t.interrupted) 次 · 不记录语音内容与输入文字")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
    private func metric(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.system(size: 28, weight: .light, design: .rounded)).monospacedDigit()
                Text(unit).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var connectionPanel: some View {
        VStack(alignment:.leading,spacing:18) {
            InputDeviceSelector(c:c,refresh:{model.refresh()})
            if c.selectedInputDevice == .xiaomi { XiaomiConnectionView(c:c,refresh:{model.refresh()}) }
            else { passportConnectionPanel }
        }
    }
    private var passportConnectionPanel: some View {
        card("连接设备", subtitle: "选择蓝牙或 USB") {
            Toggle("插入设备后自动连接，断线后自动重试", isOn: Binding(get: { c.autoConnectEnabled }, set: { c.autoConnectEnabled = $0; model.refresh() }))
                .font(.system(size: 12)).toggleStyle(.switch).tint(green)
            if c.legacyFirmware {
                Text("当前为旧版固件：保留语音与状态同步，普通快捷键已停用；升级设备0.2.0后使用短按翻页、长按快捷键。")
                    .font(.system(size: 12)).foregroundStyle(.orange)
            }
            if c.connectedAddress != nil {
                HStack {
                    Label(c.connectionTitle + "（\(c.linkTitle)）", systemImage: c.linkKind == .ble ? "antenna.radiowaves.left.and.right" : "cable.connector")
                    Spacer(); Button("断开") { c.disconnectDevice() }
                }
            } else if SerialTransport.ports.isEmpty {
                HStack { Text("USB 暂未连接，也可以在下方通过蓝牙寻找小 V。").font(.system(size: 13)).foregroundStyle(.secondary); Spacer(); Button("刷新") { model.refresh() } }
            } else {
                ForEach(SerialTransport.ports, id: \.self) { port in
                    HStack { Text((port as NSString).lastPathComponent).font(.system(size: 13, design: .monospaced)); Spacer(); Button("连接") { c.connect(port) } }
                }
            }
            Divider().opacity(0.3)
            VStack(alignment: .leading, spacing: 10) {
                Label("蓝牙连接（不用插线）", systemImage: "antenna.radiowaves.left.and.right").font(.system(size: 13, weight: .medium))
                BluetoothGuideView()
                Toggle("断线后自动重连，下次启动免扫描回连", isOn: Binding(get: { c.bleAutoReconnect }, set: { c.bleAutoReconnect = $0; model.refresh() }))
                    .font(.system(size: 12)).toggleStyle(.switch).tint(green)
                HStack {
                    Text(c.bleStatus).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button(c.bleScanInProgress ? "正在寻找…" : "寻找设备") { c.startBleScan(); model.refresh() }.disabled(c.bleScanInProgress || c.phase != .idle)
                    if c.bleScanInProgress { Button("停止寻找") { c.stopBleScan() } }
                }
                ForEach(c.bleDevices) { device in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).font(.system(size: 13))
                            Text("信号 \(device.rssi) dBm").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("连接") { c.connectBLE(device.id); model.refresh() }
                    }
                }
                if let summary = c.bleLinkSummary {
                    Text(summary).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let remembered = c.bleRemembered, !c.isDeviceConnected {
                    HStack {
                        Button("回连上次设备") { c.connectBLE(remembered); model.refresh() }
                        Button("忘记此设备") { c.forgetBLEDevice(); model.refresh() }
                    }
                }
                HStack { Button("打开电脑蓝牙") { SetupEnvironment.openBluetoothSettings() };Button("检查蓝牙权限") { SetupEnvironment.openBluetoothPrivacy() };Button("更新设备固件") { page="固件升级" } }.font(.system(size:11))
            }
        }
    }
    private var audioPanel: some View {
        card("设备麦克风", subtitle: "设备 → Vibe Key 麦克风 → 豆包") {
            MicrophoneSetupView { c.audioRouteUID=MicrophoneDriver.uid;model.refresh() }.disabled(c.phase != .idle)
            Text("在豆包中选择「Vibe Key 麦克风」。")
                .font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
    private var voicePanel: some View {
        card("录音键 · 按住说话", subtitle: "与豆包的触发键保持一致。") {
            HStack {
                ForEach([("fn","Fn / 地球键"),("rightCommand","右 Command"),("leftOption","左 Option")], id: \.0) { mode, title in
                    Button(title) { c.voiceKeyMode = mode; model.refresh() }
                        .tint(c.voiceKeyMode == mode ? green : .gray).buttonStyle(.bordered).disabled(c.phase != .idle)
                }
            }
        }
    }
    private var keyPanel: some View {
        card("按键配置") {
            if c.legacyFirmware { Text("当前旧固件的普通快捷键已停用；以下配置在设备升级后生效。").font(.system(size: 12)).foregroundStyle(.orange) }
            HStack(alignment: .center, spacing: 28) {
                DeviceControlsView(selected: $selectedHardwareKey, connected: c.isDeviceConnected)
                    .frame(width: 310, height: 290)
                VStack(alignment: .leading, spacing: 14) {
                    Text(selectedKeyTitle).font(.system(size: 20, weight: .semibold))
                    if selectedHardwareKey == "power" {
                        Label("设备开关机", systemImage: "power").foregroundStyle(green)
                        Text("左侧电源键直接控制硬件供电，固件无法读取短按，因此不能映射 OK。可以把上下键的短按设置为「OK / 发送（回车）」。")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    } else if selectedHardwareKey == "buttonVoice" {
                        Label("按住说话 · 松开结束", systemImage: "mic.fill").foregroundStyle(green)
                        Text("右侧最下面的一颗。录音通过 USB 或蓝牙送到电脑，再由豆包输入法处理；松开后先送完尾音。")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                        Text("电脑语音触发键").font(.system(size: 12)).foregroundStyle(.secondary)
                        ForEach([("fn", "Fn / 地球键"), ("rightCommand", "右 Command"), ("leftOption", "左 Option")], id: \.0) { mode, title in
                            Button(title) { c.voiceKeyMode = mode; model.refresh() }
                                .tint(c.voiceKeyMode == mode ? green : .gray).buttonStyle(.bordered).disabled(c.phase != .idle)
                        }
                        Text("需与豆包输入法的设置一致").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        let button:UInt8=selectedHardwareKey == "buttonUp" ? 1 : 3
                        Text("短按与长按分别设置，录音键保持不变。").font(.system(size:12)).foregroundStyle(.secondary)
                        ForEach([KeyGesture.short,.long],id:\.rawValue) { gesture in
                            Picker(gesture == .short ? "短按动作" : "长按动作",selection:Binding(get:{c.buttonAction(button:button,gesture:gesture)},set:{c.setButtonAction(button:button,gesture:gesture,action:$0);model.refresh()})) {
                                ForEach(ButtonAction.allCases,id:\.rawValue) { action in Text(action.title).tag(action) }
                            }.pickerStyle(.menu).disabled(c.phase != .idle)
                        }
                        Label(!c.isDeviceConnected ? "连接设备后同步设置" : !c.supportsKeyConfiguration ? "短按自定义需升级设备到0.6.0" : c.keyConfigurationApplied ? "设置已同步到设备" : "正在同步短按设置…",systemImage:c.keyConfigurationApplied ? "checkmark.circle" : "arrow.triangle.2.circlepath")
                            .font(.system(size:11)).foregroundStyle(.secondary)
                        DisclosureGroup("动作说明") { Text("停止和发送动作需 Codex 在前台；等待确认时请在电脑上处理。") }.font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        if let message=c.lastActionMessage { Text(message).font(.system(size:11)).foregroundStyle(green) }

                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().opacity(0.3)
            Label("点选图示配置 · 按实体键操作", systemImage: "hand.point.up.left")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
    private var selectedKeyTitle: String {
        switch selectedHardwareKey {
        case "buttonUp": return "① 上键"
        case "buttonDown": return "② 下键"
        case "power": return "左侧 · 电源键"
        default: return "③ 录音键"
        }
    }
    private var firmwareShortcut: some View {
        card("设备固件", subtitle: "更新了应用但设备还没跟上时，在这里把固件写进去。") {
            HStack {
                Label("当前设备：\(c.isDeviceConnected ? "已连接" : "未连接")", systemImage: "cpu")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
                Button("一键烧录 / 升级") { page = "固件升级" }.buttonStyle(.bordered).tint(green)
            }
        }
    }
    private var firmwarePanel: some View {
        let images = FirmwareFlasher.bundledImages()
        let ports = SerialTransport.ports
        let selected = selectedFirmware.isEmpty ? images.first?.url.path : selectedFirmware
        return card("一键烧录固件", subtitle: "更新了 Mac 应用后，如果设备还没跟上，就在这里写一次。会覆盖设备现有固件，过程中不要拔掉 USB；不备份也不全片擦除。") {
            HStack(spacing: 14) {
                if let url = Bundle.main.url(forResource: "DeviceIcon", withExtension: "png"),
                   let device = NSImage(contentsOf: url) {
                    Image(nsImage: device).resizable().frame(width: 54, height: 54)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("AI Passport 设备").font(.system(size: 14, weight: .medium))
                    Text("ESP32-C3 · 合并镜像从 0x0 写入").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if images.isEmpty {
                Label("没有可用的固件镜像：把 *-full.bin 放到 ~/Library/Application Support/VibeKey/firmware/ 即可出现。",
                      systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(.orange)
            } else {
                Text("选择镜像").font(.system(size: 12)).foregroundStyle(.secondary)
                ForEach(images) { image in
                    Button { selectedFirmware = image.url.path; model.refresh() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selected == image.url.path ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(image.name).font(.system(size: 13, design: .monospaced))
                                Text("\(image.sizeText) · \(image.expectedSHA256 == nil ? "无哈希记录" : "哈希 \(image.expectedSHA256!.prefix(12))…")")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.foregroundStyle(selected == image.url.path ? green : .primary).padding(12)
                            .background(VibeStyle.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).disabled(flasher.phase.busy)
                }
            }
            Text("选择端口").font(.system(size: 12)).foregroundStyle(.secondary)
            if ports.isEmpty {
                Text("未发现设备，请先用可传数据的 USB 线连接并开机。").font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                ForEach(ports, id: \.self) { port in
                    HStack { Text(port).font(.system(size: 13, design: .monospaced)); Spacer()
                        Button("烧录到这个端口") { startFlash(imagePath: selected, port: port) }.disabled(flasher.phase.busy) }
                }
            }
            HStack(spacing: 14) {
                Button {
                    guard let imagePath = selected, let port = ports.first else { return }
                    startFlash(imagePath: imagePath, port: port)
                } label: {
                    Label("一键烧录（自动选唯一端口）", systemImage: "arrow.down.circle.fill").font(.system(size: 15, weight: .semibold, design: .rounded))
                }.buttonStyle(.borderedProminent).tint(green).disabled(flasher.phase.busy || images.isEmpty || ports.count != 1)
                if flasher.phase.busy { Button("取消") { flasher.cancel() } }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(flasher.phase.title).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(flasher.phase.busy ? green : .primary)
                if case .flashing(let progress) = flasher.phase {
                    ProgressView(value: progress).progressViewStyle(.linear).tint(green)
                }
                if !flasher.lines.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(flasher.lines.enumerated()), id: \.offset) { _, line in
                                Text(line).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }.frame(height: 150)
                }
            }
            if c.isDeviceConnected { Text("烧录会自动断开当前链路（含蓝牙），完成后自动重连。").font(.system(size: 12)).foregroundStyle(.secondary) }
        }
    }
    private func startFlash(imagePath: String?, port: String) {
        guard let imagePath, let image = FirmwareFlasher.bundledImages().first(where: { $0.url.path == imagePath }) else { return }
        selectedFirmware = imagePath
        // 烧录会让设备重启；先放开蓝牙，免得它一边重启一边被重连逻辑拉扯。
        c.disconnectDevice(silent: true)
        flasher.flash(image, port: port)
    }
    private var permissionPanel: some View {
        card("辅助功能权限", subtitle: "用于语音触发与快捷键。") {
            HStack {
                Label(c.keyboard.permitted ? "已允许，可以发送按键" : "当前应用尚未获得有效授权", systemImage: c.keyboard.permitted ? "checkmark.shield" : "hand.raised")
                    .font(.system(size: 13)).foregroundStyle(c.keyboard.permitted ? green : .secondary)
                Spacer()
                Button("重新检测") { c.refreshPermissions(); model.refresh() }
            }
            if !c.keyboard.permitted {
                Text("点下面的一键按钮：系统会把 Vibe Key 加进辅助功能列表并直接打开该面板，你只需亲自打开它旁边的开关。")
                    .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { c.requestPermissions(); model.refresh() } label: {
                    Label("一键开启辅助功能", systemImage: "hand.raised.slash.fill").font(.system(size: 15, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                }.buttonStyle(.borderedProminent).tint(green)
                Label(PermissionHelp.applicationURL.path, systemImage: "app.dashed")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onDrag { PermissionHelp.dragProvider() }
                    .help("拖出去可手动加入系统列表；本应用使用本机稳定签名，升级后通常无需重新授权。")
                HStack {
                    Button("在访达中显示") { PermissionHelp.revealApplication() }
                    Button("重启 Vibe Key") { PermissionHelp.restart(coordinator: c) }.disabled(c.phase != .idle)
                }
                Text("仍未生效时：在系统列表里删掉旧的 Vibe Key 条目，再点一键开启重新添加。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Text("本地开发包更新后可能需要重新添加授权。只给当前这份应用授权，避免使用旧副本。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var privacyPanel: some View {
        card("数据留在本机") {
            Text("Vibe Key 保存按键次数、语音时长和经过摘要处理的 Codex 会话标识。麦克风音频只经过内存与独立的 Vibe Key 麦克风；语音识别仍由豆包输入法处理。")
                .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func openIntegration() {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("codex-integration.md"), FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.open(url) }
    }
}

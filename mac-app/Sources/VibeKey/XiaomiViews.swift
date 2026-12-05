import AppKit
import SwiftUI
import VibeKeyCore

struct InputDeviceSelector: View {
    let c:Coordinator
    let refresh:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("选择你的输入设备").font(.system(size:14,weight:.semibold))
            HStack(spacing:12) {
                ForEach(InputDeviceKind.allCases,id:\.rawValue) { kind in
                    Button { c.selectInputDevice(kind);refresh() } label: {
                        HStack(spacing:10) {
                            Image(systemName:kind == .passport ? "rectangle.portrait" : "appletvremote.gen4")
                            VStack(alignment:.leading,spacing:4) {
                                Text(kind.title).font(.system(size:13,weight:.medium))
                                Text(kind == .passport ? "USB / 蓝牙 · 屏幕与麦克风" : "蓝牙 · 13 键与麦克风").font(.system(size:10)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName:c.selectedInputDevice == kind ? "checkmark.circle.fill" : "circle")
                        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                            .background(c.selectedInputDevice == kind ? VibeStyle.mint.opacity(0.10) : VibeStyle.panel,in:RoundedRectangle(cornerRadius:10))
                            .overlay(RoundedRectangle(cornerRadius:10).stroke(c.selectedInputDevice == kind ? VibeStyle.mint.opacity(0.6) : Color.white.opacity(0.1)))
                    }.buttonStyle(.plain).disabled(c.phase != .idle)
                }
            }
            Text("一次使用一种输入设备；两种设备的按键设置分别保存。").font(.system(size:11)).foregroundStyle(.secondary)
        }
    }
}
struct XiaomiConnectionView:View {
    let c:Coordinator
    let refresh:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Label("小米蓝牙遥控器 2 Pro",systemImage:"appletvremote.gen4").font(.system(size:16,weight:.semibold))
            Text("1 先完成系统配对").font(.system(size:13,weight:.medium))
            Label("主页 + 菜单 · 长按配对",systemImage:"appletvremote.gen4")
                .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack { Button("打开蓝牙设置") { SetupEnvironment.openBluetoothSettings() };Button("检查蓝牙权限") { SetupEnvironment.openBluetoothPrivacy() } }
            Text("2 让 Vibe Key 接管输入").font(.system(size:13,weight:.medium))
            Text(c.xiaomiStatus).font(.system(size:12)).foregroundStyle(c.isDeviceConnected ? VibeStyle.mint : .secondary)
            HStack {
                Button(c.isDeviceConnected ? "重新连接小米遥控器" : "连接已配对遥控器") { c.connectXiaomi();refresh() }.disabled(c.phase != .idle)
                if c.connectedAddress != nil { Button("断开") { c.disconnectDevice();refresh() } }
            }
            ForEach(c.xiaomiDevices) { device in
                HStack { Text(device.name);Spacer();Button("连接这一台") { c.connectXiaomi(device.id);refresh() } }.font(.system(size:12))
            }
            Divider()
            Label(c.xiaomiInputPermitted ? "输入监控已允许" : "按键需要输入监控权限",systemImage:c.xiaomiInputPermitted ? "checkmark.circle" : "keyboard")
                .font(.system(size:13,weight:.medium))
            Text(c.xiaomiKeyStatus).font(.system(size:12)).foregroundStyle(.secondary)
            HStack {
                if !c.xiaomiInputPermitted { Button("允许输入监控") { c.requestXiaomiInputPermission() } }
                Button("打开输入监控设置") { if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") { NSWorkspace.shared.open(url) } }
                Button("重新检测按键") { c.refreshXiaomiKeys();refresh() }
            }
            DisclosureGroup("连接帮助") { Text("先退出其他遥控器应用。若无法配对，长按 TV 约 2 秒切至蓝牙模式，再长按主页 + 菜单。") }
                .font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(22).frame(maxWidth:.infinity,alignment:.leading).background(VibeStyle.panel,in:RoundedRectangle(cornerRadius:10))
    }
}
struct XiaomiKeysView:View {
    let c:Coordinator
    let refresh:()->Void
    @State private var selected:XiaomiKey = .ok
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            Text("小米遥控器 · 13 个按键").font(.system(size:16,weight:.semibold))
            Text("短按 / 长按 · 分别设置").font(.system(size:12)).foregroundStyle(.secondary)
            HStack(alignment:.top,spacing:28) {
                VStack(spacing:15) {
                    HStack { key(.power);Spacer();key(.voice) }
                    key(.up)
                    HStack { key(.left);key(.ok);key(.right) }
                    key(.down)
                    HStack { key(.back);key(.home);key(.menu) }
                    HStack { key(.tv);key(.volumeDown);key(.volumeUp) }
                }.padding(22).frame(width:255).background(Color.black.opacity(0.25),in:RoundedRectangle(cornerRadius:30))
                VStack(alignment:.leading,spacing:16) {
                    Text(selected.title).font(.system(size:20,weight:.semibold))
                    if selected == .voice {
                        Toggle("按住语音键使用遥控器麦克风",isOn:Binding(get:{c.xiaomiVoiceEnabled},set:{c.xiaomiVoiceEnabled=$0;refresh()})).toggleStyle(.switch).tint(VibeStyle.mint)
                        Text("关闭后可设置短按 / 长按动作。").font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    if selected != .voice || !c.xiaomiVoiceEnabled {
                        actionPicker("短按动作",gesture:.short)
                        actionPicker("长按动作",gesture:.long)
                    } else {
                        Label("按下开始录音 · 松开送出尾音",systemImage:"mic.fill").font(.system(size:13)).foregroundStyle(VibeStyle.mint)
                    }
                    if let last=c.xiaomiLastKey { Text("最近按下：\(last.title)").font(.system(size:12)).foregroundStyle(.secondary) }
                    Text("\(c.xiaomiKeyStatus)").font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(22).background(VibeStyle.panel,in:RoundedRectangle(cornerRadius:10))
    }
    private func key(_ item:XiaomiKey)->some View {
        Button { selected=item } label: {
            Text(item.title).font(.system(size:11,weight:.medium)).frame(minWidth:45,minHeight:38)
                .foregroundStyle(c.xiaomiPressedKeys.contains(item) ? Color.black : selected == item ? VibeStyle.mint : VibeStyle.ink)
                .background(c.xiaomiPressedKeys.contains(item) ? VibeStyle.mint : selected == item ? VibeStyle.mint.opacity(0.13) : Color.white.opacity(0.045),in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).stroke(selected == item ? VibeStyle.mint.opacity(0.7) : Color.white.opacity(0.1)))
        }.buttonStyle(.plain).accessibilityLabel("小米\(item.title)键，查看设置").accessibilityValue(c.xiaomiPressedKeys.contains(item) ? "按下中" : "已松开")
    }
    private func actionPicker(_ title:String,gesture:KeyGesture)->some View {
        Picker(title,selection:Binding(get:{c.xiaomiAction(selected,gesture:gesture)},set:{c.setXiaomiAction(selected,gesture:gesture,action:$0);refresh()})) {
            ForEach(ButtonAction.allCases.filter { $0 != .previousPage && $0 != .nextPage },id:\.rawValue) { action in Text(action.title).tag(action) }
        }.pickerStyle(.menu)
    }
}

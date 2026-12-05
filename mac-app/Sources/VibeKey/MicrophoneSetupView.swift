import AppKit
import SwiftUI

enum MicrophoneDriver {
    static let uid = "cn.aigchong.vibekey.microphone"
    static let name = "Vibe Key 麦克风"
    static var registered: Bool { AudioBridge.routes().contains { $0.uid == uid } }
    static var installedOnDisk: Bool {
        Bundle(path:"/Library/Audio/Plug-Ins/HAL/VibeKeyAudio.driver")?.bundleIdentifier == "cn.aigchong.vibekey.audio"
    }
    static func migratedUID(_ current: String?) -> String {
        guard let current, !current.isEmpty, current != "MiRemoteV2ch_UID", !current.hasPrefix("BlackHole") else { return uid }
        return current
    }
    static func openInstaller() -> Bool {
        guard let url=Bundle.main.url(forResource:"VibeKeyMicrophone",withExtension:"pkg") else { return false }
        return NSWorkspace.shared.open(url)
    }
}

struct MicrophoneSetupView: View {
    let onRefresh: () -> Void
    @State private var installationError = false
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Label(MicrophoneDriver.registered ? "Vibe Key 麦克风已注册" : "安装 Vibe Key 独立麦克风",systemImage:MicrophoneDriver.registered ? "checkmark.circle.fill" : "mic.badge.plus")
                .font(.system(size:13,weight:.semibold)).foregroundStyle(VibeStyle.mint)
            Text(MicrophoneDriver.registered
                 ? "豆包 → 麦克风 → Vibe Key 麦克风"
                 : "这是 Vibe Key 自己的系统音频输入，不需要小米通道或 BlackHole。系统安装器会要求管理员授权；安装会重新加载音频服务，通话或播放可能短暂中断。")
                .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if MicrophoneDriver.installedOnDisk && !MicrophoneDriver.registered {
                Text("驱动文件已安装，但系统尚未列出麦克风。请重启电脑，再点重新检测。").font(.system(size:12)).foregroundStyle(.orange)
            }
            HStack {
                if !MicrophoneDriver.registered {
                    Button("安装 Vibe Key 麦克风") { installationError = !MicrophoneDriver.openInstaller() }.buttonStyle(.borderedProminent).tint(VibeStyle.mint)
                }
                Button("重新检测麦克风",action:onRefresh)
            }
            if installationError { Text("安装包未能打开，请重新安装完整的最新版 Vibe Key。").font(.system(size:11)).foregroundStyle(.orange) }
        }
    }
}

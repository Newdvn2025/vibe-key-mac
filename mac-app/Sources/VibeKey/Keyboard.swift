import AppKit
import ApplicationServices
import CoreGraphics

final class Keyboard {
    private var held: CGKeyCode?
    var permitted: Bool { AXIsProcessTrusted() }
    func requestPermission() { let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary; _ = AXIsProcessTrustedWithOptions(options) }
    func beginVoice(mode: String) throws {
        guard permitted else { throw BridgeError.message("请先在系统设置中允许 Vibe Key 的辅助功能权限") }
        guard held == nil else { throw BridgeError.message("上一个语音触发键尚未释放") }
        let code: CGKeyCode = mode == "rightCommand" ? 54 : mode == "leftOption" ? 58 : 63
        try post(code, down: true); held = code
    }
    func endVoice() { if let code = held { try? post(code, down: false) }; held = nil }
    private func post(_ code: CGKeyCode, down: Bool) throws {
        guard let source = CGEventSource(stateID: .privateState), let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { throw BridgeError.message("创建按键事件失败") }
        event.type = .flagsChanged
        event.flags = down ? (code == 63 ? .maskSecondaryFn : code == 54 ? .maskCommand : .maskAlternate) : []
        event.post(tap: .cghidEventTap)
    }
    func action(_ name: String) throws {
        if name == "none" { return }
        if name == "focus" {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.chat") else { throw BridgeError.message("未找到 Codex，请在电脑上打开后重试") }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        guard permitted else { throw BridgeError.message("快捷键需要辅助功能权限") }
        if name == "stopAI" || name == "codexEnter" {
            guard let id=NSWorkspace.shared.frontmostApplication?.bundleIdentifier,["com.openai.codex","com.openai.chat"].contains(id) else {
                throw BridgeError.message("请先把 Codex 窗口放到前台，再使用发送／停止动作")
            }
        }
        let keys:[String:CGKeyCode] = ["enter":36,"codexEnter":36,"escape":53,"stopAI":53,"space":49,"paste":9,"copy":8,"arrowUp":126,"arrowDown":125,"arrowLeft":123,"arrowRight":124,"tab":48,"backspace":51]
        guard let key=keys[name] else { throw BridgeError.message("未识别的快捷键动作") }
        let flags: CGEventFlags = ["paste","copy"].contains(name) ? .maskCommand : []
        let actual: CGKeyCode = name == "paste" ? 9 : key
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: actual, keyDown: down) else { throw BridgeError.message("创建快捷键失败") }
            event.flags = flags; event.post(tap: .cghidEventTap)
        }
    }
}

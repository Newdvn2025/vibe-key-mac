import Foundation

public enum KeyGesture: UInt8 { case short = 0, long = 1 }
public enum ButtonAction: String, CaseIterable {
    case previousPage, nextPage, none, enter, stopAI, sendOrStop, focus, escape, space, paste, arrowUp, arrowDown, arrowLeft, arrowRight, tab, backspace, copy
    public var title: String {
        switch self {
        case .previousPage:return "上一页"
        case .nextPage:return "下一页"
        case .none:return "无动作"
        case .enter:return "OK / 发送（回车）"
        case .stopAI:return "停止 Codex"
        case .sendOrStop:return "发送 / 停止（随状态）"
        case .focus:return "打开 Codex"
        case .escape:return "Esc"
        case .space:return "空格"
        case .paste:return "粘贴"
        case .arrowUp:return "方向键 ↑";case .arrowDown:return "方向键 ↓"
        case .arrowLeft:return "方向键 ←";case .arrowRight:return "方向键 →"
        case .tab:return "Tab";case .backspace:return "退格";case .copy:return "复制"
        }
    }
    public static func defaultAction(button: UInt8, gesture: KeyGesture) -> ButtonAction {
        gesture == .short ? (button == 1 ? .previousPage : .nextPage) : (button == 1 ? .enter : .none)
    }
    public static func remoteMask(up: ButtonAction, down: ButtonAction) -> UInt8 {
        (up == .previousPage ? 0 : 1) | (down == .nextPage ? 0 : 2)
    }
    public func executionName(codex: AgentState) throws -> String {
        if self == .stopAI {
            guard codex == .working else { throw ActionError.message("当前没有检测到正在运行的 Codex 任务") }
            return "stopAI"
        }
        if self == .sendOrStop {
            switch codex {
            case .working:return "stopAI"
            case .waiting:throw ActionError.message("Codex 正等待你确认，请先在电脑上处理")
            case .unknown:throw ActionError.message("尚未收到 Codex 状态，暂不能自动切换发送与停止")
            default:return "codexEnter"
            }
        }
        return rawValue
    }
}
public enum ActionError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case let .message(text)=self { return text };return nil }
}

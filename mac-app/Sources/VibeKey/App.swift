import AppKit
import SwiftUI
import VibeKeyCore

@main
struct VibeKeyApp {
    static func main() {
        // 无界面烧录入口（自动化/排障用）：
        //   VibeKey --flash <镜像文件名或路径> <串口路径>
        if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--flash" {
            let arguments = CommandLine.arguments
            let coordinator = Coordinator()
            let flasher = FirmwareFlasher(coordinator: coordinator)
            let images = FirmwareFlasher.bundledImages()
            guard let image = images.first(where: { $0.url.path == arguments[2] })
                    ?? images.first(where: { $0.name == (arguments[2] as NSString).lastPathComponent }) else {
                FileHandle.standardError.write(Data("找不到镜像：\(arguments[2])\n".utf8))
                exit(2)
            }
            flasher.flash(image, port: arguments[3])
            var printed = 0
            while true {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1))
                while printed < flasher.lines.count {
                    print(flasher.lines[printed]); printed += 1
                }
                switch flasher.phase {
                case .succeeded: print("结果：烧录成功"); exit(0)
                case .failed(let reason): print("结果：失败 —— \(reason)"); exit(3)
                default: break
                }
            }
        }
        let app = NSApplication.shared
        let preview = CommandLine.arguments.contains("--render-preview")
        let leaseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VibeKey/instance.lock")
        let lease = preview ? nil : InstanceLease(url: leaseURL)
        if !preview {
            let peers = NSRunningApplication.runningApplications(withBundleIdentifier: "cn.aigchong.vibekey").filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
            if lease == nil || !peers.isEmpty {
                DistributedNotificationCenter.default().post(name: Notification.Name("cn.aigchong.vibekey.show-window"), object: nil)
                peers.first?.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                return
            }
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        _ = NSApplication.shared // 保持引用
        withExtendedLifetime((delegate, lease)) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    let coordinator = Coordinator()
    private var window: NSWindow?
    private var onboardingWindow: NSWindow?
    private lazy var dashboard = DashboardModel(coordinator)
    private lazy var onboarding = OnboardingModel(coordinator)
    private var menuOpen = false
    private var renderingPreview = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.menuBarIcon()
        statusItem.button?.toolTip = "Vibe Key · 点击打开快捷菜单"
        statusItem.button?.setAccessibilityLabel("Vibe Key 快捷菜单")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenu()
        coordinator.onUIChange = { [weak self] in
            DispatchQueue.main.async { self?.refreshStatus() }
        }
        if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--render-preview" {
            renderingPreview = true
            let page = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "概览"
            if page.hasPrefix("onboarding-"), let raw=Int(page.replacingOccurrences(of:"onboarding-",with:"")) { onboarding.index=raw }
            let view: NSView = page.hasPrefix("mascot-") ? NSHostingView(rootView: CompanionView(mood:CompanionMood(rawValue:page.replacingOccurrences(of:"mascot-",with:"")) ?? .idle).background(VibeStyle.background))
                : page == "app-icon" ? NSHostingView(rootView:CompanionIconView())
                : page.hasPrefix("onboarding")
                ? NSHostingView(rootView: OnboardingView(model: onboarding, onFinish: {}))
                : NSHostingView(rootView: DashboardView(model: dashboard, initialPage:page.hasPrefix("keys-") ? "按键控制" : page, initialKey:page=="keys-power" ? "power" : page=="keys-up" ? "buttonUp" : "buttonVoice"))
            view.appearance = NSAppearance(named: .darkAqua)
            view.frame = NSRect(x: 0, y: 0, width: page == "app-icon" ? 1024 : 1040, height: page == "app-icon" ? 1024 : 740)
            view.layoutSubtreeIfNeeded()
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[2])) }
            }
            NSApp.terminate(nil)
            return
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showDashboard), name: Notification.Name("cn.aigchong.vibekey.show-window"), object: nil)
        let bar = NSMenu()
        let applicationMenu = NSMenu()
        applicationMenu.addItem(ActionItem(title: "打开 Vibe Key…", handler: { [weak self] in self?.showDashboard() }))
        applicationMenu.addItem(ActionItem(title: "设置向导…", handler: { [weak self] in self?.showOnboarding() }))
        applicationMenu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 Vibe Key", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp; applicationMenu.addItem(quit)
        let item = NSMenuItem(); item.submenu = applicationMenu; bar.addItem(item); NSApp.mainMenu = bar
        NotificationCenter.default.addObserver(self,selector:#selector(showOnboarding),name:Notification.Name("cn.aigchong.vibekey.open-setup"),object:nil)
        coordinator.start()
        if OnboardingModel.completed { showDashboard() } else { showOnboarding() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !renderingPreview { coordinator.shutdown() }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private static func menuBarIcon() -> NSImage {
        let image=NSImage(size:NSSize(width:18,height:18),flipped:false) { _ in
            NSColor.labelColor.set()
            NSBezierPath(ovalIn:NSRect(x:6,y:10,width:2.5,height:2.5)).fill()
            NSBezierPath(ovalIn:NSRect(x:12,y:10,width:2.5,height:2.5)).fill()
            let smile=NSBezierPath();smile.lineWidth=1.5
            smile.move(to:NSPoint(x:7,y:7));smile.curve(to:NSPoint(x:14,y:7),controlPoint1:NSPoint(x:9,y:4),controlPoint2:NSPoint(x:12,y:4));smile.stroke()
            let hand=NSBezierPath();hand.lineWidth=1.3;hand.move(to:NSPoint(x:4,y:8));hand.line(to:NSPoint(x:1.5,y:10));hand.line(to:NSPoint(x:2,y:6));hand.line(to:NSPoint(x:5,y:4));hand.stroke()
            return true
        };image.isTemplate=true;return image
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showDashboard(); return true }
    func menuNeedsUpdate(_ menu: NSMenu) { rebuildMenu() }
    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }
    @objc private func showDashboard() { openDashboard("概览") }
    func openDashboard(_ page: String) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 740), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Vibe Key"; w.minSize = NSSize(width: 940, height: 720)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: DashboardView(model: dashboard, initialPage: page)); w.center()
            window = w
        } else if let hosting = window?.contentView as? NSHostingView<DashboardView>, page != "概览" {
            hosting.rootView = DashboardView(model: dashboard, initialPage: page)
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func showOnboarding() {
        if onboardingWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "设置向导"; w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: OnboardingView(model: onboarding) { [weak self] in
                self?.onboardingWindow?.close(); self?.onboardingWindow = nil
                self?.showDashboard()
            })
            w.center(); onboardingWindow = w
        }
        onboardingWindow?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    private func refreshStatus() {
        statusItem.button?.toolTip = "Vibe Key · " + coordinator.connectionTitle
        dashboard.refresh()
        // The menu is rebuilt by menuNeedsUpdate when opened, not for every audio frame.
    }

    // MARK: - 菜单构建（每次打开整体重建，避免陈旧状态）

    private func rebuildMenu() {
        let menu = statusItem.menu ?? NSMenu()
        menu.autoenablesItems = false
        for item in menu.items { menu.removeItem(item) }

        menu.addItem(action("打开 Vibe Key…") { [weak self] in self?.showDashboard() })
        menu.addItem(action("一键烧录固件…") { [weak self] in self?.openDashboard("固件升级") })
        menu.addItem(action("设置向导…") { [weak self] in self?.showOnboarding() })
        menu.addItem(.separator())
        menu.addItem(section("设备"))
        if let address = coordinator.connectedAddress {
            let label = coordinator.connectionTitle + " · " + (address as NSString).lastPathComponent + batterySuffix()
            menu.addItem(disabled(label))
            menu.addItem(action("断开") { [coordinator] in coordinator.disconnectDevice() })
        } else {
            let addresses = SerialTransport.addresses
            if addresses.isEmpty {
                menu.addItem(disabled("未发现 USB 串口（请插好设备）"))
            } else {
                for address in addresses {
                    menu.addItem(action("连接 " + (address as NSString).lastPathComponent) { [coordinator] in
                        coordinator.connect(address)
                    })
                }
            }
        }
        if let error = coordinator.lastError {
            menu.addItem(disabled("⚠︎ " + error))
        }

        menu.addItem(section("设备麦克风"))
        let routes = AudioBridge.routes()
        if routes.isEmpty {
            menu.addItem(disabled("尚未安装 Vibe Key 麦克风"))
        } else {
            let preferred = coordinator.audioRouteUID
            for route in routes {
                menu.addItem(radio(route.title, isOn: route.uid == preferred) { [coordinator] in
                    coordinator.audioRouteUID = route.uid
                })
            }
        }

        menu.addItem(section("语音触发键（按住说话）"))
        for (mode, label) in [("fn", "Fn"), ("rightCommand", "右 Command"), ("leftOption", "左 Option")] {
            menu.addItem(radio(label, isOn: coordinator.voiceKeyMode == mode) { [coordinator] in
                coordinator.voiceKeyMode = mode
            })
        }

        menu.addItem(section("翻页键长按动作"))
        menu.addItem(submenu("上翻页键") { name in self.actionItem(name, key: "buttonUp") })
        menu.addItem(submenu("下翻页键") { name in self.actionItem(name, key: "buttonDown") })

        menu.addItem(section("AI 状态"))
        let active = coordinator.activeAgent
        menu.addItem(disabled(active.state == .unknown ? "暂无信号" : "\(active.kind.title) \(active.state.title)"))
        for kind in AgentKind.allCases {
            let value = coordinator.agentState(of: kind)
            menu.addItem(disabled("\(kind.title)：\(value == .unknown ? "暂无信号" : value.title)"))
        }
        menu.addItem(action("查看 Hook 事件文件") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: HookMonitor.path)]) })

        menu.addItem(section("今日统计"))
        let today = coordinator.stats.today
        menu.addItem(disabled("按键 \(today.presses) 次 · 语音 \(today.voices) 次"))
        menu.addItem(disabled(String(format: "录音 %.1f 分钟 · 中断 %d 次", today.audioSeconds / 60, today.interrupted)))
        menu.addItem(disabled("已结束轮数 \(today.turnIDs.count)"))

        menu.addItem(section("权限"))
        if coordinator.keyboard.permitted {
            menu.addItem(disabled("辅助功能：已授予"))
        } else {
            menu.addItem(action("请求辅助功能权限") { [coordinator] in coordinator.requestPermissions() })
        }

        menu.addItem(.separator())
        menu.addItem(action("退出 Vibe Key") { NSApp.terminate(nil) })
    }

    private func batterySuffix() -> String {
        if let battery = coordinator.battery { return "（电量 \(battery)%）" }
        return ""
    }

    private var actionNames: [(String, String)] {
        [("none", "无动作"), ("focus", "聚焦 Codex"), ("enter", "发送（回车）"), ("escape", "Esc"), ("space", "空格"), ("paste", "粘贴")]
    }

    private func actionItem(_ name: String, key: String) -> NSMenuItem {
        let label = actionNames.first(where: { $0.0 == name })?.1 ?? name
        return radio(label, isOn: (UserDefaults.standard.string(forKey: key) ?? (key == "buttonUp" ? "enter" : "none")) == name) {
            UserDefaults.standard.set(name, forKey: key)
        }
    }

    private func submenu(_ title: String, builder: (String) -> NSMenuItem) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (name, _) in actionNames { sub.addItem(builder(name)) }
        item.submenu = sub
        return item
    }

    private func section(_ title: String) -> NSMenuItem { disabled(title, bold: true) }

    private func disabled(_ title: String, bold: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if bold { item.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)]) }
        return item
    }

    private func radio(_ title: String, isOn: Bool, handler: @escaping () -> Void) -> NSMenuItem {
        let item = ActionItem(title: title, handler: handler)
        item.state = isOn ? .on : .off
        return item
    }

    private func action(_ title: String, handler: @escaping () -> Void) -> NSMenuItem {
        ActionItem(title: title, handler: handler)
    }
}

/// 把闭包挂到 NSMenuItem 上（自target自action）。
final class ActionItem: NSMenuItem {
    var handler: (() -> Void)?
    init(title: String, handler: (() -> Void)?) {
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        self.target = self
        self.handler = handler
    }
    required init(coder: NSCoder) { super.init(coder: coder) }
    @objc private func run() { handler?() }
}

import Cocoa
import AVFoundation
import Speech
import ApplicationServices

/// 打开程序时显示的窗口：权限状态 + 一键去设置 + 用法说明。
@MainActor
final class StatusWindow: NSObject, NSWindowDelegate {
    static let shared = StatusWindow()
    private var window: NSWindow?
    private var rows: [(NSTextField, () -> Bool)] = []
    private var timer: Timer?

    struct Perm { let name: String; let why: String; let pane: String; let ok: () -> Bool }

    func perms() -> [Perm] {
        [
            Perm(name: "辅助功能", why: "监听右 Option、读取光标下的按钮名、自动粘贴", pane: "Privacy_Accessibility",
                 ok: { AXIsProcessTrusted() }),
            Perm(name: "屏幕录制", why: "说话时截屏（开启后需重启 PointTalk）", pane: "Privacy_ScreenCapture",
                 ok: { CGPreflightScreenCaptureAccess() }),
            Perm(name: "麦克风", why: "录下你说的话", pane: "Privacy_Microphone",
                 ok: { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }),
            Perm(name: "语音识别", why: "在本机把语音转成带时间点的文字", pane: "Privacy_SpeechRecognition",
                 ok: { SFSpeechRecognizer.authorizationStatus() == .authorized }),
        ]
    }

    func show() {
        if window == nil { build() }
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        // 只在窗口可见、且 PointTalk 在前台时刷新权限状态（去设置里开权限再回来时会更新）
        let t = Timer(timeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated {
                if StatusWindow.shared.window?.isVisible == true && NSApp.isActive { StatusWindow.shared.refresh() }
            }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func windowWillClose(_ notification: Notification) { timer?.invalidate(); timer = nil }

    private func label(_ s: String, size: CGFloat = 13, bold: Bool = false, color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
        l.textColor = color
        return l
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                         styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "PointTalk"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)

        stack.addArrangedSubview(label("PointTalk 正在运行", size: 18, bold: true))
        stack.addArrangedSubview(label("关掉这个窗口不影响使用；Dock 里点图标可再打开它。", color: .secondaryLabelColor))

        // 闲置自动退出
        let idleLabel = label("闲置多久自动退出（省电）：")
        let idle = NSPopUpButton(frame: .zero, pullsDown: false)
        let choices: [(String, Int)] = [("5 分钟", 5), ("10 分钟", 10), ("30 分钟", 30), ("1 小时", 60), ("不自动退出", 0)]
        for (title, v) in choices {
            idle.addItem(withTitle: title)
            idle.lastItem?.tag = v
        }
        idle.selectItem(withTag: Controller.shared.idleMinutes)
        idle.target = self
        idle.action = #selector(idleChanged(_:))
        let idleRow = NSStackView(views: [idleLabel, idle])
        idleRow.orientation = .horizontal
        idleRow.spacing = 6
        stack.addArrangedSubview(idleRow)
        stack.addArrangedSubview(label("退出后从 Dock 或启动台点 PointTalk 即可重新打开，权限不用重开。", size: 12, color: .secondaryLabelColor))
        stack.addArrangedSubview(label("① 权限（全部 ✅ 才能用）", bold: true))

        rows = []
        for p in perms() {
            let status = label("")
            status.font = .systemFont(ofSize: 13)
            let btn = NSButton(title: "去开启", target: self, action: #selector(openPane(_:)))
            btn.identifier = NSUserInterfaceItemIdentifier(p.pane)
            btn.bezelStyle = .rounded
            let row = NSStackView(views: [status, btn])
            row.orientation = .horizontal
            row.spacing = 8
            status.setContentHuggingPriority(.defaultLow, for: .horizontal)
            status.widthAnchor.constraint(equalToConstant: 380).isActive = true
            stack.addArrangedSubview(row)
            let name = p.name, why = p.why, ok = p.ok
            rows.append((status, { ok() }))
            status.stringValue = "\(name)：\(why)"
            status.toolTip = why
            status.identifier = NSUserInterfaceItemIdentifier(name + "|" + why)
        }

        let restart = NSButton(title: "开完权限后点这里重启 PointTalk", target: self, action: #selector(restartApp))
        restart.bezelStyle = .rounded
        stack.addArrangedSubview(restart)

        stack.addArrangedSubview(label("② 用法", bold: true))
        stack.addArrangedSubview(label("""
        • 轻点一下【右边的 Option】开始录，光标旁出现小红点。
        • 边说边指：“把这个挪到那边……” 说到哪个词光标就停在对应的东西上。
        • 再轻点一下右 Option 结束 → 本机转文字、逐词对齐 → 自动填进 Claude 输入框，你确认后发送。
        • 录音中按 Esc 取消；一次最长 3 分钟，到时自动结束。录完后统一在本机转文字（几秒钟）。
        • 录音时光标下的元素会实时出现蓝框和名字（如“按钮 · 全部 51”）；说“这个”的瞬间自动锁定成红框 ①②③。
        • 框太小/太大：按住 ⌃Control 滚轮，上滚选更大的一层，下滚选更小的。
        • 按住 ⌃Control 点一下 = 手动锁定；按住 ⌃Control 拖动 = 框选一块区域。
        • 发给 AI 的是元素的结构化信息（名字、文字、位置、网址），只在信息不够或说的是外观时才附截图，省 token。
        • 也可以说“这个”的同时按一下鼠标中键/侧键打点。
        • 专有名词总被听错：菜单栏 → 编辑常用词表，一行一个词。录音时屏幕上出现过的文字也会自动当提示词。
        • Option 当组合键用（按住再按别的键）不会触发，不影响平时打字。
        """))

        w.contentView = stack
        window = w
    }

    func refresh() {
        for (field, ok) in rows {
            let parts = (field.identifier?.rawValue ?? "").split(separator: "|", maxSplits: 1).map(String.init)
            let name = parts.first ?? "", why = parts.count > 1 ? parts[1] : ""
            field.stringValue = (ok() ? "✅ " : "⚠️ ") + "\(name)：\(why)"
        }
    }

    @objc func openPane(_ sender: NSButton) {
        let pane = sender.identifier?.rawValue ?? "Privacy"
        // 未授权过的先弹系统授权框（麦克风/语音识别/屏幕录制可以直接请求）
        switch pane {
        case "Privacy_Microphone" where AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }; return
        case "Privacy_SpeechRecognition" where SFSpeechRecognizer.authorizationStatus() == .notDetermined:
            SFSpeechRecognizer.requestAuthorization { _ in }; return
        case "Privacy_Accessibility":
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        case "Privacy_ScreenCapture":
            CGRequestScreenCaptureAccess()
        default: break
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    @objc func idleChanged(_ sender: NSPopUpButton) {
        Controller.shared.idleMinutes = sender.selectedItem?.tag ?? 10
    }

    @objc func restartApp() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; open \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}

/// 双击已经在运行的 PointTalk 时，也把窗口弹出来。
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { StatusWindow.shared.show() }
        return true
    }
}

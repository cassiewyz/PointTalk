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
            Perm(name: L("辅助功能", "Accessibility"), why: L("监听右 Option、读取光标下的元素、自动粘贴", "listen for Right Option, read the element under the cursor, auto-paste"), pane: "Privacy_Accessibility",
                 ok: { AXIsProcessTrusted() }),
            Perm(name: L("屏幕录制", "Screen Recording"), why: L("说话时截屏（开启后需重启 PointTalk）", "take screenshots while you talk (restart PointTalk after enabling)"), pane: "Privacy_ScreenCapture",
                 ok: { CGPreflightScreenCaptureAccess() }),
            Perm(name: L("麦克风", "Microphone"), why: L("录下你说的话", "record what you say"), pane: "Privacy_Microphone",
                 ok: { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }),
            Perm(name: L("语音识别", "Speech Recognition"), why: L("在本机把语音转成带时间点的文字", "turn speech into timed text on this Mac"), pane: "Privacy_SpeechRecognition",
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

    /// 切换语言后重建窗口
    func rebuild() {
        let wasVisible = window?.isVisible == true
        window?.orderOut(nil)
        window = nil
        if wasVisible { show() }
    }

    @objc func langChanged(_ sender: NSPopUpButton) {
        Controller.shared.setLanguage(english: sender.selectedItem?.tag == 1)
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

        stack.addArrangedSubview(label(L("PointTalk 正在运行", "PointTalk is running"), size: 18, bold: true))
        stack.addArrangedSubview(label(L("关掉这个窗口不影响使用；Dock 里点图标可再打开它。", "Closing this window doesn't stop PointTalk; click its Dock icon to reopen it."), color: .secondaryLabelColor))

        // 语言
        let langPop = NSPopUpButton(frame: .zero, pullsDown: false)
        for (title, tag) in [("中文", 0), ("English", 1)] { langPop.addItem(withTitle: title); langPop.lastItem?.tag = tag }
        langPop.selectItem(withTag: Lang.en ? 1 : 0)
        langPop.target = self
        langPop.action = #selector(langChanged(_:))
        let langRow = NSStackView(views: [label(L("语言（界面和语音识别）：", "Language (interface and speech):")), langPop])
        langRow.orientation = .horizontal
        langRow.spacing = 6
        stack.addArrangedSubview(langRow)

        // 闲置自动退出
        let idleLabel = label(L("闲置多久自动退出（省电）：", "Quit after being idle for (saves power):"))
        let idle = NSPopUpButton(frame: .zero, pullsDown: false)
        let choices: [(String, Int)] = [(L("5 分钟", "5 minutes"), 5), (L("10 分钟", "10 minutes"), 10), (L("30 分钟", "30 minutes"), 30),
                                        (L("1 小时", "1 hour"), 60), (L("不自动退出", "Never"), 0)]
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
        stack.addArrangedSubview(label(L("退出后从 Dock 或启动台点 PointTalk 即可重新打开，权限不用重开。", "After quitting, open PointTalk again from the Dock or Launchpad; permissions are kept."), size: 12, color: .secondaryLabelColor))
        stack.addArrangedSubview(label(L("① 权限（全部 ✅ 才能用）", "① Permissions (all must be ✅)"), bold: true))

        rows = []
        for p in perms() {
            let status = label("")
            status.font = .systemFont(ofSize: 13)
            let btn = NSButton(title: L("去开启", "Open"), target: self, action: #selector(openPane(_:)))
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
            status.stringValue = "\(name)\(L("：", ": "))\(why)"
            status.toolTip = why
            status.identifier = NSUserInterfaceItemIdentifier(name + "|" + why)
        }

        let restart = NSButton(title: L("开完权限后点这里重启 PointTalk", "Restart PointTalk after granting permissions"), target: self, action: #selector(restartApp))
        restart.bezelStyle = .rounded
        stack.addArrangedSubview(restart)

        stack.addArrangedSubview(label(L("② 用法", "② How to use"), bold: true))
        stack.addArrangedSubview(label(Lang.en ? """
        • Tap Right Option to start recording; a small red dot follows the cursor.
        • Talk and point: “make this blue, remove this…” — rest the cursor on each thing as you say “this”.
        • The element under the cursor gets a live blue outline with its name; saying “this” locks it as a red box ①②③.
        • Box too small or too big: hold ⌃Control and scroll — up for a larger level, down for a smaller one.
        • Hold ⌃Control and click to lock an element; hold ⌃Control and drag to box-select an area.
        • You can also press the middle/side mouse button as you say “this” to drop a marker.
        • Tap Right Option again to stop → transcribed and aligned on this Mac → copied to the clipboard, ready to paste into any AI (auto-filled into Claude if installed).
        • Esc cancels; recordings are up to 3 minutes.
        • The AI gets structured element info (name, text, position, URL, CSS selector); screenshots are attached only when needed, saving tokens.
        • Names keep getting misheard? Menu bar → Edit vocabulary list, one word per line. Text seen on screen while recording helps too.
        • Using Option as a modifier (hold it and press another key) doesn't trigger recording.
        """ : """
        • 轻点一下【右边的 Option】开始录，光标旁出现小红点。
        • 边说边指：“把这个挪到那边……” 说到哪个词光标就停在对应的东西上。
        • 再轻点一下右 Option 结束 → 本机转文字、逐词对齐 → 复制到剪贴板，粘贴给任何 AI（装了 Claude 会自动填进它的输入框）。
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
            field.stringValue = (ok() ? "✅ " : "⚠️ ") + "\(name)\(L("：", ": "))\(why)"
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

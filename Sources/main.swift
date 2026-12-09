import Cocoa
import AVFoundation
import ApplicationServices
import QuartzCore

// PointTalk：按住右 Option 说话，同时持续记录屏幕和光标；松开后把“这个/那个”逐个对应到你当时指的位置，
// 整理成一条消息（文字 + 标注截图路径）填进 Claude 的输入框。

let claudeBundleID = "com.anthropic.claudefordesktop"
let rightOptionMask: UInt64 = 0x40          // NX_DEVICERALTKEYMASK
let rightOptionKeyCode: Int64 = 61
let maxTap: Double = 0.4                      // 右 Option 按下到松开不超过这个时间，且中间没按别的键，才算“轻点”
let maxRecord: Double = 180                   // 录完再转写，实测 160 秒约 5 秒转完；上限 3 分钟
let escKeyCode: Int64 = 53

@MainActor
final class Controller: NSObject {
    static let shared = Controller()

    private var statusItem: NSStatusItem!
    private var speech = SpeechRecorder(locale: Lang.speechLocale)
    private let grabber = ScreenGrabber()
    private var overlay: NSPanel?

    private var recording = false
    private var pressT: Double = 0
    private var samples: [CursorSample] = []
    private var frames: [Frame] = []
    private var markers: [Marker] = []
    private var dwells: [Dwell] = []        // 录音期间实时识别出的停留（附带元素描述）
    private var dwellAnchor: (t: Double, p: CGPoint)?
    private var dwellCaptured = false
    private var ticker: Timer?
    private var lastPeriodicGrab: Double = 0

    // 实时高亮 / 锁定 / 框选
    private let canvas = Canvas()
    private let probeQ = DispatchQueue(label: "pointtalk.probe", qos: .userInteractive)
    private var probeBusy = false
    private var lastProbeT: Double = 0
    private var lastProbeP = CGPoint(x: -9999, y: -9999)
    private var live: Probe?
    private var liveFailed = false
    private var levelOffset = 0
    private var levelAnchor = CGPoint.zero
    private var scrollAcc: Double = 0
    /// 每次命中测试时“当前选中的元素”，用来回溯：说“这个”那一刻、每次停留时指的是什么
    private var history: [(t: Double, p: CGPoint, info: ElementInfo?)] = []
    private var refs: [Ref] = []
    private var boxStart: CGPoint?
    private var boxNow: CGPoint?
    private var liveCommitted = 0
    private var lastCommitText = ""
    private var speechLocks = 0
    var dryRun = false     // 自测：不往 Claude 里粘贴

    // MARK: 闲置自动退出（省电）
    /// 多少分钟不用就自动退出；0 = 不自动退出
    var idleMinutes: Int {
        get { UserDefaults.standard.object(forKey: "idleMinutes") as? Int ?? 10 }
        set { UserDefaults.standard.set(newValue, forKey: "idleMinutes"); touch() }
    }
    private var lastActivity = CACurrentMediaTime()
    private var idleTimer: Timer?
    func touch() { lastActivity = CACurrentMediaTime() }

    func startIdleWatch() {
        // 每 30 秒看一眼，允许系统合并唤醒，几乎不耗电
        let t = Timer(timeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { Controller.shared.checkIdle() } }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t
    }

    func checkIdle() {
        guard idleMinutes > 0, !recording, !processing else { return }
        if CACurrentMediaTime() - lastActivity >= Double(idleMinutes * 60) {
            NSLog("PointTalk: 闲置 \(idleMinutes) 分钟，自动退出")
            NSApp.terminate(nil)
        }
    }

    var autoPaste: Bool {
        get { UserDefaults.standard.object(forKey: "autoPaste") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoPaste") }
    }

    let outRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("PointTalk/captures")

    // MARK: 识别提示词：常用词表 + 录音时屏幕上读到的文字

    static let vocabURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("PointTalk/常用词.txt")

    static func loadVocab() -> [String] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: vocabURL.path) {
            let tpl = """
            # PointTalk 常用词表 / vocabulary list：一行一个词或短语 / one word or phrase per line.
            # 适合放：产品名、项目名、英文缩写、人名、你常说但总被听错的词。以 # 开头的行会被忽略。
            # Good for product and project names, abbreviations, people's names. Lines starting with # are ignored.
            # 读音相近的会自动纠正（例如“迷你Max”→ MiniMax）；读音不像的，在等号后面写上它常被听成什么：
            # Sound-alikes are fixed automatically; for others, list what it gets heard as after "=":
            #   Obsidian = NCT, 欧比斯点
            PointTalk
            Claude
            MiniMax
            Obsidian
            小黄鸭
            抖音

            """
            try? fm.createDirectory(at: vocabURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? tpl.write(to: vocabURL, atomically: true, encoding: .utf8)
        }
        return vocabLines().map(\.word)
    }

    /// 词表每行：词  或  词 = 常被听成的说法1, 说法2
    static func vocabLines() -> [(word: String, heard: [String])] {
        let txt = (try? String(contentsOf: vocabURL, encoding: .utf8)) ?? ""
        return txt.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .compactMap { line in
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard let w = parts.first, !w.isEmpty else { return nil }
                let heard = parts.count > 1 ? parts[1].split(whereSeparator: { ",，、".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
                return (w, heard)
            }
    }
    static func aliases() -> [(word: String, heard: String)] {
        vocabLines().flatMap { l in l.heard.map { (l.word, $0) } }
    }

    /// 录音期间高亮过的元素上的文字，拆成短语，出现越多越靠前
    func screenHints() -> [String] {
        var count: [String: Int] = [:]
        var order: [String] = []
        let seps = CharacterSet(charactersIn: " /|，。,.:：;；!！?？()（）[]【】“”\"'·—…、\n\t")
        for h in history {
            guard let i = h.info else { continue }
            for s in [i.text, i.contains, i.inside, i.window].compactMap({ $0 }) {
                for piece in s.components(separatedBy: seps) {
                    let t = piece.trimmingCharacters(in: .whitespaces)
                    guard (2...16).contains(t.count), !t.allSatisfy({ $0.isNumber }), !t.hasSuffix("…") else { continue }
                    if count[t] == nil { order.append(t) }
                    count[t, default: 0] += 1
                }
            }
        }
        return order.enumerated().sorted { (count[$0.1]!, -$0.0) > (count[$1.1]!, -$1.0) }.map(\.1)
    }
    private var lastHints: [String] = []
    private var lastFixes: [String] = []

    // MARK: 启动

    func launch() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon(.idle)
        rebuildMenu()
        try? FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)

        // 依次申请权限：辅助功能（监听按键、读界面元素、自动粘贴）、麦克风、语音识别、屏幕录制
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            SpeechRecorder.requestAuth { _ in
                Task { @MainActor in
                    await self.grabber.refresh()          // 触发屏幕录制授权
                    if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
                    self.rebuildMenu()
                }
            }
        }
        installTap()
        startIdleWatch()
        Task { await SpeechRecorder.prepareVocab(Controller.loadVocab()) }
    }

    enum IconState { case idle, recording, working, error }
    func setIcon(_ s: IconState) {
        guard statusItem != nil else { return }   // 自测模式没有菜单栏图标
        let name: String
        switch s {
        case .idle: name = "cursorarrow.rays"
        case .recording: name = "record.circle.fill"
        case .working: name = "ellipsis.circle"
        case .error: name = "exclamationmark.triangle"
        }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "PointTalk")
        img?.isTemplate = (s != .recording)
        statusItem.button?.image = img
        if s == .recording { statusItem.button?.contentTintColor = .systemRed } else { statusItem.button?.contentTintColor = nil }
    }

    func rebuildMenu() {
        let m = NSMenu()
        m.addItem(withTitle: L("轻点【右 Option】开始，再点一下结束（Esc 取消）", "Tap Right Option to start, tap again to stop (Esc cancels)"), action: nil, keyEquivalent: "")
        m.addItem(withTitle: L("录音中：光标下的元素实时高亮，说“这个”自动锁定", "While recording: the element under the cursor is highlighted; saying “this” locks it"), action: nil, keyEquivalent: "")
        m.addItem(withTitle: L("⌃+滚轮 换大小层级 · ⌃+点击 锁定 · ⌃+拖动 框选", "⌃+scroll: change level · ⌃+click: lock · ⌃+drag: box select"), action: nil, keyEquivalent: "")
        m.addItem(withTitle: L("录音中按鼠标中键/侧键 = 打点（精确锚定）", "Middle/side mouse button while recording = marker"), action: nil, keyEquivalent: "")
        m.addItem(.separator())
        func perm(_ ok: Bool, _ name: String) -> NSMenuItem {
            NSMenuItem(title: (ok ? "✅ " : "⚠️ ") + name, action: #selector(openPrivacy), keyEquivalent: "")
        }
        let p1 = perm(AXIsProcessTrusted(), L("辅助功能", "Accessibility"))
        let p2 = perm(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, L("麦克风", "Microphone"))
        let p3 = perm(CGPreflightScreenCaptureAccess(), L("屏幕录制", "Screen Recording"))
        let p4 = perm(speech.onDeviceAvailable, L("中文离线识别模型", "Offline English speech model"))
        for p in [p1, p2, p3, p4] { p.target = self; m.addItem(p) }
        m.addItem(.separator())
        let ap = NSMenuItem(title: L("松开后自动填进 Claude 输入框", "Auto-fill Claude after recording"), action: #selector(toggleAutoPaste), keyEquivalent: "")
        ap.target = self; ap.state = autoPaste ? .on : .off
        m.addItem(ap)
        let lang = NSMenuItem(title: "语言 / Language", action: nil, keyEquivalent: "")
        let langMenu = NSMenu()
        for (title, en) in [("中文", false), ("English", true)] {
            let it = NSMenuItem(title: title, action: #selector(pickLanguage(_:)), keyEquivalent: "")
            it.target = self; it.tag = en ? 1 : 0; it.state = Lang.en == en ? .on : .off
            langMenu.addItem(it)
        }
        lang.submenu = langMenu
        m.addItem(lang)
        let win = NSMenuItem(title: L("打开 PointTalk 窗口（权限/用法）", "Open PointTalk window (permissions / how to use)"), action: #selector(openPrivacy), keyEquivalent: "")
        win.target = self; m.addItem(win)
        let vocab = NSMenuItem(title: L("编辑常用词表（让识别听对专有名词）", "Edit vocabulary list (helps recognize names and terms)"), action: #selector(openVocab), keyEquivalent: "")
        vocab.target = self; m.addItem(vocab)
        let open = NSMenuItem(title: L("打开记录文件夹", "Open captures folder"), action: #selector(openFolder), keyEquivalent: "")
        open.target = self; m.addItem(open)
        m.addItem(.separator())
        let q = NSMenuItem(title: L("退出 PointTalk", "Quit PointTalk"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        m.addItem(q)
        statusItem.menu = m
    }

    @objc func toggleAutoPaste() { autoPaste.toggle(); rebuildMenu() }
    @objc func pickLanguage(_ sender: NSMenuItem) { setLanguage(english: sender.tag == 1) }

    /// 切换界面和识别语言（录音中不切）
    func setLanguage(english: Bool) {
        guard !recording, !processing, english != Lang.en else { return }
        Lang.set(english: english)
        speech = SpeechRecorder(locale: Lang.speechLocale)
        Task { await SpeechRecorder.prepareVocab(Controller.loadVocab()) }
        rebuildMenu()
        StatusWindow.shared.rebuild()
    }
    @objc func openFolder() { NSWorkspace.shared.open(outRoot) }
    @objc func openVocab() { _ = Controller.loadVocab(); NSWorkspace.shared.open(Controller.vocabURL) }
    @objc func openPrivacy() { StatusWindow.shared.show() }

    // MARK: 全局按键监听（需要辅助功能权限）

    private var tap: CFMachPort?

    func installTap() {
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) |
                                (1 << CGEventType.keyDown.rawValue) |
                                (1 << CGEventType.otherMouseDown.rawValue) |
                                (1 << CGEventType.otherMouseUp.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = Controller.tapRef { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            let swallow = MainActor.assumeIsolated { Controller.shared.handle(type, event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: cb, userInfo: nil) else {
            // 还没有辅助功能权限：每 2 秒重试一次，授权后自动生效
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { self.rebuildMenu(); self.installTap() } }
            return
        }
        tap = t
        Controller.tapRef = t
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        rebuildMenu()
    }
    nonisolated(unsafe) static var tapRef: CFMachPort?
    nonisolated(unsafe) static var mouseTapRef: CFMachPort?
    private var mouseSrc: CFRunLoopSource?

    /// 只在录音时监听左键和滚轮（⌃点选、⌃框选、⌃滚轮换层级），平时不碰鼠标事件
    func installMouseTap() {
        guard Controller.mouseTapRef == nil else { return }
        let mask: CGEventMask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue) |
                                (1 << CGEventType.leftMouseDragged.rawValue) | (1 << CGEventType.scrollWheel.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = Controller.mouseTapRef { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            let swallow = MainActor.assumeIsolated { Controller.shared.handle(type, event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: cb, userInfo: nil) else { return }
        Controller.mouseTapRef = t
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        mouseSrc = src
        CGEvent.tapEnable(tap: t, enable: true)
    }

    func removeMouseTap() {
        if let t = Controller.mouseTapRef { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = mouseSrc { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        Controller.mouseTapRef = nil; mouseSrc = nil
    }

    private var optDownT: Double = 0
    private var optClean = false

    /// 返回 true 表示吞掉这个事件。
    func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        switch type {
        case .flagsChanged:
            let code = e.getIntegerValueField(.keyboardEventKeycode)
            guard code == rightOptionKeyCode else {
                optClean = false          // 期间按了别的修饰键，说明是组合键
                return false
            }
            let down = (e.flags.rawValue & rightOptionMask) != 0
            let now = CACurrentMediaTime()
            if down {
                optDownT = now; optClean = true
            } else if optClean && now - optDownT <= maxTap {
                optClean = false
                if recording { end() } else { begin() }
            }
            return false
        case .keyDown:
            optClean = false              // Option + 其他键 = 普通组合键，不触发
            if recording && e.getIntegerValueField(.keyboardEventKeycode) == escKeyCode {
                cancelRecording()
                return true
            }
            return false
        case .otherMouseDown:
            if recording {
                let p = e.location
                markers.append(Marker(t: CACurrentMediaTime(), p: p))
                flashMarker(markers.count)
                grabNow(p)
                lock(.marker, at: p)
                return true
            }
            return false
        case .otherMouseUp:
            return recording
        case .scrollWheel:
            guard recording, e.flags.contains(.maskControl) else { return false }
            var d = e.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            if d == 0 { d = Double(e.getIntegerValueField(.scrollWheelEventDeltaAxis1)) * 10 }
            scrollAcc += d
            if abs(scrollAcc) >= 12 {
                changeLevel(scrollAcc > 0 ? 1 : -1)   // 往上滚 = 选更大的一层
                scrollAcc = 0
            }
            return true
        case .leftMouseDown:
            guard recording, e.flags.contains(.maskControl) else { return false }
            boxStart = e.location; boxNow = e.location
            render()
            return true          // 吞掉，免得 ⌃点击 弹出右键菜单
        case .leftMouseDragged:
            guard boxStart != nil else { return false }
            boxNow = e.location
            render()
            return true
        case .leftMouseUp:
            guard let s = boxStart else { return false }
            let q = e.location
            boxStart = nil; boxNow = nil
            if hypot(q.x - s.x, q.y - s.y) < 6 {
                lock(.click, at: q)
            } else {
                lockBox(CGRect(x: min(s.x, q.x), y: min(s.y, q.y), width: abs(q.x - s.x), height: abs(q.y - s.y)))
            }
            return true
        default:
            return false
        }
    }

    // MARK: 一次录制

    private var processing = false

    func begin() {
        if processing { toast(L("还在处理上一条，稍等", "Still processing the last one, one moment")); return }
        touch()
        recording = true
        pressT = CACurrentMediaTime()
        samples = []; frames = []; markers = []; dwells = []
        dwellAnchor = nil; dwellCaptured = false; lastPeriodicGrab = 0
        live = nil; liveFailed = false; levelOffset = 0; scrollAcc = 0; history = []; refs = []
        boxStart = nil; boxNow = nil; liveCommitted = 0; lastCommitText = ""; speechLocks = 0; lastProbeT = 0
        speech.liveHints = Controller.loadVocab()
        let vocabNow = speech.liveHints
        Task { await SpeechRecorder.prepareVocab(vocabNow) }   // 词表改过才会重新编译
        speech.onLive = { text, segEnd in MainActor.assumeIsolated { Controller.shared.onLiveText(text, segEnd) } }
        do {
            try speech.start()
        } catch {
            recording = false
            notify(L("无法开始录音", "Couldn't start recording"), error.localizedDescription)
            setIcon(.error)
            return
        }
        setIcon(.recording)
        showOverlay()
        canvas.show()
        installMouseTap()
        toast(L("录音中 · 说“这个”自动锁定 · ⌃滚轮换大小 · ⌃点/⌃拖 选定 · 再点右 Option 结束",
                "Recording · say “this” to lock · ⌃scroll: level · ⌃click/⌃drag: select · tap Right Option to stop"), seconds: 3)
        Task { await grabber.refresh() }
        tick()
        // 录音时每秒 30 次记录光标（足够判断停留，比 60 次省一半）
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { Controller.shared.tick() }
        }
    }

    func tick() {
        guard recording else { return }
        let now = CACurrentMediaTime()
        if now - pressT >= maxRecord {
            toast(String(format: L("已到 %d 分钟上限，自动结束", "Reached the %d-minute limit, stopping"), Int(maxRecord / 60)), seconds: nil)
            end()
            return
        }
        let p = CGEvent(source: nil)?.location ?? .zero
        samples.append(CursorSample(t: now, p: p))
        moveOverlay(p)

        // 停留检测：停住 0.3 秒就截一张图并读光标下的元素
        if let a = dwellAnchor, hypot(a.p.x - p.x, a.p.y - p.y) <= 8 {
            if !dwellCaptured && now - a.t >= 0.3 {
                dwellCaptured = true
                grabNow(a.p)
                dwells.append(Dwell(start: a.t, end: now, p: a.p, element: nil))
            }
        } else {
            dwellAnchor = (now, p); dwellCaptured = false
        }
        // 平时每秒补一张，保证任何时刻都有画面
        if now - lastPeriodicGrab >= 1.0 { lastPeriodicGrab = now; grabNow(p) }
        // 每秒最多 10 次读光标下的元素（光标不动就半秒一次）
        if !probeBusy && now - lastProbeT >= 0.1 && (hypot(p.x - lastProbeP.x, p.y - lastProbeP.y) > 2 || now - lastProbeT > 0.5) {
            startProbe(p, now)
        }
    }

    // MARK: 实时高亮

    func startProbe(_ p: CGPoint, _ t: Double) {
        probeBusy = true; lastProbeT = t; lastProbeP = p
        probeQ.async {
            let pr = AXProbe.probe(at: p)
            DispatchQueue.main.async { MainActor.assumeIsolated { Controller.shared.probeDone(pr, p, t) } }
        }
    }

    func probeDone(_ pr: Probe?, _ p: CGPoint, _ t: Double) {
        probeBusy = false
        guard recording else { return }
        if hypot(p.x - levelAnchor.x, p.y - levelAnchor.y) > 40 { levelOffset = 0 }
        live = pr
        liveFailed = pr == nil
        history.append((t, p, pr?.pick(levelOffset)?.info))
        if history.count > 4000 { history.removeFirst(1000) }
        render()
    }

    func changeLevel(_ d: Int) {
        guard let pr = live, let cur = pr.pick(levelOffset) else { return }
        let next = min(max(cur.idx + d, 0), pr.chain.count - 1)
        levelOffset = next - pr.defaultIdx
        levelAnchor = CGEvent(source: nil)?.location ?? pr.p
        if let h = history.last { history.append((CACurrentMediaTime(), h.p, pr.pick(levelOffset)?.info)) }
        render()
    }

    static let circled = ["①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩", "⑪", "⑫", "⑬", "⑭", "⑮", "⑯", "⑰", "⑱", "⑲", "⑳"]
    static func tag(_ i: Int) -> String { i < circled.count ? circled[i] : "(\(i + 1))" }

    func render() {
        var items: [Canvas.Item] = []
        for (i, r) in refs.enumerated() {
            let rect = r.rect ?? CGRect(x: r.p.x - 14, y: r.p.y - 14, width: 28, height: 28)
            let text = r.kind == .box ? L("框选", "box") : (r.info?.label ?? "")
            items.append(Canvas.Item(rect: rect, label: Controller.tag(i) + " " + text, style: .locked))
        }
        if let s = boxStart, let q = boxNow {
            items.append(Canvas.Item(rect: CGRect(x: min(s.x, q.x), y: min(s.y, q.y), width: abs(q.x - s.x), height: abs(q.y - s.y)),
                                     label: L("框选", "box"), style: .drag))
        } else if let pr = live, let sel = pr.pick(levelOffset) {
            let lv = pr.chain.count > 1 ? "  " + L("⌃滚轮", "⌃scroll") + " \(sel.idx + 1)/\(pr.chain.count)" : ""
            items.append(Canvas.Item(rect: sel.info.frame, label: sel.info.label + lv, style: .live))
        } else if liveFailed {
            let p = lastProbeP
            items.append(Canvas.Item(rect: CGRect(x: p.x - 20, y: p.y - 20, width: 40, height: 40),
                                     label: L("无法识别元素，将附截图", "No element found, will attach a screenshot"), style: .unknown))
        }
        canvas.set(items)
    }

    // MARK: 锁定

    /// 把某一时刻选中的元素锁定成一个编号
    func lock(_ kind: Ref.Kind, at p: CGPoint, t: Double = CACurrentMediaTime()) {
        var info: ElementInfo?
        if kind == .speech {
            // 识别有延迟：取说出这个词前一点点时选中的元素
            info = history.last(where: { $0.t <= t })?.info ?? history.last?.info
        } else if let pr = live, hypot(pr.p.x - p.x, pr.p.y - p.y) < 12 {
            info = pr.pick(levelOffset)?.info
        }
        let at = (kind == .speech ? history.last(where: { $0.t <= t })?.p : nil) ?? p
        refs.append(Ref(kind: kind, t: t, p: at, rect: info?.frame, info: info))
        if info == nil && kind != .speech {
            // 当前高亮的不是这里（例如刚移过来），补读一次
            let idx = refs.count - 1
            probeQ.async {
                let pr = AXProbe.probe(at: p)
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    let c = Controller.shared
                    guard idx < c.refs.count, let sel = pr?.pick(0)?.info else { return }
                    c.refs[idx].info = sel; c.refs[idx].rect = sel.frame; c.render()
                } }
            }
        }
        grabNow(at)
        render()
    }

    func lockBox(_ r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY)
        refs.append(Ref(kind: .box, t: CACurrentMediaTime(), p: c, rect: r, info: nil))
        let idx = refs.count - 1
        probeQ.async {
            let pr = AXProbe.probe(at: c)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let ctl = Controller.shared
                if idx < ctl.refs.count { ctl.refs[idx].info = pr?.pick(0)?.info }
            } }
        }
        grabNow(c)
        render()
    }

    /// 实时识别每出现一个新的“这个/那个”，就锁定当时指着的元素
    func onLiveText(_ text: String, _ segEnd: Bool) {
        guard recording else { return }
        let n = Align.countDeictics(text)
        while speechLocks < liveCommitted + n {
            speechLocks += 1
            lock(.speech, at: CGEvent(source: nil)?.location ?? .zero, t: CACurrentMediaTime() - 0.5)
        }
        if segEnd && text != lastCommitText {
            liveCommitted += n
            lastCommitText = text
        }
    }

    func grabNow(_ p: CGPoint) {
        let t = CACurrentMediaTime()
        Task { @MainActor in
            if let f = await grabber.grab(at: p, t: t) { self.frames.append(f) }
        }
    }

    func cancelRecording() {
        guard recording else { return }
        recording = false
        ticker?.invalidate(); ticker = nil
        hideOverlay()
        removeMouseTap(); canvas.hide(); boxStart = nil
        speech.cancel()
        setIcon(.idle)
        toast(L("已取消", "Cancelled"))
    }

    func end() {
        guard recording else { return }
        recording = false
        ticker?.invalidate(); ticker = nil
        hideOverlay()
        removeMouseTap(); canvas.hide(); boxStart = nil
        setIcon(.working)
        toast(L("处理中…", "Processing…"), seconds: nil)
        processing = true
        let releaseT = CACurrentMediaTime()
        var hints = Controller.loadVocab()
        for h in screenHints() where !hints.contains(h) { hints.append(h) }
        lastHints = Array(hints.prefix(100))
        speech.stop(hints: lastHints) { result in
            MainActor.assumeIsolated {
                switch result {
                case .failure(let e):
                    Controller.shared.processing = false
                    Controller.shared.setIcon(.error)
                    Controller.shared.notify(L("没听清", "Didn't catch that"), e.localizedDescription)
                case .success(let (raw, words)):
                    let (text, fixes) = Corrector.fix(raw, hints: Controller.shared.lastHints, aliases: Controller.aliases())
                    Controller.shared.lastFixes = fixes
                    // 等最后一张截图落地
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        MainActor.assumeIsolated { Controller.shared.compose(text: text, words: words, releaseT: releaseT) }
                    }
                }
            }
        }
    }

    // MARK: 整理输出

    func compose(text: String, words: [Word], releaseT: Double) {
        // 用完整轨迹重新算停留，再从实时读到的元素里找每次停留时指的是什么
        var full = Align.dwells(samples)
        for i in full.indices {
            let d = full[i]
            let near = history.filter { $0.t >= d.start - 0.05 && $0.t <= d.end + 0.05 && hypot($0.p.x - d.p.x, $0.p.y - d.p.y) < 12 }
            full[i].info = (near.last { $0.info != nil } ?? near.last)?.info
            full[i].element = full[i].info?.summary
        }
        let deictics = Align.findDeictics(words)

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let dir = outRoot.appendingPathComponent(fmt.string(from: Date()))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let a = speech.lastAudioURL { try? FileManager.default.moveItem(at: a, to: dir.appendingPathComponent("audio.caf")) }

        // 没听到话：不往 Claude 里填，直接告诉用户原因
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if spoken.isEmpty {
            processing = false
            setIcon(.idle)
            let level = speech.peak
            try? "peak=\(level)\n".write(to: dir.appendingPathComponent("words.txt"), atomically: true, encoding: .utf8)
            if level < 0.003 {
                notify(L("没有录到声音", "No sound recorded"), Lang.en
                    ? "The microphone picked up almost silence (peak level \(String(format: "%.4f", level))).\nCheck that Microphone shows ✅ in the PointTalk window; if it does, check the input device and level in System Settings → Sound → Input."
                    : "麦克风收到的几乎是静音（音量峰值 \(String(format: "%.4f", level))）。\n请到 PointTalk 窗口确认“麦克风”是 ✅；如果已经是 ✅，到 系统设置 → 声音 → 输入 看看输入音量和设备。")
            } else {
                notify(L("没识别出文字", "No text recognized"), Lang.en
                    ? "Sound was recorded (peak level \(String(format: "%.3f", level))), but offline recognition produced no text. Try speaking more clearly or closer to the microphone. The recording is saved in:\n\(dir.path)"
                    : "录到了声音（音量峰值 \(String(format: "%.3f", level))），但离线识别没转出文字。可以说得再清楚、离麦克风近一点再试；录音已保存在：\n\(dir.path)")
            }
            return
        }

        let visual = Align.visualIntent(text)
        let letters = ["a", "b", "c", "d"]
        var annotatedText = text
        var searchFrom = annotatedText.startIndex
        var shotCache: [String: (full: String, zoom: String?)] = [:]
        var imageCount = 0

        /// 存一张标注图（整屏 + 放大），返回路径
        func shot(_ p: CGPoint, _ t: Double, _ rect: CGRect?, name: String, label: String) -> (full: String, zoom: String?)? {
            let key = "\(Int(p.x))_\(Int(p.y))_\(Int(t * 5))_\(Int(rect?.width ?? 0))"
            if let s = shotCache[key] { return s }
            let probe = Anchor(deictic: nil, p: p, t: t, source: "", element: nil)
            guard let f = Align.frameFor(probe, frames), let ann = Annotator.annotate(f, p, label: label, rect: rect) else { return nil }
            let fullURL = dir.appendingPathComponent("\(name).png")
            _ = Annotator.savePNG(ann, fullURL)
            var z: String?
            if let zi = Annotator.zoom(ann, f, p, rect: rect) {
                let zu = dir.appendingPathComponent("\(name)-zoom.png")
                if Annotator.savePNG(zi, zu) { z = zu.path }
            }
            shotCache[key] = (fullURL.path, z)
            return (fullURL.path, z)
        }
        /// 本机识别一块区域里的文字
        func ocr(_ r: CGRect, _ t: Double) -> String? {
            let probe = Anchor(deictic: nil, p: CGPoint(x: r.midX, y: r.midY), t: t, source: "", element: nil)
            guard let f = Align.frameFor(probe, frames), let img = OCR.crop(f, r) else { return nil }
            return OCR.text(img)
        }
        /// 指代词所在的那一小句（按标点切）
        func clause(around tag: String) -> String {
            guard let r = annotatedText.range(of: tag) else { return "" }
            let stops: Set<Character> = ["，", "。", "？", "！", ",", ".", "?", "!", "；", ";"]
            var lo = r.lowerBound, hi = r.upperBound
            while lo > annotatedText.startIndex, !stops.contains(annotatedText[annotatedText.index(before: lo)]) { lo = annotatedText.index(before: lo) }
            while hi < annotatedText.endIndex, !stops.contains(annotatedText[hi]) { hi = annotatedText.index(after: hi) }
            return String(annotatedText[lo..<hi]).replacingOccurrences(of: #"[①-⑳]"#, with: "", options: .regularExpression)
        }
        /// 一个锁定（或停留）的目标 → 结构化字段；信息不够或和外观有关时附图
        func target(_ r: Ref, name: String, label: String) -> [(String, J?)] {
            var kv: [(String, J?)] = [("basis", .s(r.kind.label))]
            if r.kind == .box {
                kv.append(("box", J.rect(r.rect)))
                let words = r.rect.flatMap { ocr($0, r.t) }
                kv.append(("boxText", J.str(words)))
                kv.append(("under", J.element(r.info)))
                let weak = words == nil && !(r.info?.hasText ?? false)
                kv.append(("confidence", .s(weak ? L("中", "medium") : L("高", "high"))))
                if visual || weak, let s = shot(r.p, r.t, r.rect, name: name, label: label) {
                    imageCount += 1; kv.append(("image", J.str(s.zoom ?? s.full)))
                }
                return kv
            }
            kv.append(("target", J.element(r.info)))
            var nearby: String?
            if let i = r.info, !i.hasText { nearby = ocr(i.frame.insetBy(dx: -30, dy: -20), r.t) }
            kv.append(("nearbyText", J.str(nearby)))
            let generic = ["AXGroup", "AXWebArea", "AXScrollArea", "AXWindow", "AXUnknown", "AXSplitGroup", "AXLayoutArea"]
            // 整个窗口/网页/大容器：有标题也说明不了指的是哪一块
            let weak = r.info == nil || (!(r.info!.hasText) && nearby == nil) || generic.contains(r.info!.role)
            let conf = r.info == nil ? L("低", "low") : (weak ? L("中", "medium") : (r.explicit ? L("高", "high") : L("较高", "fairly high")))
            kv.append(("confidence", .s(conf)))
            if visual || weak || r.info == nil, let s = shot(r.p, r.t, r.info?.frame, name: name, label: label) {
                imageCount += 1; kv.append(("image", J.str(s.zoom ?? s.full)))
            }
            return kv
        }

        // 给每个指代词配上锁定：先配手动选的（⌃点/⌃框/中键），再配说话时自动锁定的
        let explicit = refs.filter(\.explicit)
        let auto = refs.filter { !$0.explicit }
        var usedE = Set<Int>(), usedA = Set<Int>()
        func pick(_ list: [Ref], _ used: inout Set<Int>, _ i: Int, _ d: Deictic, window: Double) -> Int? {
            if list.count == deictics.count, !used.contains(i) { return i }
            var best: Int?
            for (k, r) in list.enumerated() where !used.contains(k) && abs(r.t - d.t) <= window {
                if best == nil || abs(r.t - d.t) < abs(list[best!].t - d.t) { best = k }
            }
            return best
        }

        var items: [J] = []
        for (i, d) in deictics.enumerated() {
            let tag = Controller.tag(i)
            if let r = annotatedText.range(of: d.word, options: .caseInsensitive, range: searchFrom..<annotatedText.endIndex) {
                let original = String(annotatedText[r])
                annotatedText.replaceSubrange(r, with: original + tag)
                searchFrom = annotatedText.index(r.lowerBound, offsetBy: original.count + tag.count)
            }
            var kv: [(String, J?)] = [("n", .s(tag)), ("said", .s(d.word)), ("at", .s(String(format: "%.1fs", d.t - pressT))),
                                      ("clause", .s(clause(around: tag)))]
            var ref: Ref?
            if let k = pick(explicit, &usedE, i, d, window: 3.0) { usedE.insert(k); ref = explicit[k] }
            else if let k = pick(auto, &usedA, i, d, window: 2.5) { usedA.insert(k); ref = auto[k] }
            if let ref {
                kv += target(ref, name: "\(i + 1)", label: tag)
            } else {
                // 没锁定上：列出前后停过的位置，交给 AI 判断
                let cands = Align.candidates(for: d, markers: [], dwells: full, samples: samples)
                var cs: [J] = []
                for (k, c) in cands.enumerated() {
                    let letter = k < letters.count ? letters[k] : "\(k + 1)"
                    let info = full.first { abs($0.p.x - c.p.x) < 1 && abs($0.p.y - c.p.y) < 1 }?.info
                    var ckv: [(String, J?)] = [("id", .s(letter)), ("when", .s(c.relation)), ("target", J.element(info))]
                    if visual || info == nil || cands.count > 1, let s = shot(c.p, c.t, info?.frame, name: "\(i + 1)\(letter)", label: "\(tag)\(letter)") {
                        imageCount += 1; ckv.append(("image", J.str(s.zoom ?? s.full)))
                    }
                    cs.append(.o(ckv))
                }
                kv.append(("basis", .s(L("没锁定，按光标停留推测", "not locked; inferred from where the cursor rested"))))
                kv.append(("confidence", .s(cands.count == 1 ? L("中", "medium") : L("低", "low"))))
                kv.append(("candidates", .a(cs)))
            }
            items.append(.o(kv))
        }
        // 手动选了但没配上指代词的，也列出来
        var extra = deictics.count
        for (k, r) in explicit.enumerated() where !usedE.contains(k) {
            let tag = Controller.tag(extra); extra += 1
            items.append(.o([("n", .s(tag)), ("said", nil), ("at", .s(String(format: "%.1fs", r.t - pressT)))] + target(r, name: "\(extra)", label: tag)))
        }
        // 既没说“这个”也没手动选：给出停留最久的地方
        if items.isEmpty, let d = full.max(by: { ($0.end - $0.start) < ($1.end - $1.start) }) {
            let r = Ref(kind: .speech, t: (d.start + d.end) / 2, p: d.p, rect: d.info?.frame, info: d.info)
            var kv = target(r, name: "1", label: "①")
            kv[0] = ("basis", .s(L("整段话里光标停留最久处", "where the cursor rested longest")))
            items.append(.o([("n", .s("①"))] + kv))
        }

        _ = saveProcessShots(dir: dir, dwells: full, words: words)

        var msg = L("【语音+指点】", "[Voice + pointing] ") + "\(annotatedText)\n"
        if !items.isEmpty {
            msg += L("\n编号对应的界面元素（rect 是屏幕坐标 x,y,宽,高；basis 是怎么确定的）：\n",
                     "\nUI elements for each number (rect = screen x, y, width, height; basis = how it was determined):\n") + "```json\n"
            msg += items.map(\.text).joined(separator: "\n") + "\n```\n"
            if imageCount > 0 {
                msg += visual ? L("这次说的和外观有关，带 image 的条目附了标注图（红框是我指的元素），请先看图。\n",
                                "This is about appearance: entries with image have an annotated screenshot (the red box is what I pointed at). Please look at it first.\n")
                              : L("带 image 的条目元素信息不足，请看图（红框/红圈是我指的位置）。\n",
                                "Entries with image lack element info; please look at the screenshot (the red box/circle is where I pointed).\n")
            }
            msg += L("请结合原话判断每个编号实际指的是什么；拿不准就直接问我。", "Use what I said to work out what each number refers to; if you're unsure, just ask me.")
        }
        msg += L("\n（全部截图和过程记录在 \(dir.path)，一般用不到）", "\n(All screenshots and the full record are in \(dir.path); usually not needed.)")
        try? msg.write(to: dir.appendingPathComponent("message.md"), atomically: true, encoding: .utf8)
        try? ("[\n" + items.map(\.text).joined(separator: ",\n") + "\n]\n").write(to: dir.appendingPathComponent("refs.json"), atomically: true, encoding: .utf8)
        // 调试用：保存原始数据，方便以后调对齐参数
        let raw = words.map { "\(String(format: "%.2f", $0.t - pressT))s +\(String(format: "%.2f", $0.duration)) \($0.text)" }.joined(separator: "\n")
        try? raw.write(to: dir.appendingPathComponent("words.txt"), atomically: true, encoding: .utf8)
        try? ("# 纠正\n" + lastFixes.joined(separator: "\n") + "\n# 提示词\n" + lastHints.joined(separator: "\n"))
            .write(to: dir.appendingPathComponent("hints.txt"), atomically: true, encoding: .utf8)
        var trail = "# t(s) x y\n"
        var lastT = -1.0
        for s in samples where s.t - lastT >= 0.1 { trail += String(format: "%.2f %d %d\n", s.t - pressT, Int(s.p.x), Int(s.p.y)); lastT = s.t }
        trail += "# dwells: start end x y element\n"
        for d in full { trail += String(format: "%.2f %.2f %d %d ", d.start - pressT, d.end - pressT, Int(d.p.x), Int(d.p.y)) + (d.element ?? "") + "\n" }
        trail += "# markers\n"
        for m in markers { trail += String(format: "%.2f %d %d\n", m.t - pressT, Int(m.p.x), Int(m.p.y)) }
        trail += "# refs: t kind x y element\n"
        for r in refs { trail += String(format: "%.2f %@ %d %d ", r.t - pressT, r.kind.label, Int(r.p.x), Int(r.p.y)) + (r.info?.summary ?? "-") + "\n" }
        try? trail.write(to: dir.appendingPathComponent("cursor.txt"), atomically: true, encoding: .utf8)

        processing = false
        touch()
        lastMessageDir = dir
        deliver(msg)
        setIcon(.idle)
    }
    var lastMessageDir: URL?

    /// 过程截图：光标每停住一次存一张（标出光标），并写一个索引：时间、位置、光标下的元素、那时正在说的话。
    func saveProcessShots(dir: URL, dwells: [Dwell], words: [Word]) -> Int {
        // 合并“几乎原地”的相邻停留，免得一处存好几张；最多 60 张
        var picked: [Dwell] = []
        for d in dwells where d.end - d.start >= 0.3 {
            if let last = picked.last, hypot(last.p.x - d.p.x, last.p.y - d.p.y) < 20 { continue }
            picked.append(d)
        }
        if picked.count > 60 {
            picked = Array(picked.sorted { ($0.end - $0.start) > ($1.end - $1.start) }.prefix(60)).sorted { $0.start < $1.start }
        }
        guard !picked.isEmpty else { return 0 }
        let pdir = dir.appendingPathComponent("过程")
        try? FileManager.default.createDirectory(at: pdir, withIntermediateDirectories: true)
        var index = L("# 序号  时间段(秒)  光标位置  [控件信息：系统辅助功能读到的，常不准，仅供排查]\n#   那段时间说的话\n\n",
                      "# no.  time (s)  cursor  [element read via accessibility, for debugging]\n#   what was said then\n\n")
        var n = 0
        for d in picked {
            let mid = (d.start + d.end) / 2
            let a = Anchor(deictic: nil, p: d.p, t: min(d.start + 0.35, mid), source: "", element: d.element)
            guard let f = Align.frameFor(a, frames) else { continue }
            n += 1
            let t0 = d.start - pressT, t1 = d.end - pressT
            let name = String(format: "%02d_%05.1fs.png", n, t0)
            if let img = Annotator.annotate(f, d.p, label: String(format: "%.1fs", t0)) {
                _ = Annotator.savePNG(img, pdir.appendingPathComponent(name))
            }
            // 停留期间（前后各放宽 0.5 秒）说的词
            let said = words.filter { $0.t + $0.duration >= d.start - 0.5 && $0.t <= d.end + 0.5 }.map(\.text).joined()
            index += String(format: "%02d  %.1f–%.1fs  (%d, %d)  ", n, t0, t1, Int(d.p.x), Int(d.p.y)) + L("[控件：", "[element: ") + (d.element ?? "-") + "]\n"
            index += L("    说：", "    said: ") + (said.isEmpty ? L("（没说话）", "(nothing)") : said) + L("\n    图：", "\n    image: ") + "\(name)\n\n"
        }
        try? index.write(to: pdir.appendingPathComponent("index.txt"), atomically: true, encoding: .utf8)
        return n
    }

    func deliver(_ msg: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(msg, forType: .string)
        guard autoPaste, !dryRun else {
            toast(L("已复制到剪贴板", "Copied to clipboard"))
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeBundleID) else {
            toast(L("找不到 Claude，已复制到剪贴板", "Claude not found; copied to clipboard"), seconds: 3)
            return
        }
        // 新版 macOS 不让后台程序直接把别的 App 切到前台，要走“打开应用”这条路
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in }
        waitForClaudeThenPaste(deadline: CACurrentMediaTime() + 3)
    }

    /// 等 Claude 真的到前台再粘贴，免得粘到别的程序里。
    func waitForClaudeThenPaste(deadline: Double) {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == claudeBundleID {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                let src = CGEventSource(stateID: .combinedSessionState)
                let vDown = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)   // V
                let vUp = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
                vDown?.flags = .maskCommand; vUp?.flags = .maskCommand
                vDown?.post(tap: .cghidEventTap); vUp?.post(tap: .cghidEventTap)
                MainActor.assumeIsolated { Controller.shared.toast(L("已填入 Claude，确认后按回车发送", "Pasted into Claude; press Return to send"), seconds: 2.5) }
            }
            return
        }
        if CACurrentMediaTime() > deadline {
            toast(L("没能切到 Claude，消息已在剪贴板，请手动 ⌘V", "Couldn't switch to Claude; the message is on the clipboard, press ⌘V"), seconds: 4)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            MainActor.assumeIsolated { Controller.shared.waitForClaudeThenPaste(deadline: deadline) }
        }
    }

    func notify(_ title: String, _ body: String) {
        NSLog("PointTalk: \(title) — \(body)")
        toastPanel?.orderOut(nil)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = body
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
        setIcon(.idle)
    }

    // MARK: 自测：PointTalk --demo x y "把这个改成蓝色" [box w h] —— 不用麦克风，模拟一次录音并生成消息
    func runDemo(_ p: CGPoint, _ said: String, box: CGSize?, out: String) {
        dryRun = true
        recording = true
        pressT = CACurrentMediaTime()
        samples = (0..<45).map { CursorSample(t: pressT + Double($0) / 30, p: p) }
        Task { @MainActor in
            await grabber.refresh()
            if let f = await grabber.grab(at: p, t: pressT + 0.5) { frames.append(f) }
            let pr = await withCheckedContinuation { c in probeQ.async { c.resume(returning: AXProbe.probe(at: p)) } }
            live = pr
            history.append((pressT + 0.4, p, pr?.pick(0)?.info))
            if let box {
                lockBox(CGRect(x: p.x - box.width / 2, y: p.y - box.height / 2, width: box.width, height: box.height))
                try? await Task.sleep(nanoseconds: 600_000_000)
            } else {
                lock(.speech, at: p, t: pressT + 0.6)
            }
            recording = false
            canvas.hide()
            let words = [Word(text: said, t: pressT + 0.5, duration: 1.2)]
            compose(text: said, words: words, releaseT: pressT + 1.5)
            var chain = "chain:\n"
            for (i, e) in (pr?.chain ?? []).enumerated() { chain += "  \(i)\(i == pr?.defaultIdx ? "*" : " ") \(e.summary) \(e.frame)\n" }
            let msg = (try? String(contentsOf: lastMessageDir!.appendingPathComponent("message.md"), encoding: .utf8)) ?? "-"
            try? (chain + "\n" + msg).write(toFile: out, atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    // MARK: 跟随光标的小红点（提示正在录音；不会被截进图里）

    func showOverlay() {
        if overlay == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 16, height: 16), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .screenSaver
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let v = NSView(frame: p.contentView!.bounds)
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.systemRed.cgColor
            v.layer?.cornerRadius = 8
            v.layer?.borderColor = NSColor.white.cgColor
            v.layer?.borderWidth = 2
            p.contentView = v
            overlay = p
        }
        overlay?.orderFrontRegardless()
    }

    func moveOverlay(_ cg: CGPoint) {
        guard let o = overlay, let primary = NSScreen.screens.first else { return }
        // CG 坐标（左上原点）→ AppKit 坐标（左下原点），放在光标右下方
        let x = cg.x + 14, y = primary.frame.height - cg.y - 30
        o.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func hideOverlay() { overlay?.orderOut(nil) }

    // 光标旁的文字提示（菜单栏图标看不见时也知道进度）
    private var toastPanel: NSPanel?
    private var toastToken = 0
    func toast(_ text: String, seconds: Double? = 1.8) {
        if toastPanel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 28), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.level = .screenSaver
            p.ignoresMouseEvents = true; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let l = NSTextField(labelWithString: "")
            l.font = .boldSystemFont(ofSize: 13); l.textColor = .white
            l.wantsLayer = true; l.drawsBackground = true
            l.backgroundColor = NSColor.black.withAlphaComponent(0.8)
            l.layer?.cornerRadius = 6
            l.alignment = .center
            p.contentView = l
            toastPanel = p
        }
        guard let p = toastPanel, let l = p.contentView as? NSTextField, let primary = NSScreen.screens.first else { return }
        l.stringValue = "  " + text + "  "
        let w = l.intrinsicContentSize.width + 8
        let cg = CGEvent(source: nil)?.location ?? .zero
        p.setFrame(NSRect(x: cg.x + 16, y: primary.frame.height - cg.y - 44, width: w, height: 26), display: true)
        p.orderFrontRegardless()
        toastToken += 1
        let token = toastToken
        if let s = seconds {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) {
                MainActor.assumeIsolated { if Controller.shared.toastToken == token { Controller.shared.toastPanel?.orderOut(nil) } }
            }
        }
    }

    func flashMarker(_ n: Int) {
        guard let v = overlay?.contentView?.layer else { return }
        v.backgroundColor = NSColor.systemYellow.cgColor
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { v.backgroundColor = NSColor.systemRed.cgColor }
    }
}

// MARK: 自测模式：PointTalk --selftest 音频文件 输出文件
// 识别音频、打印每个词的时间点，并用一条假的光标轨迹验证对齐逻辑。

func selfTest(_ audio: String, _ out: String) {
    let rec = SpeechRecorder(locale: "zh-CN")
    var report = "on-device 可用: \(rec.onDeviceAvailable)\n"
    SpeechRecorder.requestAuth { ok in
        report += "语音识别授权: \(ok)\n"
        guard ok else { try? report.write(toFile: out, atomically: true, encoding: .utf8); exit(1) }
        var hints = MainActor.assumeIsolated { Controller.loadVocab() }
        if let k = CommandLine.arguments.firstIndex(of: "hints"), CommandLine.arguments.count > k + 1 {
            hints += CommandLine.arguments[k + 1].split(separator: ",").map(String.init)
        }
        if CommandLine.arguments.contains("nohints") { hints = [] }
        report += "提示词: \(hints.joined(separator: "、"))\n"
        Task {
        let t0 = CACurrentMediaTime()
        await SpeechRecorder.prepareVocab(hints)
        report += String(format: "词表模型: %@（%.1fs）\n", SpeechRecorder.vocabModel == nil ? "无" : "已加载", CACurrentMediaTime() - t0)
        rec.recognizeFile(URL(fileURLWithPath: audio), hints: hints) { result in
            switch result {
            case .failure(let e):
                report += "识别失败: \(e.localizedDescription)\n"
            case .success(let (text, words)):
                let fixed = MainActor.assumeIsolated { Corrector.fix(text, hints: hints, aliases: CommandLine.arguments.contains("nohints") ? [] : Controller.aliases()) }
                report += "原文: \(text)\n纠正后: \(fixed.0)\n纠正: \(fixed.1.joined(separator: "；"))\n逐词:\n"
                for w in words { report += String(format: "  %.2fs +%.2f  %@\n", w.t, w.duration, w.text) }
                let ds = Align.findDeictics(words)
                report += "指代词:\n"
                for d in ds { report += String(format: "  %@ @ %.2fs\n", d.word, d.t) }
                // 假轨迹：每个指代词前 0.4s 到后 0.3s 停在 (100*(i+1), 200)，中间在移动
                var samples: [CursorSample] = []
                var t = 0.0
                let end = (words.last.map { $0.t + $0.duration } ?? 5) + 0.5
                while t < end {
                    var p = CGPoint(x: 50 + t * 300, y: 500)
                    for (i, d) in ds.enumerated() where t >= d.t - 0.4 && t <= d.t + 0.3 { p = CGPoint(x: 100 * Double(i + 1), y: 200) }
                    samples.append(CursorSample(t: t, p: p)); t += 1.0 / 60
                }
                let anchors = Align.resolve(deictics: ds, markers: [], dwells: Align.dwells(samples), samples: samples,
                                            speechStart: 0, speechEnd: end)
                report += "对齐结果（期望第 i 个落在 x=100*i, y=200）:\n"
                for a in anchors { report += "  \(a.deictic?.word ?? "-") → (\(Int(a.p.x)), \(Int(a.p.y))) [\(a.source)]\n" }
            }
            try? report.write(toFile: out, atomically: true, encoding: .utf8)
            exit(0)
        }
        }
    }
}

// 复盘模式：PointTalk --replay 记录文件夹  —— 用保存的光标轨迹和逐词时间重算候选，打印到标准输出
func replay(_ dirPath: String) {
    let dir = URL(fileURLWithPath: dirPath)
    guard let wtxt = try? String(contentsOf: dir.appendingPathComponent("words.txt"), encoding: .utf8),
          let ctxt = try? String(contentsOf: dir.appendingPathComponent("cursor.txt"), encoding: .utf8) else {
        print("缺少 words.txt 或 cursor.txt"); exit(1)
    }
    var words: [Word] = []
    for l in wtxt.split(separator: "\n") {
        let parts = l.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count == 3, let t = Double(parts[0].dropLast()), let du = Double(parts[1].dropFirst()) else { continue }
        words.append(Word(text: parts[2], t: t, duration: du))
    }
    var samples: [CursorSample] = []
    var dwellsWithEl: [Dwell] = []
    var section = 0
    for l in ctxt.split(separator: "\n", omittingEmptySubsequences: true) {
        if l.hasPrefix("# dwells") { section = 1; continue }
        if l.hasPrefix("# markers") { section = 2; continue }
        if l.hasPrefix("#") { continue }
        let p = l.split(separator: " ", maxSplits: 4).map(String.init)
        if section == 0, p.count >= 3, let t = Double(p[0]), let x = Double(p[1]), let y = Double(p[2]) {
            samples.append(CursorSample(t: t, p: CGPoint(x: x, y: y)))
        } else if section == 1, p.count >= 4, let s = Double(p[0]), let e = Double(p[1]), let x = Double(p[2]), let y = Double(p[3]) {
            dwellsWithEl.append(Dwell(start: s, end: e, p: CGPoint(x: x, y: y), element: p.count > 4 ? p[4] : nil))
        }
    }
    let ds = Align.findDeictics(words)
    for (i, d) in ds.enumerated() {
        print(String(format: "%d「%@」@%.1fs", i + 1, d.word, d.t))
        for c in Align.candidates(for: d, markers: [], dwells: dwellsWithEl, samples: samples) {
            print("   - \(c.relation) (\(Int(c.p.x)), \(Int(c.p.y)))｜\(String((c.element ?? "-").prefix(30)))")
        }
    }
    exit(0)
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--replay"), args.count > i + 1 { replay(args[i + 1]) }
let app = NSApplication.shared
if let i = args.firstIndex(of: "--demo"), args.count > i + 4, let x = Double(args[i + 1]), let y = Double(args[i + 2]) {
    app.setActivationPolicy(.accessory)
    var box: CGSize?
    if let b = args.firstIndex(of: "box"), args.count > b + 2, let w = Double(args[b + 1]), let h = Double(args[b + 2]) { box = CGSize(width: w, height: h) }
    let out = args[i + 4]
    if let k = args.firstIndex(of: "pid"), args.count > k + 1, let pid = Int32(args[k + 1]) { AXProbe.forcePid = pid }
    MainActor.assumeIsolated { Controller.shared.runDemo(CGPoint(x: x, y: y), args[i + 3], box: box, out: out) }
    app.run()
} else if let i = args.firstIndex(of: "--selftest"), args.count > i + 2 {
    app.setActivationPolicy(.accessory)
    selfTest(args[i + 1], args[i + 2])
    app.run()
} else {
    // 在 Dock 里显示：刘海屏菜单栏放不下图标时也能找到它
    app.setActivationPolicy(.regular)
    let mainMenu = NSMenu()
    let appItem = NSMenuItem()
    mainMenu.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: L("退出 PointTalk", "Quit PointTalk"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    app.mainMenu = mainMenu
    let delegate = AppDelegate()
    app.delegate = delegate
    MainActor.assumeIsolated {
        Controller.shared.launch()
        StatusWindow.shared.show()
    }
    app.run()
}

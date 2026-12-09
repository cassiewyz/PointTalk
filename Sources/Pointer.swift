import Cocoa
import ApplicationServices
import Vision

// 光标下的界面元素：实时读取（辅助功能接口）、屏幕高亮、框选、文字识别。

/// 一个界面元素的结构化信息（发给 AI 的就是它，代替截图）。
struct ElementInfo {
    var app: String?
    var bundle: String?
    var window: String?
    var url: String?
    var role: String            // AXButton
    var roleName: String?       // 按钮（系统给的本地化名字）
    var subrole: String?
    var text: String?           // 元素自己的标题/描述/值
    var contains: String?       // 自己没字时，里面最先出现的几段文字
    var inside: String?         // 最近一个有文字的上级
    var domId: String?
    var domClass: String?
    var selector: String?       // 网页元素：从上级一路拼出的 CSS 选择器，方便在代码里搜
    var frame: CGRect           // 全局坐标，左上为原点

    var name: String {
        if let r = roleName, !r.isEmpty { return r }
        return role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
    }
    var hasText: Bool { text != nil || contains != nil }

    /// 屏幕上高亮框旁边的标签，例如“按钮 · 全部 51”
    var label: String {
        guard let t = text ?? contains else { return name }
        return name + " · " + clip(t, 22)
    }
    /// 一行描述（写进 cursor.txt / 过程索引）
    var summary: String {
        var s = name
        if let t = text { s += " “\(clip(t, 60))”" } else if let c = contains { s += L("（含“\(clip(c, 40))”）", " (contains “\(clip(c, 40))”)") }
        if let i = inside { s += L("（位于“\(clip(i, 40))”内）", " (inside “\(clip(i, 40))”)") }
        if let a = app { s += "[\(a)]" }
        return s.replacingOccurrences(of: "\n", with: " ")
    }
}

func clip(_ s: String, _ n: Int) -> String {
    let t = s.replacingOccurrences(of: "\n", with: " ")
    return t.count > n ? String(t.prefix(n)) + "…" : t
}

/// 一次命中测试的结果：从光标下最小的元素一路到窗口。
struct Probe {
    let p: CGPoint
    let chain: [ElementInfo]
    let defaultIdx: Int
    func pick(_ offset: Int) -> (idx: Int, info: ElementInfo)? {
        guard !chain.isEmpty else { return nil }
        let i = min(max(defaultIdx + offset, 0), chain.count - 1)
        return (i, chain[i])
    }
}

enum AXProbe {
    static let myPid = ProcessInfo.processInfo.processIdentifier
    nonisolated(unsafe) static var forcePid: pid_t = 0           // 自测用：跳过窗口判断，直接查这个进程
    nonisolated(unsafe) static var treeEnabled = Set<pid_t>()   // 只在 probe 队列里访问

    static let interactive: Set<String> = ["AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
                                           "AXMenuButton", "AXMenuItem", "AXMenuBarItem", "AXTextField", "AXTextArea",
                                           "AXComboBox", "AXTab", "AXCell", "AXRow", "AXSlider", "AXDisclosureTriangle",
                                           "AXIncrementor", "AXSegmentedControl", "AXHeading"]

    struct WinHit { let pid: pid_t; let title: String?; let owner: String? }

    /// 光标下最上层的、不属于本程序的窗口（避开我们自己的高亮层）
    static func windowAt(_ p: CGPoint) -> WinHit? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != myPid else { continue }
            if let a = w[kCGWindowAlpha as String] as? Double, a < 0.05 { continue }
            if (w[kCGWindowLayer as String] as? Int ?? 0) >= 1000 { continue }
            let owner = w[kCGWindowOwnerName as String] as? String
            if owner == "Window Server" { continue }
            guard let bd = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: bd), r.contains(p) else { continue }
            return WinHit(pid: pid, title: w[kCGWindowName as String] as? String, owner: owner)
        }
        return nil
    }

    static let attrs: [String] = [kAXRoleAttribute, kAXRoleDescriptionAttribute, kAXSubroleAttribute,
                                  kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
                                  kAXPositionAttribute, kAXSizeAttribute, "AXDOMIdentifier", "AXDOMClassList", "AXURL"]

    struct Raw { var role: String; var roleName: String?; var subrole: String?; var text: String?
                 var frame: CGRect?; var domId: String?; var domClass: String?; var url: String? }

    static func read(_ e: AXUIElement) -> Raw {
        var vals: CFArray?
        AXUIElementCopyMultipleAttributeValues(e, attrs as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &vals)
        let arr = (vals as? [AnyObject]) ?? []
        func v(_ i: Int) -> AnyObject? {
            guard i < arr.count else { return nil }
            let x = arr[i]
            if CFGetTypeID(x) == AXValueGetTypeID(), AXValueGetType(x as! AXValue) == .axError { return nil }
            return x
        }
        func s(_ i: Int, _ n: Int = 80) -> String? {
            guard let x = v(i) else { return nil }
            var str: String?
            if let t = x as? String { str = t }
            else if CFGetTypeID(x) == CFURLGetTypeID() { str = (x as! NSURL).absoluteString }
            else if let a = x as? [String] { str = a.joined(separator: " ") }
            guard let t = str?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t.count > n ? String(t.prefix(n)) + "…" : t
        }
        var frame: CGRect?
        if let pv = v(6), let sv = v(7), CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() {
            var pt = CGPoint.zero, sz = CGSize.zero
            if AXValueGetValue(pv as! AXValue, .cgPoint, &pt), AXValueGetValue(sv as! AXValue, .cgSize, &sz), sz.width >= 2, sz.height >= 2 {
                frame = CGRect(origin: pt, size: sz)
            }
        }
        return Raw(role: s(0) ?? "AXUnknown", roleName: s(1), subrole: s(2),
                   text: s(3) ?? s(4) ?? s(5), frame: frame, domId: s(8), domClass: s(9, 120), url: s(10, 300))
    }

    /// 辅助功能角色 → HTML 标签（只映射有把握的）
    static let tagOf: [String: String] = ["AXButton": "button", "AXLink": "a", "AXImage": "img", "AXTextField": "input",
                                          "AXTextArea": "textarea", "AXCheckBox": "input", "AXRadioButton": "input",
                                          "AXList": "ul", "AXTable": "table", "AXRow": "tr", "AXCell": "td",
                                          "AXPopUpButton": "select", "AXComboBox": "select", "AXParagraph": "p"]
    static let tagOfSub: [String: String] = ["AXLandmarkMain": "main", "AXLandmarkNavigation": "nav", "AXLandmarkBanner": "header",
                                             "AXLandmarkContentInfo": "footer", "AXApplicationDialog": "dialog",
                                             "AXSearchField": "input", "AXLandmarkSearch": "search"]

    /// 一层的 CSS 片段，例如 button.chip.active、#search；没有 id/class 的层返回 nil
    static func cssToken(_ r: Raw) -> String? {
        let classes = (r.domClass ?? "").split(separator: " ").map(String.init)
            .filter { !$0.isEmpty && !$0.hasSuffix("…") && $0.count <= 40 && !isUtility($0) }.prefix(3)
        guard r.domId != nil || !classes.isEmpty else { return nil }
        var t = r.subrole.flatMap { tagOfSub[$0] } ?? tagOf[r.role] ?? (r.role == "AXHeading" ? "h" : "")
        if t == "h" { t = "" }
        // React/Radix 自动生成的 id（_r_1a_、:r3:、radix-…）每次渲染都变，搜不到
        if let id = r.domId, !id.contains(" "), !id.hasPrefix("_"), !id.hasPrefix(":"), !id.hasPrefix("radix-"), id.count <= 30 { t += "#" + id }
        t += classes.map { "." + $0 }.joined()
        return t.contains(".") || t.contains("#") ? t : nil
    }

    /// Tailwind 之类的工具类（flex、h-full、md:px-4…）对找代码没用，去掉
    static let utilityExact: Set<String> = ["flex", "grid", "block", "inline", "hidden", "relative", "absolute", "fixed",
                                            "sticky", "isolate", "group", "peer", "truncate", "contents", "inline-flex",
                                            "inline-block", "grow", "shrink", "italic", "underline", "sr-only", "container"]
    static let utilityPrefixes = ["h-", "w-", "min-", "max-", "p-", "px-", "py-", "pt-", "pb-", "pl-", "pr-", "m-", "mx-", "my-",
                                  "mt-", "mb-", "ml-", "mr-", "gap-", "space-", "text-", "bg-", "border", "rounded", "shadow",
                                  "overflow-", "items-", "justify-", "self-", "flex-", "grid-", "col-", "row-", "z-", "top-",
                                  "left-", "right-", "bottom-", "inset-", "font-", "leading-", "tracking-", "opacity-",
                                  "transition", "duration-", "ease-", "cursor-", "select-", "outline", "ring", "translate-",
                                  "scale-", "origin-", "place-", "order-", "basis-", "line-clamp", "whitespace-", "break-",
                                  "pointer-events", "fill-", "stroke-", "size-", "aspect-", "object-", "-m", "-translate"]
    static func isUtility(_ c: String) -> Bool {
        if c.contains(":") || c.contains("/") || c.contains("[") || c.hasPrefix("@") { return true }
        return utilityExact.contains(c) || utilityPrefixes.contains { c.hasPrefix($0) }
    }

    static func parent(_ e: AXUIElement) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// 自己没有文字的元素：广度优先找里面最先出现的几段文字
    static func childTexts(_ e: AXUIElement, budget: inout Int) -> String? {
        var out: [String] = []
        var queue = [e]
        while !queue.isEmpty, budget > 0, out.count < 3 {
            let x = queue.removeFirst()
            budget -= 1
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(x, kAXChildrenAttribute as CFString, &v) == .success,
                  let kids = v as? [AXUIElement] else { continue }
            for k in kids.prefix(12) {
                if let t = read(k).text { out.append(clip(t, 30)); if out.count >= 3 { break } }
                else { queue.append(k) }
            }
        }
        return out.isEmpty ? nil : out.joined(separator: " / ")
    }

    static func probe(at p: CGPoint) -> Probe? {
        let hit = windowAt(p)
        var winOverride = false
        var leaf: AXUIElement?
        var pid: pid_t = forcePid != 0 ? forcePid : (hit?.pid ?? 0)
        if pid != 0 {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            if !treeEnabled.contains(pid) {
                // Chrome / Electron（包括 Claude 桌面版）默认不公开网页里的元素，打开它
                AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                treeEnabled.insert(pid)
            }
            var e: AXUIElement?
            if AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &e) == .success { leaf = e }
        }
        if leaf == nil {
            let sys = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(sys, 0.25)
            var e: AXUIElement?
            if AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &e) == .success, let e {
                var ep: pid_t = 0
                AXUIElementGetPid(e, &ep)
                if ep != myPid { leaf = e; pid = ep }
                if ep != hit?.pid { winOverride = true }   // 命中的窗口不是这个 App 的，别用它的标题
            }
        }
        guard let leaf else { return nil }

        var raws: [(AXUIElement, Raw)] = []
        var cur: AXUIElement? = leaf
        var url: String?
        var winTitle: String?
        while let c = cur, raws.count < 40 {   // 网页层级很深，多走几层才能走到窗口
            let r = read(c)
            if r.role == "AXApplication" { break }
            if url == nil, let u = r.url, r.role == "AXWebArea" { url = u }
            if r.role == "AXWindow" { winTitle = r.text }
            raws.append((c, r))
            if r.role == "AXWindow" { break }
            cur = parent(c)
        }
        let running = NSRunningApplication(processIdentifier: pid)
        func score(_ r: Raw) -> Int { (interactive.contains(r.role) ? 2 : 0) + (r.text != nil ? 1 : 0) }

        // 只留有位置的；相邻两层位置几乎一样时留更有意义的那层
        var kept: [(AXUIElement, Raw, Int)] = []
        for (k, (e, r)) in raws.enumerated() {
            guard let f = r.frame else { continue }
            if let last = kept.last, let lf = last.1.frame,
               abs(lf.minX - f.minX) < 2, abs(lf.minY - f.minY) < 2, abs(lf.width - f.width) < 2, abs(lf.height - f.height) < 2 {
                if score(r) > score(last.1) { kept[kept.count - 1] = (e, r, k) }
                continue
            }
            kept.append((e, r, k))
        }
        // 每一层的 CSS 片段（只有网页元素才有 DOM 信息）
        let tokens: [String?] = raws.map { cssToken($0.1) }
        func selector(from k: Int) -> String? {
            var parts = Array(tokens[k...].compactMap { $0 }.reversed().suffix(5))
            guard !parts.isEmpty else { return nil }
            // 元素自己没有 class 时补上它的标签，免得看起来像是指上级
            if tokens[k] == nil, let tag = raws[k].1.subrole.flatMap({ tagOfSub[$0] }) ?? tagOf[raws[k].1.role] { parts.append(tag) }
            return parts.joined(separator: " ")
        }
        guard !kept.isEmpty else { return nil }

        var budget = 40
        var chain: [ElementInfo] = []
        for (k, (e, r, rk)) in kept.enumerated() {
            var info = ElementInfo(app: running?.localizedName ?? hit?.owner, bundle: running?.bundleIdentifier,
                                   window: winTitle ?? (winOverride ? nil : hit?.title), url: url, role: r.role, roleName: r.roleName,
                                   subrole: r.subrole, text: r.text, contains: nil, inside: nil,
                                   domId: r.domId, domClass: r.domClass, selector: selector(from: rk), frame: r.frame!)
            if r.role == "AXWebArea" || r.role == "AXWindow" { info.text = r.text }   // 网页/窗口标题
            if info.text == nil, k <= 5, budget > 0 { info.contains = childTexts(e, budget: &budget) }
            chain.append(info)
        }
        for i in chain.indices {
            chain[i].inside = chain[(i + 1)...].first { $0.text != nil && $0.role != "AXWindow" }?.text
        }

        // 默认层级：光标正好落在按钮里的文字/图标上时，直接选整个按钮
        var d = 0
        if ["AXStaticText", "AXImage", "AXGroup", "AXUnknown"].contains(chain[0].role) {
            let a0 = chain[0].frame.width * chain[0].frame.height
            for j in 1..<min(3, chain.count) where interactive.contains(chain[j].role) {
                if chain[j].frame.width * chain[j].frame.height <= a0 * 12 + 6000 { d = j }
                break
            }
        }
        return Probe(p: p, chain: chain, defaultIdx: d)
    }
}

/// 本机文字识别（Vision），只在需要时对一小块截图做。
enum OCR {
    static func crop(_ f: Frame, _ r: CGRect) -> CGImage? {
        let a = Annotator.localPoint(CGPoint(x: r.minX, y: r.minY), f)
        let b = Annotator.localPoint(CGPoint(x: r.maxX, y: r.maxY), f)
        let lr = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            .intersection(CGRect(x: 0, y: 0, width: f.image.width, height: f.image.height))
        guard lr.width >= 8, lr.height >= 8 else { return nil }
        return f.image.cropping(to: lr)
    }

    static func text(_ img: CGImage, max n: Int = 200) -> String? {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
        let obs = (req.results ?? []).sorted {
            abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.02 ? $0.boundingBox.midY > $1.boundingBox.midY : $0.boundingBox.minX < $1.boundingBox.minX
        }
        let lines = obs.compactMap { $0.topCandidates(1).first?.string }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        return clip(lines.joined(separator: " / "), n)
    }
}

/// 录音时盖在每块屏幕上的透明层：画实时高亮、已锁定的编号框、正在拖的框选。鼠标可以穿透，也不会被截进图里。
@MainActor
final class Canvas {
    enum Style { case live, locked, drag, unknown }
    struct Item { var rect: CGRect; var label: String; var style: Style }

    private var panels: [NSPanel] = []

    func show() {
        hide()
        for s in NSScreen.screens {
            let p = NSPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.setFrame(s.frame, display: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .screenSaver
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.contentView = CanvasView(screenFrame: s.frame)
            p.orderFrontRegardless()
            panels.append(p)
        }
    }

    func set(_ items: [Item]) {
        for p in panels { (p.contentView as? CanvasView)?.items = items }
    }

    func hide() {
        for p in panels { p.orderOut(nil) }
        panels = []
    }
}

final class CanvasView: NSView {
    var items: [Canvas.Item] = [] { didSet { needsDisplay = true } }
    private let originX: CGFloat
    private let cgTop: CGFloat

    init(screenFrame f: NSRect) {
        let primaryH = NSScreen.screens.first?.frame.height ?? f.height
        originX = f.minX
        cgTop = primaryH - f.maxY
        super.init(frame: NSRect(origin: .zero, size: f.size))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        for it in items {
            let r = CGRect(x: it.rect.minX - originX, y: it.rect.minY - cgTop, width: it.rect.width, height: it.rect.height)
            guard r.insetBy(dx: -40, dy: -40).intersects(bounds) else { continue }
            let color: NSColor
            switch it.style {
            case .live: color = .systemBlue
            case .unknown: color = .systemOrange
            case .locked, .drag: color = .systemRed
            }
            let path = NSBezierPath(roundedRect: r.insetBy(dx: -2, dy: -2), xRadius: 4, yRadius: 4)
            color.withAlphaComponent(it.style == .locked ? 0.10 : 0.08).setFill()
            path.fill()
            path.lineWidth = it.style == .locked ? 3 : 2
            if it.style == .drag || it.style == .unknown { path.setLineDash([6, 4], count: 2, phase: 0) }
            color.setStroke()
            path.stroke()

            guard !it.label.isEmpty else { continue }
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.white]
            let str = NSAttributedString(string: it.label, attributes: attrs)
            let sz = str.size()
            var box = CGRect(x: r.minX - 2, y: r.minY - sz.height - 8, width: sz.width + 10, height: sz.height + 4)
            if box.minY < 2 { box.origin.y = r.maxY + 4 }                      // 贴着屏幕顶：放到框下面
            if box.maxY > bounds.maxY - 2 { box.origin.y = r.minY + 3 }        // 也放不下：放框里面
            if box.maxX > bounds.maxX - 2 { box.origin.x = bounds.maxX - box.width - 2 }
            if box.minX < 2 { box.origin.x = 2 }
            color.setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            str.draw(at: CGPoint(x: box.minX + 5, y: box.minY + 2))
        }
    }
}

/// 录音中锁定的一个指向：说“这个”时自动锁定、⌃点选、⌃框选、中键打点。
struct Ref {
    enum Kind {
        case speech, click, box, marker
        var label: String {
            switch self {
            case .speech: return L("说“这个”时自动锁定", "auto-locked when you said “this”")
            case .click: return L("⌃点选（确定）", "⌃ click (certain)")
            case .box: return L("⌃框选（确定）", "⌃ box select (certain)")
            case .marker: return L("中键打点（确定）", "middle-click marker (certain)")
            }
        }
    }
    let kind: Kind
    let t: Double
    let p: CGPoint
    var rect: CGRect?
    var info: ElementInfo?
    var explicit: Bool { kind != .speech }
}

/// 保持键顺序的小 JSON 编码器（发给 AI 的结构化数据）。
indirect enum J {
    case s(String), n(Int), a([J]), o([(String, J?)])

    var text: String {
        switch self {
        case .s(let x):
            var out = "\""
            for c in x.unicodeScalars {
                switch c {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\n": out += "\\n"
                case "\r", "\t": out += " "
                default: out.unicodeScalars.append(c)
                }
            }
            return out + "\""
        case .n(let x): return String(x)
        case .a(let xs): return "[" + xs.map(\.text).joined(separator: ",") + "]"
        case .o(let kv): return "{" + kv.compactMap { k, v in v.map { J.s(k).text + ":" + $0.text } }.joined(separator: ",") + "}"
        }
    }
    static func str(_ x: String?) -> J? { x.map { .s($0) } }
    static func rect(_ r: CGRect?) -> J? {
        r.map { .a([.n(Int($0.minX)), .n(Int($0.minY)), .n(Int($0.width)), .n(Int($0.height))]) }
    }
    static func element(_ e: ElementInfo?) -> J? {
        guard let e else { return nil }
        return .o([("app", str(e.app)), ("window", str(e.window.map { clip($0, 60) })), ("url", str(e.url)),
                   ("role", .s(e.name)), ("text", str(e.text)), ("contains", str(e.contains)),
                   ("inside", str(e.inside.map { clip($0, 40) })), ("selector", str(e.selector)),
                   ("domId", e.selector == nil ? str(e.domId) : nil), ("domClass", e.selector == nil ? str(e.domClass) : nil),
                   ("rect", rect(e.frame))])
    }
}

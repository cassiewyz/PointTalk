import Foundation
import CoreGraphics

// 所有时间都用 CACurrentMediaTime() 的秒数；说话相关的时间在对齐前换算成同一时间轴。

/// 界面和识别语言：中文 / English。默认跟随系统语言，菜单里可以切换。
enum Lang {
    static var en: Bool {
        if let v = UserDefaults.standard.string(forKey: "lang") { return v == "en" }
        return !(Locale.preferredLanguages.first ?? "zh").hasPrefix("zh")
    }
    static func set(english: Bool) { UserDefaults.standard.set(english ? "en" : "zh", forKey: "lang") }
    static var speechLocale: String { en ? "en-US" : "zh-CN" }
}
/// 按当前语言取文字
func L(_ zh: String, _ en: String) -> String { Lang.en ? en : zh }

struct CursorSample {
    let t: Double
    let p: CGPoint          // 全局坐标，左上角为原点（CG 坐标）
}

struct Frame {
    let t: Double
    let image: CGImage
    let displayBounds: CGRect   // 截图对应显示器在全局坐标里的范围
}

struct Marker {
    let t: Double
    let p: CGPoint
}

struct Dwell {
    let start: Double
    let end: Double
    let p: CGPoint
    var element: String?   // 光标下的界面元素描述（辅助功能接口读到的）
    var info: ElementInfo? = nil
}

struct Word {
    let text: String
    let t: Double           // 已换算到全局时间轴
    let duration: Double
}

struct Deictic {
    let word: String        // 命中的指代词，例如“这个”
    let t: Double
}

struct Anchor {
    let deictic: Deictic?
    let p: CGPoint
    let t: Double
    let source: String      // 打点键 / 光标停留 / 当时光标位置
    let element: String?
}

enum Align {
    // 长词在前，避免“这个”被拆成“这”
    static let zhWords = ["这一块", "那一块", "这一个", "那一个", "这个", "那个", "这里", "那里", "这边", "那边",
                          "这块", "那块", "这儿", "那儿", "这些", "那些", "这种", "那种", "这行", "那行",
                          "这张", "那张", "这段", "那段", "这处", "此处"]
    static let enWords = ["this one", "that one", "this", "these", "those", "here", "there"]

    /// 在识别出的词里找指代词，并按词内位置估算出它被说出的时间。
    static func findDeictics(_ words: [Word]) -> [Deictic] {
        // 把所有片段拼成一串字符，每个字带自己的时间点。
        // 识别器可能把“这一块”拆成“这/一/块”，也可能把“这个按钮”合成一段，拼起来再找就都能命中。
        var chars: [Character] = []
        var times: [Double] = []
        for w in words {
            let cs = Array(w.text.lowercased())
            for (k, c) in cs.enumerated() {
                chars.append(c)
                times.append(w.t + w.duration * Double(k) / Double(max(cs.count, 1)))
            }
            chars.append(" "); times.append(w.t + w.duration)   // 片段分隔，方便英文整词匹配
        }
        var matchEnd = 0
        func isLetter(_ i: Int) -> Bool { i >= 0 && i < chars.count && chars[i].isASCII && chars[i].isLetter }
        func matches(_ w: [Character], at i: Int) -> Bool {
            // 中文匹配时跳过片段之间插入的空格
            var j = i
            for c in w {
                while j < chars.count && chars[j] == " " && c != " " && j > i { j += 1 }
                guard j < chars.count, chars[j] == c else { return false }
                j += 1
            }
            matchEnd = j
            return true
        }
        var out: [Deictic] = []
        var i = 0
        while i < chars.count {
            var hit = false
            for zh in zhWords where matches(Array(zh), at: i) {
                out.append(Deictic(word: zh, t: times[i])); i = matchEnd; hit = true; break
            }
            if !hit && !isLetter(i - 1) {
                for en in enWords where matches(Array(en), at: i) && !isLetter(matchEnd) {
                    out.append(Deictic(word: en, t: times[i])); i = matchEnd; hit = true; break
                }
            }
            if !hit { i += 1 }
        }
        return out
    }

    /// 一段文字里有几个指代词（录音中实时识别用）
    static func countDeictics(_ text: String) -> Int {
        findDeictics([Word(text: text, t: 0, duration: 0)]).count
    }

    /// 说的事和外观有关：这时结构化数据不够，要附图
    static let visualWords = ["颜色", "配色", "美化", "好看", "难看", "丑", "样式", "风格", "字体", "字号", "对齐", "间距",
                              "布局", "排版", "图标", "阴影", "圆角", "大小", "太大", "太小", "位置", "挪", "移到", "背景",
                              "边框", "动画", "截图", "长什么样", "看起来", "显示", "红色", "蓝色", "绿色", "黄色", "黑色",
                              "白色", "灰色", "紫色", "橙色", "粉色", "深色", "浅色", "高亮"]
    static let visualWordsEN = ["color", "colour", "style", "layout", "font", "align", "alignment", "spacing", "padding",
                                "margin", "bigger", "smaller", "larger", "move", "background", "border", "icon", "shadow",
                                "rounded", "looks", "look like", "ugly", "pretty", "design", "red", "blue", "green", "yellow",
                                "black", "white", "gray", "grey", "purple", "orange", "pink", "dark", "light", "highlight",
                                "size", "position", "animation", "screenshot", "theme"]
    static func visualIntent(_ text: String) -> Bool {
        let t = text.lowercased()
        if visualWords.contains(where: { t.contains($0) }) { return true }
        // 英文按整词匹配，免得 reduce 里的 red 也算
        return visualWordsEN.contains { t.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
    }

    /// 从光标轨迹里找出“停住”的时段：半径 radius 内停留至少 minDur 秒。
    static func dwells(_ samples: [CursorSample], radius: CGFloat = 8, minDur: Double = 0.25) -> [Dwell] {
        var out: [Dwell] = []
        guard !samples.isEmpty else { return out }
        var startIdx = 0
        func flush(_ endIdx: Int) {
            let s = samples[startIdx], e = samples[endIdx]
            if e.t - s.t >= minDur { out.append(Dwell(start: s.t, end: e.t, p: s.p)) }
        }
        for i in 1..<max(samples.count, 1) where i < samples.count {
            let a = samples[startIdx].p, b = samples[i].p
            if hypot(a.x - b.x, a.y - b.y) > radius {
                flush(i - 1)
                startIdx = i
            }
        }
        flush(samples.count - 1)
        return out
    }

    static func cursorAt(_ t: Double, _ samples: [CursorSample]) -> CGPoint? {
        guard !samples.isEmpty else { return nil }
        var best = samples[0]
        for s in samples where abs(s.t - t) < abs(best.t - t) { best = s }
        return best.p
    }

    /// 为每个指代词找到它指的位置。
    /// 优先级：打点键（数量刚好一一对应时按顺序配对，否则取时间最近的）> 光标停留 > 当时的光标位置。
    static func resolve(deictics: [Deictic], markers: [Marker], dwells: [Dwell], samples: [CursorSample],
                        speechStart: Double, speechEnd: Double) -> [Anchor] {
        var anchors: [Anchor] = []

        if deictics.isEmpty {
            // 没说“这个/那个”，就用整段话里停留最久的位置（打点键优先）
            if let m = markers.first {
                anchors.append(Anchor(deictic: nil, p: m.p, t: m.t, source: "打点键", element: nearestElement(m.t, dwells)))
            } else if let d = dwells.max(by: { ($0.end - $0.start) < ($1.end - $1.start) }) {
                anchors.append(Anchor(deictic: nil, p: d.p, t: (d.start + d.end) / 2, source: "光标停留最久处", element: d.element))
            } else if let p = cursorAt(speechStart, samples) {
                anchors.append(Anchor(deictic: nil, p: p, t: speechStart, source: "开口时光标位置", element: nil))
            }
            return anchors
        }

        let pairByOrder = !markers.isEmpty && markers.count == deictics.count
        for (i, d) in deictics.enumerated() {
            if pairByOrder {
                let m = markers[i]
                anchors.append(Anchor(deictic: d, p: m.p, t: m.t, source: "打点键", element: nearestElement(m.t, dwells)))
                continue
            }
            if let m = markers.min(by: { abs($0.t - d.t) < abs($1.t - d.t) }), abs(m.t - d.t) <= 2.0 {
                anchors.append(Anchor(deictic: d, p: m.p, t: m.t, source: "打点键", element: nearestElement(m.t, dwells)))
                continue
            }
            // 人通常先指再说，或边说边指：说这个词时正停着的优先；否则找前后最近的停留，“之后”的距离加权 1.5 倍
            var best: (Dwell, Double)? = nil
            for dw in dwells {
                let gap: Double
                if d.t >= dw.start - 0.1 && d.t <= dw.end + 0.1 { gap = 0 }
                else if dw.end < d.t { gap = d.t - dw.end }
                else { gap = (dw.start - d.t) * 1.5 }
                if best == nil || gap < best!.1 { best = (dw, gap) }
            }
            if let (dw, gap) = best, gap <= 1.5 {
                anchors.append(Anchor(deictic: d, p: dw.p, t: min(max(d.t, dw.start), dw.end), source: "光标停留", element: dw.element))
            } else if let p = cursorAt(d.t, samples) {
                anchors.append(Anchor(deictic: d, p: p, t: d.t, source: "说这个词时的光标位置", element: nearestElement(d.t, dwells)))
            }
        }
        return anchors
    }

    /// 列出说某个指代词前后光标停过的位置（候选），不替 AI 做决定，只说清时间关系。
    /// 排序：说的时候正停着的 > 说之前停的 > 说之后停的（同类按时间远近）；最多 maxN 个。
    struct Candidate {
        let p: CGPoint
        let t: Double            // 用来选截图的时刻
        let relation: String     // “说的时候正停在” / “说之前 0.4s 停在” / “说完 0.7s 后停到” / “打点（确定）”
        let element: String?
        let certain: Bool
        let rank: Double
    }

    static func candidates(for d: Deictic, markers: [Marker], dwells: [Dwell], samples: [CursorSample],
                           before: Double = 2.0, after: Double = 1.5, maxN: Int = 3) -> [Candidate] {
        if let m = markers.min(by: { abs($0.t - d.t) < abs($1.t - d.t) }), abs(m.t - d.t) <= 2.0 {
            return [Candidate(p: m.p, t: m.t, relation: L("打点（确定）", "marker (certain)"), element: nearestElement(m.t, dwells), certain: true, rank: -1)]
        }
        var out: [Candidate] = []
        for dw in dwells {
            if d.t >= dw.start - 0.1 && d.t <= dw.end + 0.1 {
                out.append(Candidate(p: dw.p, t: min(max(d.t, dw.start), dw.end),
                                     relation: String(format: L("说的时候正停在（停了 %.1fs）", "resting here while saying it (for %.1fs)"), dw.end - dw.start),
                                     element: dw.element, certain: false, rank: 0))
            } else if dw.end < d.t && d.t - dw.end <= before {
                let g = d.t - dw.end
                out.append(Candidate(p: dw.p, t: dw.end, relation: String(format: L("说之前 %.1fs 停在（停了 %.1fs）", "rested here %.1fs before saying it (for %.1fs)"), g, dw.end - dw.start),
                                     element: dw.element, certain: false, rank: 1 + g))
            } else if dw.start > d.t && dw.start - d.t <= after {
                let g = dw.start - d.t
                out.append(Candidate(p: dw.p, t: dw.start, relation: String(format: L("说完 %.1fs 后停到（停了 %.1fs）", "moved here %.1fs after saying it (for %.1fs)"), g, dw.end - dw.start),
                                     element: dw.element, certain: false, rank: 1 + g * 1.2))
            }
        }
        // 同一位置只留排名最靠前的那个
        var dedup: [Candidate] = []
        for c in out.sorted(by: { $0.rank < $1.rank }) where !dedup.contains(where: { hypot($0.p.x - c.p.x, $0.p.y - c.p.y) < 15 }) {
            dedup.append(c)
        }
        if dedup.isEmpty, let p = cursorAt(d.t, samples) {
            dedup.append(Candidate(p: p, t: d.t, relation: L("说的时候光标在这里（光标在移动，没停住）", "cursor was here while saying it (moving, not resting)"),
                                   element: nearestElement(d.t, dwells), certain: false, rank: 0))
        }
        return Array(dedup.prefix(maxN))
    }

    static func nearestElement(_ t: Double, _ dwells: [Dwell]) -> String? {
        dwells.first { t >= $0.start - 0.15 && t <= $0.end + 0.15 }?.element
    }

    /// 选一张最能代表该时刻的截图：同一块屏幕、时间最接近（停留期间截的图最好）。
    static func frameFor(_ a: Anchor, _ frames: [Frame]) -> Frame? {
        let onScreen = frames.filter { $0.displayBounds.contains(a.p) }
        let pool = onScreen.isEmpty ? frames : onScreen
        return pool.min { abs($0.t - a.t) < abs($1.t - a.t) }
    }
}

/// 识别后的纠错：把读音相同的片段换成常用词表 / 屏幕上出现过的词，再按词表里写的“误听”直接替换。
enum Corrector {
    /// 一个字的拼音（不带声调）；英文字母和数字原样小写；其他符号返回 nil（当作分隔）
    static func key(_ c: Character) -> String? {
        if c.isASCII { return (c.isLetter || c.isNumber) ? String(c).lowercased() : nil }
        let m = NSMutableString(string: String(c))
        CFStringTransform(m, nil, kCFStringTransformToLatin, false)
        CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false)
        let s = (m as String).lowercased().filter { $0.isLetter || $0.isNumber }
        return s.isEmpty || s == String(c) ? nil : s
    }
    static func key(_ s: String) -> String { s.compactMap { key($0) }.joined() }

    /// 返回纠正后的文字和改了哪些（原文 → 新词）
    static func fix(_ text: String, hints: [String], aliases: [(word: String, heard: String)]) -> (String, [String]) {
        var t = text
        var log: [String] = []
        for a in aliases where !a.heard.isEmpty && t.contains(a.heard) {
            t = t.replacingOccurrences(of: a.heard, with: a.word); log.append("\(a.heard) → \(a.word)")
        }
        let deictic = Set(Align.zhWords)
        for h in hints {
            let hk = key(h)
            let hasLatin = h.contains { $0.isASCII && $0.isLetter }
            // 纯中文两个字的同音词太多（事实/实时），至少三个字才换；带英文的至少 4 个字母
            guard hk.count >= 4, hasLatin || h.count >= 3, !deictic.contains(where: { h.contains($0) }) else { continue }
            var chars = Array(t)
            var keys = chars.map { key($0) }
            var i = 0
            while i < chars.count {
                var acc = ""
                var j = i
                while j < chars.count, let k = keys[j], acc.count < hk.count {
                    acc += k; j += 1
                    if !hk.hasPrefix(acc) { break }
                }
                if acc == hk {
                    let span = String(chars[i..<j])
                    // 词的边界：前后不能紧挨着同一个英文单词的字母
                    let leftOK = i == 0 || !(chars[i - 1].isASCII && chars[i - 1].isLetter && chars[i].isASCII)
                    let rightOK = j >= chars.count || !(chars[j].isASCII && chars[j].isLetter && chars[j - 1].isASCII)
                    if span != h, leftOK, rightOK, !deictic.contains(where: { span.contains($0) }) {
                        chars.replaceSubrange(i..<j, with: Array(h))
                        keys = chars.map { key($0) }
                        log.append("\(span) → \(h)")
                        i += h.count
                        continue
                    }
                }
                i += 1
            }
            t = String(chars)
        }
        return (t, log)
    }
}

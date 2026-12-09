import Cocoa
import ScreenCaptureKit
import ApplicationServices
import UniformTypeIdentifiers

/// 截屏（不含系统光标，也不含本程序自己的窗口）。
@MainActor
final class ScreenGrabber {
    private var content: SCShareableContent?
    private var inFlight = 0

    func refresh() async {
        content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    /// 截光标所在的那块屏幕。
    func grab(at p: CGPoint, t: Double) async -> Frame? {
        if inFlight >= 2 { return nil }   // 截图跟不上就跳过，不堆积
        inFlight += 1
        defer { inFlight -= 1 }
        if content == nil { await refresh() }
        guard let content else { return nil }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        CGGetDisplaysWithPoint(p, 8, &ids, &count)
        let id = count > 0 ? ids[0] : CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else { return nil }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        let bounds = CGDisplayBounds(display.displayID)
        // 以“点”为单位的分辨率，足够看清界面，又不会太大
        cfg.width = Int(bounds.width)
        cfg.height = Int(bounds.height)
        cfg.showsCursor = false
        do {
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            return Frame(t: t, image: img, displayBounds: bounds)
        } catch {
            NSLog("PointTalk 截图失败: \(error)")
            return nil
        }
    }
}

/// 用辅助功能接口读出光标下的界面元素，例如：按钮“提交”（Safari）。
enum ElementReader {
    static func describe(at p: CGPoint) -> String? {
        let sys = AXUIElementCreateSystemWide()
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let el else { return nil }
        func attr(_ e: AXUIElement, _ name: String) -> String? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v else { return nil }
            if let s = v as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = v as? NSNumber { return n.stringValue }
            return nil
        }
        var parts: [String] = []
        let role = attr(el, kAXRoleDescriptionAttribute) ?? attr(el, kAXRoleAttribute)
        if let role, !role.isEmpty { parts.append(role) }
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute] {
            if let s = attr(el, key), !s.isEmpty {
                parts.append("“" + String(s.prefix(80)) + (s.count > 80 ? "…" : "") + "”")
                break
            }
        }
        // 没有文字的话，往上找一层带标题的父元素
        if parts.count < 2 {
            var parent: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let parent {
                let pe = parent as! AXUIElement
                if let s = attr(pe, kAXTitleAttribute) ?? attr(pe, kAXDescriptionAttribute), !s.isEmpty {
                    parts.append("（位于“" + String(s.prefix(60)) + "”内）")
                }
            }
        }
        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        if let app = NSRunningApplication(processIdentifier: pid)?.localizedName { parts.append("[\(app)]") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// 在截图上画出光标位置，并另存一张放大图。
enum Annotator {
    static func localPoint(_ p: CGPoint, _ f: Frame) -> CGPoint {
        let sx = CGFloat(f.image.width) / f.displayBounds.width
        let sy = CGFloat(f.image.height) / f.displayBounds.height
        return CGPoint(x: (p.x - f.displayBounds.minX) * sx, y: (p.y - f.displayBounds.minY) * sy)
    }

    /// 画出元素的边框（或框选范围），不画十字
    static func localRect(_ r: CGRect, _ f: Frame) -> CGRect {
        let a = localPoint(CGPoint(x: r.minX, y: r.minY), f), b = localPoint(CGPoint(x: r.maxX, y: r.maxY), f)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    static func annotate(_ f: Frame, _ p: CGPoint, label: String, rect: CGRect? = nil) -> CGImage? {
        let w = f.image.width, h = f.image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(f.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var lp = localPoint(p, f)
        ctx.setStrokeColor(NSColor.systemRed.cgColor)
        if let rect {
            let lr = localRect(rect, f)
            ctx.setLineWidth(4)
            ctx.stroke(CGRect(x: lr.minX - 3, y: CGFloat(h) - lr.maxY - 3, width: lr.width + 6, height: lr.height + 6))
            lp = CGPoint(x: lr.maxX, y: lr.minY)            // 编号标签贴在框的右上角
        }
        let c = CGPoint(x: lp.x, y: CGFloat(h) - lp.y)   // CGContext 原点在左下
        if rect == nil {
        ctx.setLineWidth(4)
        ctx.strokeEllipse(in: CGRect(x: c.x - 26, y: c.y - 26, width: 52, height: 52))
        ctx.setLineWidth(2)
        ctx.move(to: CGPoint(x: c.x - 40, y: c.y)); ctx.addLine(to: CGPoint(x: c.x - 10, y: c.y))
        ctx.move(to: CGPoint(x: c.x + 10, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + 40, y: c.y))
        ctx.move(to: CGPoint(x: c.x, y: c.y - 40)); ctx.addLine(to: CGPoint(x: c.x, y: c.y - 10))
        ctx.move(to: CGPoint(x: c.x, y: c.y + 10)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + 40))
        ctx.strokePath()
        }
        // 编号标签
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.white]
        let str = NSAttributedString(string: " \(label) ", attributes: attrs)
        let sz = str.size()
        var box = CGRect(x: c.x + (rect == nil ? 30 : -sz.width), y: c.y + (rect == nil ? 22 : 6), width: sz.width, height: sz.height)
        if box.maxY > CGFloat(h) { box.origin.y = c.y - sz.height - 6 }
        if box.minX < 0 { box.origin.x = 0 }
        NSColor.systemRed.setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        str.draw(at: box.origin)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// 以光标为中心裁一块，放大到 2 倍。
    /// 有元素边框时以边框为中心，边框大就多裁一些（输出最宽 840）。
    static func zoom(_ annotated: CGImage, _ f: Frame, _ p: CGPoint, rect: CGRect? = nil) -> CGImage? {
        var size = CGSize(width: 420, height: 280)
        var lp = localPoint(p, f)
        if let rect {
            let lr = localRect(rect, f)
            lp = CGPoint(x: lr.midX, y: lr.midY)
            size = CGSize(width: max(420, lr.width + 80), height: max(280, lr.height + 80))
        }
        var r = CGRect(x: lp.x - size.width / 2, y: lp.y - size.height / 2, width: size.width, height: size.height)
        r = r.intersection(CGRect(x: 0, y: 0, width: annotated.width, height: annotated.height))
        guard let crop = annotated.cropping(to: r) else { return nil }
        let k = min(2.0, 840 / r.width)
        let w = Int(r.width * k), h = Int(r.height * k)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func savePNG(_ img: CGImage, _ url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest)
    }
}

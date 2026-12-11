import AppKit

/// 菜单栏图标。暂停记录、Paste Stack 开启时换成不同的图标，一眼就能看出当前状态；有新版本时右上角多一个小圆点（#85）。
@MainActor
enum StatusIcon {
    /// 图标代表的状态。暂停记录优先，其次 Paste Stack；有没有新版本和它们同时成立。
    struct State: Hashable {
        enum Base: Hashable {
            case normal
            case paused
            case pasteStack
        }

        var base: Base
        var updateAvailable: Bool

        init(paused: Bool, pasteStack: Bool, updateAvailable: Bool) {
            base = paused ? .paused : pasteStack ? .pasteStack : .normal
            self.updateAvailable = updateAvailable
        }

        /// 辅助功能读出的描述，例如「PasteMe：已暂停记录，有新版本」。
        var accessibilityDescription: String {
            var parts: [String] = []
            switch base {
            case .normal: break
            case .paused: parts.append("已暂停记录")
            case .pasteStack: parts.append("Paste Stack 已开启")
            }
            if updateAvailable { parts.append("有新版本") }
            return parts.isEmpty ? "PasteMe" : "PasteMe：" + parts.joined(separator: "，")
        }
    }

    static func image(for state: State) -> NSImage? {
        if let cached = cache[state] { return cached }
        let base: NSImage?
        switch state.base {
        case .normal: base = symbol("doc.on.clipboard")
        case .paused: base = paused
        case .pasteStack: base = symbol("square.stack.3d.up")
        }
        guard let base else { return nil }
        let image = state.updateAvailable ? withDot(base) : (base.copy() as? NSImage ?? base)
        image.isTemplate = true
        image.accessibilityDescription = state.accessibilityDescription
        cache[state] = image
        return image
    }

    private static var cache: [State: NSImage] = [:]

    /// 剪贴板图标加一道斜杠。
    private static let paused: NSImage? = {
        guard let base = symbol("doc.on.clipboard") else { return nil }
        return NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: rect.minX + 1, y: rect.maxY - 1))
            slash.line(to: NSPoint(x: rect.maxX - 1, y: rect.minY + 1))
            slash.lineCapStyle = .round
            // 先沿斜杠擦出一道空隙，再画斜杠，斜杠和原图标之间才分得清。
            NSGraphicsContext.current?.compositingOperation = .clear
            slash.lineWidth = 4
            slash.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setStroke()
            slash.lineWidth = 1.5
            slash.stroke()
            return true
        }
    }()

    /// 右上角加一个实心小圆点，先擦出一圈空隙，和图标的线条分开。和图标一起作为模板图片随菜单栏深浅变色，不闪、不动。
    private static func withDot(_ base: NSImage) -> NSImage {
        NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            let diameter: CGFloat = 5.5
            let dot = NSRect(x: rect.maxX - diameter, y: rect.maxY - diameter, width: diameter, height: diameter)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
    }

    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
}

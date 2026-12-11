import AppKit

/// 面板、附属窗口、Paste Stack 浮窗和 Toast 的背景（#41）：macOS 26 起是 Liquid Glass（`NSGlassEffectView`），
/// 之前是毛玻璃材质（`NSVisualEffectView`）。设置里关掉「使用 Liquid Glass 背景」（#91）后是不透明的背景。
@MainActor
enum WindowBackground {
    enum Style: Equatable {
        /// Liquid Glass，macOS 26 之前退回毛玻璃材质。
        case glass
        /// 毛玻璃材质（`NSVisualEffectView`），macOS 26 之前的样子。
        case material
        /// 跟随深浅外观的窗口背景色，加一圈细描边，不模糊后面的内容。
        case opaque
    }

    /// 应用里所有窗口共用的样式。
    static let shared = WindowStyleSource()

    /// 现在用哪种背景。改了以后已经建好的窗口立刻换（`WindowBackgroundView` 监听 `styleDidChange`），不用重启。
    static var style: Style {
        get { shared.style }
        set { shared.style = newValue }
    }

    static let styleDidChange = Notification.Name("PasteMe.WindowBackground.styleDidChange")

    /// 这台 Mac 上 `style` 实际画出来的样子：macOS 26 之前没有 Liquid Glass。
    static var effectiveStyle: Style { shared.effectiveStyle }

    /// 现在用的是 Liquid Glass。`WindowActivity` 借 main、候选列表的 `glassEffect` 只在这时需要。
    static var usesGlass: Bool { effectiveStyle == .glass }

    /// 一块铺满 `content` 的圆角背景，给窗口当 `contentView`。
    ///
    /// - Parameter material: 用毛玻璃材质（`.material`，或 macOS 26 之前的 `.glass`）时的材质。
    static func make(cornerRadius: CGFloat, material: NSVisualEffectView.Material, content: NSView) -> NSView {
        WindowBackgroundView(cornerRadius: cornerRadius, material: material, content: content, source: shared)
    }

    fileprivate static func fill(_ container: NSView, with content: NSView, below sibling: NSView? = nil) {
        content.translatesAutoresizingMaskIntoConstraints = false
        if let sibling {
            container.addSubview(content, positioned: .below, relativeTo: sibling)
        } else {
            container.addSubview(content)
        }
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

/// 窗口背景的样式和改了以后发出的通知（#91）。应用里只有一份（`WindowBackground.shared`）；测试自己建一份，
/// 用自己的 `NotificationCenter`，不改全局的样式，也就不影响同时在跑的别的测试。
@MainActor
final class WindowStyleSource {
    var style: WindowBackground.Style {
        didSet {
            guard style != oldValue else { return }
            center.post(name: WindowBackground.styleDidChange, object: self)
        }
    }

    let center: NotificationCenter

    init(style: WindowBackground.Style = .glass, center: NotificationCenter = .default) {
        self.style = style
        self.center = center
    }

    var effectiveStyle: WindowBackground.Style {
        if style == .glass, #unavailable(macOS 26) { return .material }
        return style
    }
}

/// `WindowBackground.make` 返回的容器（#41、#91）：下面一层是背景，上面是按同样圆角裁剪的内容。
///
/// 背景只当背景，内容叠在它上面，不放进玻璃的 `contentView`：放进去的话，窗口每次上屏玻璃都会让内容整个重画一遍，
/// 面板的 `show()` 多花 10 ms 左右、`hide()` 多花 6 ms 左右（`scripts/bench-panel.sh` 的 `call_ms`）。
/// 背景的圆角管不到上面的内容，内容画到四角时会露出直角，所以内容也裁成同样的圆角。
/// 换背景（#91）只换下面那一层，内容视图不动，SwiftUI 的状态都还在。
@MainActor
final class WindowBackgroundView: NSView {
    private let cornerRadius: CGFloat
    private let material: NSVisualEffectView.Material
    private let clip = NSView()
    private var background: NSView?
    private var shownStyle: WindowBackground.Style?
    private var observer: NSObjectProtocol?
    /// 从哪里读样式、听它的变化。平时是 `WindowBackground.shared`。
    private let source: WindowStyleSource

    init(cornerRadius: CGFloat, material: NSVisualEffectView.Material, content: NSView, source: WindowStyleSource) {
        self.cornerRadius = cornerRadius
        self.material = material
        self.source = source
        super.init(frame: .zero)
        clip.wantsLayer = true
        clip.layer?.cornerRadius = cornerRadius
        clip.layer?.masksToBounds = true
        WindowBackground.fill(clip, with: content)
        WindowBackground.fill(self, with: clip)
        show(source.effectiveStyle)
        observer = source.center.addObserver(
            forName: WindowBackground.styleDidChange, object: source, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.show(self.source.effectiveStyle)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        if let observer { source.center.removeObserver(observer) }
    }

    /// 换成 `style` 的背景。平时由 `WindowBackground.style` 的通知调用；测试直接调用，不改全局的样式。
    func show(_ style: WindowBackground.Style) {
        guard style != shownStyle else { return }
        shownStyle = style
        background?.removeFromSuperview()
        let view = makeBackground(style)
        WindowBackground.fill(self, with: view, below: clip)
        background = view
    }

    private func makeBackground(_ style: WindowBackground.Style) -> NSView {
        switch style {
        case .glass:
            if #available(macOS 26, *) {
                let glass = NSGlassEffectView()
                glass.cornerRadius = cornerRadius
                return glass
            }
            return materialView()
        case .material:
            return materialView()
        case .opaque:
            return OpaqueBackground(cornerRadius: cornerRadius)
        }
    }

    private func materialView() -> NSView {
        let effect = NSVisualEffectView()
        effect.material = material
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.masksToBounds = true
        return effect
    }
}

/// 不透明的背景（#91）：窗口背景色加一圈细描边，跟着深浅外观换颜色。阴影是窗口自己的（`hasShadow`）。
@MainActor
private final class OpaqueBackground: NSView {
    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        layer?.borderWidth = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// 面板和上方的附属窗口（预览、Pinboard 编辑窗口）在玻璃上看起来都是当前窗口。
///
/// Liquid Glass 跟着窗口是不是当前窗口变：窗口是 key 或 main 时，玻璃里有一层高光（带 `vibrantColorMatrix`
/// 滤镜的那层），两样都不是时这层就去掉，像切到了别的应用。点预览时预览成为 key、面板不再是 key，
/// 两块玻璃同时一变，就像在两个应用的窗口之间切换。`NSGlassEffectView` 没有 `NSVisualEffectView.state`
/// 那样固定成当前窗口的开关，SwiftUI 的 `appearsActive` 也改不了它，所以借 main：谁是 key，就把另一个开着的设成 main。
/// 测试在 `WindowActivityTests`。
@MainActor
enum WindowActivity {
    /// 这几个窗口换了 key 以后调用 `keepActive`（`KeepsCompanionActive.onKeyChange`）。
    ///
    /// 时机很要紧。推迟到下一轮事件循环的话，中间那一帧有一个窗口既不是 key 也不是 main，两块玻璃先暗一下
    /// 再亮回来，看起来在闪；在「成为 key」的通知里设又太早，AppKit 发完通知还会调整 main，把它改掉。
    /// 所以在 `makeKey()`、`sendEvent(_:)` 的 `super` 返回以后设：AppKit 这次的切换做完了，屏幕还没画。
    /// 两种窗口自己是 key 时都不当 main（`canBecomeMain`），main 留给另一个。
    static func link(panel: NSWindow & KeepsCompanionActive, auxiliaries: [NSWindow & KeepsCompanionActive]) {
        let update: () -> Void = { [weak panel] in
            guard let panel else { return }
            keepActive(panel: panel, auxiliaries: auxiliaries)
        }
        panel.onKeyChange = update
        for auxiliary in auxiliaries { auxiliary.onKeyChange = update }
    }

    static func keepActive(panel: NSWindow, auxiliaries: [NSWindow]) {
        // 只有玻璃会跟着当前窗口变暗（#91：关掉 Liquid Glass 后不用借 main）。
        guard WindowBackground.usesGlass else { return }
        let auxiliary = auxiliaries.first(where: \.isVisible)
        let companion: NSWindow?
        if panel.isKeyWindow {
            companion = auxiliary
        } else if let auxiliary, auxiliary.isKeyWindow {
            companion = panel.isVisible ? panel : nil
        } else {
            companion = nil
        }
        // 不是 main 的才设，免得 main 的通知又绕回来。
        if let companion, !companion.isMainWindow, companion.canBecomeMain {
            companion.makeMain()
        }
    }
}

/// 面板和附属窗口：换了 key 以后（`makeKey()`、点击的 `super` 返回以后）调用 `onKeyChange`，见 `WindowActivity.link`。
@MainActor
protocol KeepsCompanionActive: AnyObject {
    var onKeyChange: () -> Void { get set }
}

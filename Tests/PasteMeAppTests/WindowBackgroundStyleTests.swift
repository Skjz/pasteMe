import AppKit
import Testing
@testable import PasteMeApp

/// 关掉 Liquid Glass（#91）：已经建好的窗口立刻换背景，内容视图不动。不改全局的 `WindowBackground.style`，
/// 别的测试（`WindowActivityTests`）同时在跑。
@MainActor
@Suite struct WindowBackgroundStyleTests {
    @Test func switchingTheStyleSwapsOnlyTheBackgroundLayer() throws {
        let content = NSView()
        let container = try #require(WindowBackground.make(cornerRadius: 16, material: .popover, content: content) as? WindowBackgroundView)
        func background() -> NSView? { container.subviews.first }

        container.show(.opaque)
        #expect(!(background() is NSVisualEffectView))
        if #available(macOS 26, *) {
            #expect(!(background() is NSGlassEffectView))
        }
        // 内容还是原来那个视图，叠在背景上面。
        #expect(content.superview?.superview === container && container.subviews.count == 2)
        #expect(container.subviews.last === content.superview)

        container.show(.material)
        #expect(background() is NSVisualEffectView)
        if #available(macOS 26, *) {
            container.show(.glass)
            #expect(background() is NSGlassEffectView)
        }
        #expect(container.subviews.count == 2 && container.subviews.last === content.superview)
    }

    /// 改了样式（设置里的开关最后就是改 `WindowBackground.style`）以后，已经开着的窗口收到通知换背景。
    /// 用自己的一份样式和通知中心，走的是和应用里一样的代码：`WindowStyleSource.style` 的 didSet 发通知，视图收到后换。
    @Test func openWindowsFollowTheStyleChange() {
        let source = WindowStyleSource(style: .material, center: NotificationCenter())
        let container = WindowBackgroundView(cornerRadius: 16, material: .popover, content: NSView(), source: source)
        #expect(container.subviews.first is NSVisualEffectView)
        source.style = .opaque
        #expect(!(container.subviews.first is NSVisualEffectView))
        #expect(container.subviews.count == 2)
        // 应用里设置的回调改的就是这一份。
        #expect(WindowBackground.make(cornerRadius: 16, material: .popover, content: NSView()) is WindowBackgroundView)
    }
}

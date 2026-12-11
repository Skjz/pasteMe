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

    /// 设置里换了样式以后发出 `styleDidChange`，已经开着的窗口收到就换背景（Codex 审计 PR #95：上一个测试直接调用 `show`，
    /// 漏了这一段）。样式从注入的来源读，不改全局的。
    @Test func openWindowsFollowTheStyleChangeNotification() {
        var style = WindowBackground.Style.material
        let container = WindowBackgroundView(cornerRadius: 16, material: .popover, content: NSView()) { style }
        #expect(container.subviews.first is NSVisualEffectView)
        style = .opaque
        NotificationCenter.default.post(name: WindowBackground.styleDidChange, object: nil)
        #expect(!(container.subviews.first is NSVisualEffectView))
        #expect(container.subviews.count == 2)
    }
}

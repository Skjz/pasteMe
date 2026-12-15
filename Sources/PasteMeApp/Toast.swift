import AppKit
import SwiftUI

/// 在鼠标所在屏幕的下方短暂显示一行提示，例如“已暂停记录”。不接收键盘，不打断当前操作；
/// 给了 `onClick` 的提示（例如「已更新到 PasteMe x.y.z」）可以点，停留得也久一些，其余的不接收鼠标。
@MainActor
final class Toast {
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?
    /// 为 false 时不开窗口，只把提示记进 `shown`。测试用：测试并行跑，每个都开一个真的窗口的话，
    /// 会在屏幕下方叠成一摞，能点的提示还可能被点到、打开网页。
    private let showsWindow: Bool
    /// 不开窗口时显示过的提示，按显示的顺序。
    private(set) var shown: [Shown] = []

    struct Shown: Equatable {
        let message: String
        let detail: String?
        let clickable: Bool
    }

    /// 提示停留的时间，不含淡入淡出。
    private static let duration = 1.4
    /// 能点的提示停留的时间，留出移过去点的工夫。
    private static let clickableDuration = 5.0

    init(showsWindow: Bool = true) {
        self.showsWindow = showsWindow
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
    }

    /// - Parameters:
    ///   - symbol: SF Symbol 的名字。
    ///   - detail: 第二行的小字，可以省略。
    ///   - onClick: 点了提示时做什么，点完提示收起。为 nil 时提示不接收鼠标。
    func show(_ message: String, detail: String? = nil, symbol: String, onClick: (@MainActor () -> Void)? = nil) {
        guard showsWindow else {
            shown.append(Shown(message: message, detail: detail, clickable: onClick != nil))
            return
        }
        let view = ToastView(message: message, detail: detail, symbol: symbol)
        let hosting: NSView
        if let onClick {
            hosting = NSHostingView(rootView: view.contentShape(.rect).onTapGesture { [weak self] in
                onClick()
                self?.panel.orderOut(nil)
            })
        } else {
            hosting = NSHostingView(rootView: view)
        }
        panel.ignoresMouseEvents = onClick == nil
        let size = hosting.fittingSize
        panel.contentView = WindowBackground.make(cornerRadius: 14, material: .hudWindow, content: hosting)

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            // 放在屏幕下方、面板上沿以上，面板开着时也不会被挡住。
            let origin = NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.minY + PanelController.panelHeight + 40
            )
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
        }

        hideWork?.cancel()
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                self.panel.animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated {
                    // 淡出期间又显示了新提示时不要收起。
                    if self.panel.alphaValue == 0 { self.panel.orderOut(nil) }
                }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 + (onClick == nil ? Self.duration : Self.clickableDuration), execute: work)
    }
}

private struct ToastView: View {
    let message: String
    let detail: String?
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
            VStack(alignment: .leading, spacing: 2) {
                Text(message)
                    .font(.system(size: 14, weight: .semibold))
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .fixedSize()
    }
}

import AppKit
import PasteMeCore
import SwiftUI

/// 更新窗口里介绍的新版本（#88）。
struct UpdateOffer {
    let release: UpdateRelease
    /// 正在用的版本，开发版为 nil。
    let current: AppVersion?
    /// 这一版的变化。nil 是取不到（不显示变化区），`items` 为空是只修了问题。
    let changes: WhatsNew?
    /// 这台 Mac 上换不了应用的原因（`UpdateInstaller.unavailableReason`），能换时为 nil。
    let unavailableReason: String?
}

/// 更新窗口（#88）：先介绍新版本、问要不要安装，点了安装就在同一个窗口里换成下载和安装的进度。
/// 宽度固定，高度按内容定，不能拉伸。换好应用以后 PasteMe 退出，窗口跟着消失；失败或取消时 `Updater` 关掉它。
@MainActor
final class UpdateWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let updater: Updater

    init(updater: Updater, offer: UpdateOffer) {
        self.updater = updater
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init()
        window.title = "更新 PasteMe"
        window.isReleasedWhenClosed = false
        let controller = NSHostingController(rootView: UpdateWindowContent(updater: updater, offer: offer) { [weak self] in
            self?.close()
        })
        // 从介绍换成进度时窗口跟着内容变高、变矮。
        controller.sizingOptions = [.preferredContentSize]
        window.contentViewController = controller
        window.delegate = self
    }

    func show() {
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window.isVisible }

    func close() {
        window.delegate = nil
        window.close()
    }

    /// 介绍时关窗口等于「以后再说」；下载时关窗口等于取消；正在换应用时不让关。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        switch updater.step {
        case nil:
            return true
        case .downloading:
            updater.cancelInstall()
            return false
        case .checking, .installing:
            return false
        }
    }
}

/// 窗口的内容：还没开始安装时是介绍，开始后是进度。
struct UpdateWindowContent: View {
    let updater: Updater
    let offer: UpdateOffer
    let onClose: () -> Void

    var body: some View {
        if Self.showsProgress(updater.step) {
            UpdateProgressContent(step: updater.step, version: offer.release.version) { updater.cancelInstall() }
        } else {
            UpdateOfferContent(offer: offer) { choice in
                switch choice {
                case .install: updater.startInstall(offer.release)
                case .later: onClose()
                case .skip:
                    updater.skip(offer.release)
                    onClose()
                }
            }
        }
    }

    static func showsProgress(_ step: Updater.InstallStep?) -> Bool { step != nil }
}

/// 介绍新版本：一屏看完，只写中文，每条一句标题、一句怎么用（#88）。
///
/// 附件在安装前还没验签，所以变化只当纯文本显示（`Text(verbatim:)`，不解析 Markdown、没有链接和图片），
/// 图标取不到时退回统一的圆点。
struct UpdateOfferContent: View {
    enum Choice {
        case install
        case later
        case skip
    }

    let offer: UpdateOffer
    let onChoose: (Choice) -> Void

    static let width: CGFloat = 440
    /// 最多列几条，其余的只说「另有 N 项改进」，完整的内容留给装好后的「新功能」窗口（#87）。
    static let shownChanges = 3

    /// 变化区显示什么：前几条、还有几条没列出来、是不是只修了问题。`changes` 为 nil 时不显示变化区。
    struct Changes: Equatable {
        let shown: [WhatsNew.Item]
        let more: Int
        var fixesOnly: Bool { shown.isEmpty }
    }

    static func changes(_ whatsNew: WhatsNew?) -> Changes? {
        guard let whatsNew else { return nil }
        let shown = Array(whatsNew.items.prefix(shownChanges))
        return Changes(shown: shown, more: whatsNew.items.count - shown.count)
    }

    /// 标题下面那一行小字。
    static func subtitle(current: AppVersion?, unavailableReason: String?) -> String {
        if let unavailableReason {
            return "\(unavailableReason)，会下载安装包、核对签名后放进「下载」文件夹"
        }
        return "你在用 \(current.map(String.init(describing:)) ?? "开发版本") · 装好后自动重新打开，授权不变"
    }

    /// 变化前面的图标：取不到这个 SF Symbol（或者没写）时用统一的圆点。
    static func symbolName(_ name: String?) -> String {
        guard let name, NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil else { return "circle.fill" }
        return name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "PasteMe \(offer.release.version) 可以更新了")
                        .font(.headline)
                    Text(verbatim: Self.subtitle(current: offer.current, unavailableReason: offer.unavailableReason))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let changes = Self.changes(offer.changes) {
                Divider()
                changeList(changes)
            }
            HStack {
                Button("跳过这个版本") { onChoose(.skip) }
                    .buttonStyle(.borderless)
                Spacer()
                Button("以后再说") { onChoose(.later) }
                    .keyboardShortcut(.cancelAction)
                Button(offer.unavailableReason == nil ? "安装并重新打开" : "下载安装包") { onChoose(.install) }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func changeList(_ changes: Changes) -> some View {
        if changes.fixesOnly {
            Text("这一版修复了一些问题")
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(changes.shown.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        let symbol = Self.symbolName(item.symbol)
                        Image(systemName: symbol)
                            .font(symbol == "circle.fill" ? .system(size: 6) : .body)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.title)
                                .fontWeight(.semibold)
                            if let detail = item.detail {
                                Text(verbatim: detail)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if changes.more > 0 {
                    Text("另有 \(changes.more) 项改进")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// 窗口的内容，只看现在是哪一步。
///
/// 窗口的大小在打开时按第一步（正在下载）定下来，之后不再变；说明文字固定留两行的高度，
/// 「正在安装」「正在检查」那两句较长的说明换行也放得下，不会被截成「…」。
struct UpdateProgressContent: View {
    let step: Updater.InstallStep?
    let version: AppVersion
    let onCancel: () -> Void

    static let width: CGFloat = 400
    static let padding: CGFloat = 20
    static let iconSize: CGFloat = 56
    static let spacing: CGFloat = 16
    /// 标题、进度条和说明文字可用的宽度。
    static let textWidth = width - padding * 2 - iconSize - spacing

    /// 下载完以后不能取消。
    private var isInstalling: Bool { step == .installing || step == .checking }

    var body: some View {
        HStack(alignment: .top, spacing: Self.spacing) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: Self.iconSize, height: Self.iconSize)
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.title(for: step, version: version))
                    .font(.headline)
                progress
                Self.detail(Self.detailText(for: step))
                HStack {
                    Spacer()
                    Button("取消", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(isInstalling)
                }
                .padding(.top, 4)
            }
        }
        .padding(Self.padding)
        .frame(width: Self.width)
    }

    static func title(for step: Updater.InstallStep?, version: AppVersion) -> String {
        switch step {
        case .checking: "正在检查 PasteMe \(version)"
        case .installing: "正在安装 PasteMe \(version)"
        case .downloading, nil: "正在下载 PasteMe \(version)"
        }
    }

    static func detailText(for step: Updater.InstallStep?) -> String {
        switch step {
        case .downloading(let received, let total?) where total > 0: "\(size(received)) / \(size(total))"
        case .downloading(let received, _): size(received)
        case .checking: "核对安装包里的应用，完成后放进「下载」文件夹并打开"
        case .installing, nil: "检查安装包并替换应用，完成后 PasteMe 会重新打开"
        }
    }

    @ViewBuilder private var progress: some View {
        if case .downloading(let received, let total?) = step, total > 0 {
            ProgressView(value: Double(min(received, total)), total: Double(total))
        } else {
            ProgressView().progressViewStyle(.linear)
        }
    }

    /// 说明文字：最多两行，一行时也占两行的高度。
    static func detail(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(2, reservesSpace: true)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

import AppKit
import Testing
@testable import PasteMeApp
import PasteMeCore

/// 设置窗口：开关存进 `Settings` 并通知应用，会删条目的操作先等确认，窗口大小固定。
@MainActor
@Suite final class SettingsWindowTests {
    let suiteName = "PasteMeTests.SettingsWindow.\(UUID().uuidString)"
    let settings: PasteMeCore.Settings
    let store: ClipStore
    let model: SettingsModel

    init() throws {
        settings = PasteMeCore.Settings(defaults: try #require(UserDefaults(suiteName: suiteName)))
        store = try ClipStore(path: ":memory:")
        model = SettingsModel(settings: settings, store: store, appNames: AppNames(store: store, settings: settings) { _ in [] })
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    /// 数不出要删多少条时不换期限：不然没确认就开始删（Codex 审计 PR #95）。
    @Test func aRetentionIsNotChosenWhenCountingFails() {
        model.reload()
        model.countUnpinned = { _ in throw URLError(.cannotOpenFile) }
        model.chooseRetention(.day)
        #expect(settings.historyRetention == .never && model.pendingRetention == nil)
    }

    /// #91、#86：Liquid Glass 开关通知应用换背景；自动安装只有打开了自动检查时才能打开。
    @Test func glassAndAutoInstallTogglesAreSavedAndPassedOn() {
        var glass: [Bool] = []
        var autoInstall: [Bool] = []
        model.onLiquidGlassChange = { glass.append($0) }
        model.onAutoInstallChange = { autoInstall.append($0) }
        model.reload()
        #expect(model.usesLiquidGlass && !model.installsUpdatesAutomatically)

        model.setUsesLiquidGlass(false)
        #expect(!settings.usesLiquidGlass && glass == [false])

        // 关掉自动检查时通知一次「自动安装不再有效」，之后打不开自动安装。
        model.setChecksForUpdates(false)
        model.setInstallsUpdatesAutomatically(true)
        #expect(!settings.installsUpdatesAutomatically && autoInstall == [false])
        model.setChecksForUpdates(true)
        model.setInstallsUpdatesAutomatically(true)
        #expect(settings.installsUpdatesAutomatically && model.installsUpdatesAutomatically && autoInstall == [false, true])
    }

    @Test func togglesAreSavedAndPassedOnToTheApp() {
        var sharing: [Bool] = []
        var imagesAsFiles: [Bool] = []
        var copyEdited: [Bool] = []
        var cursorStyles: [CursorStyle] = []
        var repeatActions: [PanelRepeatAction] = []
        var soundsPlayed = 0
        model.onScreenSharingChange = { sharing.append($0) }
        model.onImagesAsFilesChange = { imagesAsFiles.append($0) }
        model.onCopyEditedChange = { copyEdited.append($0) }
        model.onCursorStyleChange = { cursorStyles.append($0) }
        model.onPanelRepeatActionChange = { repeatActions.append($0) }
        model.onPlaySound = { soundsPlayed += 1 }

        model.setShowDuringScreenSharing(true)
        model.setPasteImagesAsFiles(true)
        model.setCopyEditedToClipboard(false)
        model.setCursorStyle(.flow)
        model.setPanelRepeatAction(.hidePanel)
        model.setLinkPreviewMode(.siteIcon)
        model.setPlaysSoundOnRecord(true)
        model.setPlaysSoundOnRecord(false)

        #expect(settings.showDuringScreenSharing && model.showDuringScreenSharing && sharing == [true])
        #expect(settings.pasteImagesAsFiles && model.pasteImagesAsFiles && imagesAsFiles == [true])
        #expect(!settings.copyEditedToClipboard && !model.copyEditedToClipboard && copyEdited == [false])
        #expect(settings.cursorStyle == .flow && model.cursorStyle == .flow && cursorStyles == [.flow])
        #expect(settings.panelRepeatAction == .hidePanel && model.panelRepeatAction == .hidePanel && repeatActions == [.hidePanel])
        #expect(settings.linkPreviewMode == .siteIcon && model.linkPreviewMode == .siteIcon)
        // 打开时先响一次，关掉时不响。
        #expect(!settings.playsSoundOnRecord && !model.playsSoundOnRecord && soundsPlayed == 1)
    }

    @Test func updateChecksCanBeTurnedOffAndRunByHand() {
        var checks: [String] = []
        model.onAutoUpdateChange = { checks.append("auto") }
        model.onCheckForUpdates = { checks.append("now") }
        var autoInstall: [Bool] = []
        model.onAutoInstallChange = { autoInstall.append($0) }
        model.reload()
        #expect(model.checksForUpdates)

        model.setChecksForUpdates(false)
        #expect(!settings.checksForUpdates && !model.checksForUpdates)
        // 自动安装只在打开了自动检查时有效：关掉自动检查时，正在进行的自动安装也取消（Codex 第三轮审查）。
        #expect(autoInstall == [false])
        // 重新打开时马上查一次（满一天才会真的去查）。
        model.setChecksForUpdates(true)
        model.checkForUpdates()
        #expect(settings.checksForUpdates && checks == ["auto", "now"])
    }

    @Test func filesAndFoldersOpenWithAnInstalledApp() {
        var changes: [String] = []
        model.onOpenAppsChange = { changes.append("\($0.rawValue) \($1.rawValue)") }
        model.isInstalled = { $0 == OpenApp.visualStudioCode.bundleID || $0 == OpenApp.ghostty.bundleID }

        model.setFolderApp(.visualStudioCode)
        model.setFileApp(.ghostty)
        // 没装 Cursor：不能选，设置不变。
        model.setFolderApp(.cursor)

        #expect(settings.folderApp == .visualStudioCode && model.folderApp == .visualStudioCode)
        #expect(settings.fileApp == .ghostty && model.fileApp == .ghostty)
        #expect(changes == ["systemDefault visualStudioCode", "ghostty visualStudioCode"])
        settings.folderApp = .systemDefault
        model.reload()
        #expect(model.folderApp == .systemDefault)
    }

    @Test func reloadReadsTheSettingsAndTheSystemState() {
        settings.pasteImagesAsFiles = true
        settings.historyRetention = .month
        model.loginItemEnabled = { true }
        model.isAccessibilityTrusted = { true }

        model.reload()

        #expect(model.pasteImagesAsFiles)
        #expect(model.historyRetention == .month)
        #expect(model.launchesAtLogin)
        #expect(model.accessibilityTrusted)
    }

    /// 打开登录项失败时，开关停在系统里实际的状态。
    @Test func launchAtLoginShowsTheRealStateWhenItFails() {
        struct Failure: Error {}
        var enabled = false
        model.loginItemEnabled = { enabled }
        model.setLoginItemEnabled = { _ in throw Failure() }
        model.setLaunchesAtLogin(true)
        #expect(!model.launchesAtLogin)

        model.setLoginItemEnabled = { enabled = $0 }
        model.setLaunchesAtLogin(true)
        #expect(model.launchesAtLogin)
    }

    /// 换成更短的期限、马上会删掉条目时先等确认，取消就什么都不变。
    @Test func aShorterRetentionThatDeletesEntriesAsksFirst() throws {
        try store.insert(ClipContent(kind: .text, text: "十天前"), source: nil, at: Date().addingTimeInterval(-10 * 24 * 60 * 60))
        try store.insert(ClipContent(kind: .text, text: "刚才"), source: nil)
        var cleared = 0
        model.onRetentionChange = { cleared += 1 }

        model.chooseRetention(.week)
        #expect(model.pendingRetention == SettingsModel.PendingRetention(retention: .week, count: 1))
        #expect(settings.historyRetention == .never && cleared == 0)
        model.cancelRetention()
        #expect(model.pendingRetention == nil && settings.historyRetention == .never)

        model.chooseRetention(.week)
        model.confirmRetention()
        #expect(model.pendingRetention == nil)
        #expect(settings.historyRetention == .week && model.historyRetention == .week && cleared == 1)

        // 没有要删的条目时直接生效。
        model.chooseRetention(.year)
        #expect(model.pendingRetention == nil && settings.historyRetention == .year && cleared == 2)
    }

    @Test func clearingTheHistoryAsksFirstAndKeepsPinnedEntries() throws {
        try store.insert(ClipContent(kind: .text, text: "随手复制的"), source: nil)
        let kept = try store.insert(ClipContent(kind: .text, text: "固定的"), source: nil)
        try store.pin(kept, to: try store.createPinboard(name: "工作", color: .blue).id)

        model.requestClearHistory()
        #expect(model.pendingClear == 1)
        model.cancelClearHistory()
        #expect(try store.items(matching: ClipQuery(limit: 10)).count == 2)

        model.requestClearHistory()
        model.confirmClearHistory()
        #expect(model.pendingClear == nil)
        #expect(try store.items(matching: ClipQuery(limit: 10)).map(\.preview) == ["固定的"])
    }

    /// 参照 Alcove 的设置窗口，大小固定：不能拉伸，换页时窗口也不跟着内容变大变小。
    @Test func theWindowHasAFixedSize() {
        let window = SettingsWindow(model: model).makeWindow()
        #expect(!window.styleMask.contains(.resizable))
        model.reload()
        for page in SettingsModel.Page.allCases {
            model.page = page
            // SwiftUI 在下一轮 run loop 才按新内容改窗口大小。
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            window.layoutIfNeeded()
            #expect(window.contentView?.frame.size == SettingsWindow.size, "\(page)")
        }
    }

    @Test func panelToggleCyclesPinboardsOrHidesAccordingToSetting() {
        // 面板没开（包括收起动画进行中）时总是呼出。
        #expect(PanelController.toggleOutcome(isVisible: false, hasPinboards: true, repeatAction: .cyclePinboard) == .show)
        #expect(PanelController.toggleOutcome(isVisible: false, hasPinboards: true, repeatAction: .hidePanel) == .show)

        // 默认「切换到下一个 Pinboard」：有 Pinboard 循环切换，没有 Pinboard 收起。
        #expect(PanelController.toggleOutcome(isVisible: true, hasPinboards: true, repeatAction: .cyclePinboard) == .nextTab)
        #expect(PanelController.toggleOutcome(isVisible: true, hasPinboards: false, repeatAction: .cyclePinboard) == .hide)

        // 选「收起面板」：不管有没有 Pinboard 都收起。
        #expect(PanelController.toggleOutcome(isVisible: true, hasPinboards: true, repeatAction: .hidePanel) == .hide)
        #expect(PanelController.toggleOutcome(isVisible: true, hasPinboards: false, repeatAction: .hidePanel) == .hide)
    }
}

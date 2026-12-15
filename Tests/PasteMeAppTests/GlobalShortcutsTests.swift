import AppKit
import Carbon.HIToolbox
import Testing
@testable import PasteMeApp
import PasteMeCore

/// 全局快捷键的显示、注册和在设置窗口里录制（#50）。
@MainActor
@Suite final class GlobalShortcutsTests {
    let suiteName = "PasteMeTests.GlobalShortcuts.\(UUID().uuidString)"
    let settings: PasteMeCore.Settings
    let store: ClipStore
    let model: SettingsModel
    var recording: [Bool] = []

    /// 美式键盘布局里的几个键。
    static func usLayout(_ keyCode: Int) -> String? {
        [kVK_ANSI_V: "v", kVK_ANSI_C: "c", kVK_ANSI_K: "k", kVK_ANSI_1: "1"][keyCode]
    }

    static let all: KeyCombo.Modifiers = [.control, .option, .shift, .command]
    static let optionCommandK = KeyCombo(keyCode: kVK_ANSI_K, modifiers: [.option, .command])

    init() throws {
        settings = PasteMeCore.Settings(defaults: try #require(UserDefaults(suiteName: suiteName)))
        store = try ClipStore(path: ":memory:")
        model = SettingsModel(settings: settings, store: store, appNames: AppNames(store: store, settings: settings) { _ in [] })
        model.onShortcutRecording = { [unowned self] in recording.append($0) }
        model.reload()
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    // MARK: 显示

    @Test func combosAreShownLikeSystemMenus() {
        #expect(GlobalAction.panel.defaultCombo.symbol(character: Self.usLayout) == "⇧⌘V")
        #expect(GlobalAction.pasteDecoded.defaultCombo.symbol(character: Self.usLayout) == "⌃⌥⌘V")
        #expect(GlobalAction.pasteStack.defaultCombo.symbol(character: Self.usLayout) == "⌃⇧⌘C")
        #expect(KeyCombo(keyCode: kVK_Space, modifiers: [.command, .option]).symbol(character: Self.usLayout) == "⌥⌘空格")
        #expect(KeyCombo(keyCode: kVK_F5, modifiers: [.control]).symbol(character: Self.usLayout) == "⌃F5")
        #expect(KeyCombo(keyCode: kVK_LeftArrow, modifiers: [.command]).symbol(character: Self.usLayout) == "⌘←")
        #expect(KeyCombo(keyCode: kVK_ANSI_1, modifiers: Self.all).symbol(character: Self.usLayout) == "⌃⌥⇧⌘1")
    }

    @Test func modifiersMatchCarbonAndAppKit() {
        #expect(GlobalAction.panel.defaultCombo.carbonModifiers == cmdKey | shiftKey)
        #expect(GlobalAction.pause.defaultCombo.carbonModifiers == cmdKey | shiftKey | controlKey)
        #expect(GlobalAction.panel.defaultCombo.keyCode == kVK_ANSI_V)
        #expect(GlobalAction.pasteDecoded.defaultCombo.keyCode == kVK_ANSI_V)
        #expect(GlobalAction.pasteStack.defaultCombo.keyCode == kVK_ANSI_C)
        #expect(PanelShortcutAction.previousTab.defaultCombo.keyCode == kVK_ANSI_LeftBracket)
        #expect(PanelShortcutAction.nextTab.defaultCombo.keyCode == kVK_ANSI_RightBracket)
        #expect(PanelShortcutAction.firstCard.defaultCombo.keyCode == kVK_LeftArrow)
        #expect(PanelShortcutAction.nextPage.defaultCombo.keyCode == kVK_RightArrow)
        #expect(PanelShortcutAction.showConversions.defaultCombo.keyCode == kVK_ANSI_T)
        #expect(Self.optionCommandK.modifierMask == [.option, .command])
        // 大写锁定和 fn 不算修饰键。
        #expect(KeyCombo(keyCode: UInt16(kVK_ANSI_K), flags: [.option, .command, .capsLock, .function]) == Self.optionCommandK)
    }

    @Test func theSystemIsAsked() {
        // 真实的键盘布局和系统快捷键：只检查取得到，具体的值随机器而变。
        #expect(KeyNames.layoutCharacter(for: kVK_ANSI_V)?.isEmpty == false)
        #expect(!SystemShortcuts.current().isEmpty)
    }

    @Test func systemShortcutsAreMatchedOnTheFourModifiers() {
        // 调度中心的 ⌃↑：系统记的修饰键里还带着 fn 那一位。
        let entries = [
            SystemShortcuts.Entry(keyCode: kVK_UpArrow, carbonModifiers: controlKey | 0x20000, enabled: true),
            SystemShortcuts.Entry(keyCode: kVK_Space, carbonModifiers: cmdKey, enabled: false),
        ]
        #expect(SystemShortcuts.contains(KeyCombo(keyCode: kVK_UpArrow, modifiers: [.control]), in: entries))
        #expect(!SystemShortcuts.contains(KeyCombo(keyCode: kVK_UpArrow, modifiers: [.control, .shift]), in: entries))
        // 关掉了的系统快捷键可以用。
        #expect(!SystemShortcuts.contains(KeyCombo(keyCode: kVK_Space, modifiers: [.command]), in: entries))
    }

    @Test func panelKeysAreRecognized() {
        #expect(PanelKeymap.isUsedByPanel(KeyCombo(keyCode: kVK_ANSI_P, modifiers: [.command])))
        #expect(PanelKeymap.isUsedByPanel(KeyCombo(keyCode: kVK_ANSI_1, modifiers: [.command, .shift])))
        #expect(!PanelKeymap.isUsedByPanel(GlobalAction.panel.defaultCombo))
        #expect(!PanelKeymap.isUsedByPanel(GlobalAction.pause.defaultCombo))
    }

    // MARK: 注册

    @Test func shortcutsAreRegisteredFromTheSettingsAndSuspendedWhileRecording() {
        // ⌃⌥⇧⌘F13…F16：不和常用快捷键、`HotKeyCenterTests` 用的键冲突。
        let combos = [kVK_F13, kVK_F14, kVK_F15, kVK_F16].map { KeyCombo(keyCode: $0, modifiers: Self.all) }
        for (action, combo) in zip(GlobalAction.allCases, combos) {
            settings.setShortcut(combo, for: action)
        }
        let shortcuts = GlobalShortcuts(settings: settings)
        for action in GlobalAction.allCases { shortcuts.set(action) {} }
        shortcuts.registerAll()
        #expect(shortcuts.failed.isEmpty)
        // 同一个进程里同一个组合不能注册两次：注册着时探针注册不上，暂停后能注册上。
        let probe = HotKeyCenter()
        #expect(probe.register(keyCode: kVK_F13, modifiers: combos[0].carbonModifiers) {} == nil)

        shortcuts.suspend()
        let id = probe.register(keyCode: kVK_F13, modifiers: combos[0].carbonModifiers) {}
        #expect(id != nil)
        if let id { probe.unregister(id) }

        shortcuts.resume()
        #expect(shortcuts.failed.isEmpty)
        #expect(probe.register(keyCode: kVK_F13, modifiers: combos[0].carbonModifiers) {} == nil)
    }

    // MARK: 录制

    @Test func aRecordedComboIsSavedAndRecordingEnds() {
        model.toggleRecording(.panel)
        #expect(model.recordingShortcut == .panel && recording == [true])

        model.recordKey(Self.optionCommandK)

        #expect(settings.shortcut(for: .panel) == Self.optionCommandK)
        #expect(model.shortcuts[.panel] == Self.optionCommandK)
        #expect(model.recordingShortcut == nil && recording == [true, false])
        #expect(model.shortcutNotes[.panel] == nil)
    }

    /// 录制时 esc 和 ⌫ 也是要录的键（#83），取消和清除用按钮。
    @Test func escapeAndDeleteAreRecordedAndButtonsCancelOrClear() {
        let escape = KeyCombo(keyCode: kVK_Escape, modifiers: [])
        let delete = KeyCombo(keyCode: kVK_Delete, modifiers: [])
        model.toggleRecording(.pause)
        model.recordKey(escape)
        #expect(settings.shortcut(for: .pause) == escape)
        #expect(model.recordingShortcut == nil && recording == [true, false])

        model.toggleRecording(.pasteStack)
        model.recordKey(delete)
        #expect(settings.shortcut(for: .pasteStack) == delete)

        // 再点一次录制框是取消。
        model.toggleRecording(.pause)
        model.toggleRecording(.pause)
        #expect(settings.shortcut(for: .pause) == escape && model.recordingShortcut == nil)

        model.toggleRecording(.pause)
        model.clearRecordingShortcut()
        #expect(settings.shortcut(for: .pause) == nil)
        #expect(model.shortcuts[.pause] == nil && model.recordingShortcut == nil)
    }

    /// 单个键、只加 ⇧ 的组合都能录成全局快捷键（#83）。F 键不会打字，没有提醒；字母会打进搜索框，有提醒。
    @Test func singleKeysAreSaved() {
        let f5 = KeyCombo(keyCode: kVK_F5, modifiers: [])
        model.toggleRecording(.panel)
        model.recordKey(f5)
        #expect(settings.shortcut(for: .panel) == f5)
        #expect(model.shortcutNotes[.panel] == nil)
        #expect(f5.symbol(character: Self.usLayout) == "F5")

        let v = KeyCombo(keyCode: kVK_ANSI_V, modifiers: [])
        model.toggleRecording(.panel)
        model.recordKey(v)
        #expect(settings.shortcut(for: .panel) == v)
        #expect(model.shortcutNotes[.panel] == .init(text: "面板打开时会覆盖面板内的功能", isProblem: false))
        #expect(v.symbol(character: Self.usLayout) == "V")

        let shiftK = KeyCombo(keyCode: kVK_ANSI_K, modifiers: [.shift])
        model.toggleRecording(.pause)
        model.recordKey(shiftK)
        #expect(settings.shortcut(for: .pause) == shiftK)
        #expect(shiftK.symbol(character: Self.usLayout) == "⇧K")
        #expect(KeyCombo(keyCode: kVK_Space, modifiers: []).symbol(character: Self.usLayout) == "空格")
        #expect(KeyCombo(keyCode: kVK_Escape, modifiers: []).symbol(character: Self.usLayout) == "Esc")
    }

    @Test func badCombosAreExplainedAndRecordingGoesOn() {
        model.toggleRecording(.panel)

        model.recordKey(GlobalAction.pasteStack.defaultCombo)
        #expect(model.shortcutNotes[.panel]?.text == "和「开启或退出 Paste Stack」的快捷键相同")

        // 都没有保存，还在录制。
        #expect(settings.shortcut(for: .panel) == GlobalAction.panel.defaultCombo)
        #expect(model.recordingShortcut == .panel && recording == [true])

        // 取消后去掉原因。
        model.cancelRecording()
        #expect(model.shortcutNotes[.panel] == nil)
    }

    /// 和系统快捷键相同时先说明、接着录；用户点「仍然使用」才保存，面板内快捷键也一样。
    @Test func systemShortcutsAreSavedOnlyWhenTheUserAccepts() {
        let commandSpace = KeyCombo(keyCode: kVK_Space, modifiers: [.command])
        model.isReservedBySystem = { $0 == commandSpace }
        model.toggleRecording(.panel)
        model.recordKey(commandSpace)
        #expect(model.shortcutNotes[.panel] == .init(text: SettingsModel.systemConflictNote, isProblem: true))
        #expect(model.systemConflict == .init(target: .global(.panel), combo: commandSpace))
        #expect(settings.shortcut(for: .panel) == GlobalAction.panel.defaultCombo)
        #expect(model.recordingShortcut == .panel)

        // 接着按了别的键：不再等这一个。
        model.recordKey(Self.optionCommandK)
        #expect(model.systemConflict == nil && settings.shortcut(for: .panel) == Self.optionCommandK)

        model.toggleRecording(.panel)
        model.recordKey(commandSpace)
        model.acceptSystemConflict()
        #expect(settings.shortcut(for: .panel) == commandSpace && model.recordingShortcut == nil)
        #expect(model.shortcutNotes[.panel] == .init(text: SettingsModel.acceptedSystemConflictNote, isProblem: false))

        // 取消录制时也不再等。
        model.toggleRecording(.pause)
        model.recordKey(commandSpace)
        #expect(model.shortcutNotes[.pause]?.text == "和「呼出或收起面板」的快捷键相同" && model.systemConflict == nil)
        model.cancelRecording()

        model.toggleRecording(.previousTab)
        let commandTab = KeyCombo(keyCode: kVK_Tab, modifiers: [.command])
        model.isReservedBySystem = { $0 == commandTab }
        model.recordKey(commandTab)
        #expect(model.systemConflict?.target == .panel(.previousTab))
        model.cancelRecording()
        #expect(model.systemConflict == nil && settings.shortcut(for: .previousTab) == PanelShortcutAction.previousTab.defaultCombo)

        model.toggleRecording(.previousTab)
        model.recordKey(commandTab)
        model.acceptSystemConflict()
        #expect(settings.shortcut(for: .previousTab) == commandTab)
        #expect(model.panelShortcutNotes[.previousTab]?.isProblem == false)
    }

    /// 全局快捷键和系统、面板里的按键都相同，点了「仍然使用」：两条提醒都留着（Codex 第四轮审查）。
    @Test func acceptingASystemConflictKeepsThePanelNote() {
        let controlSpace = KeyCombo(keyCode: kVK_Space, modifiers: [.control])
        model.isReservedBySystem = { $0 == controlSpace }
        model.toggleRecording(.pasteStack)
        model.recordKey(controlSpace)
        model.acceptSystemConflict()
        #expect(settings.shortcut(for: .pasteStack) == controlSpace)
        let note = model.shortcutNotes[.pasteStack]
        #expect(note?.isProblem == false)
        #expect(note?.text.contains(SettingsModel.acceptedSystemConflictNote) == true)
        #expect(note?.text.contains("面板打开时会覆盖面板内的功能") == true)
    }

    /// 反过来录面板内快捷键：和系统、全局快捷键都相同，点了「仍然使用」：两条提醒都留着（Codex 第五轮审查）。
    @Test func acceptingASystemConflictForAPanelShortcutKeepsTheGlobalNote() {
        let commandSpace = KeyCombo(keyCode: kVK_Space, modifiers: [.command])
        model.isReservedBySystem = { $0 == commandSpace }
        model.toggleRecording(.panel)
        model.recordKey(commandSpace)
        model.acceptSystemConflict()
        model.toggleRecording(.previousTab)
        model.recordKey(commandSpace)
        model.acceptSystemConflict()
        #expect(settings.shortcut(for: .previousTab) == commandSpace)
        let note = model.panelShortcutNotes[.previousTab]
        #expect(note?.isProblem == false)
        #expect(note?.text.contains(SettingsModel.acceptedSystemConflictNote) == true)
        #expect(note?.text.contains("与全局快捷键") == true)
    }

    @Test func aPanelKeyIsSavedWithAWarning() {
        model.toggleRecording(.pasteStack)
        model.recordKey(KeyCombo(keyCode: kVK_ANSI_P, modifiers: [.command]))
        #expect(settings.shortcut(for: .pasteStack) == KeyCombo(keyCode: kVK_ANSI_P, modifiers: [.command]))
        #expect(model.shortcutNotes[.pasteStack] == .init(text: "面板打开时会覆盖面板内的功能", isProblem: false))
    }

    @Test func resettingGoesBackToTheDefaultUnlessItIsTaken() {
        var changes = 0
        model.onShortcutChange = { changes += 1 }
        settings.setShortcut(Self.optionCommandK, for: .panel)
        settings.setShortcut(GlobalAction.panel.defaultCombo, for: .pause)
        model.reload()

        // ⇧⌘V 现在是暂停的快捷键，呼出面板不能恢复成它。
        model.resetShortcut(.panel)
        #expect(settings.shortcut(for: .panel) == Self.optionCommandK)
        #expect(model.shortcutNotes[.panel]?.text == "和「暂停或恢复记录」的快捷键相同")

        model.resetShortcut(.pause)
        model.resetShortcut(.panel)
        #expect(settings.shortcut(for: .panel) == GlobalAction.panel.defaultCombo)
        #expect(settings.shortcut(for: .pause) == GlobalAction.pause.defaultCombo)
        #expect(model.shortcutNotes.isEmpty && changes == 2)
    }

    @Test func switchingPagesCancelsRecording() {
        model.toggleRecording(.panel)
        model.page = .panel
        #expect(model.recordingShortcut == nil && recording == [true, false])
    }

    @Test func shortcutsThatDidNotRegisterAreShown() {
        model.failedShortcuts = { [.pause] }
        model.reload()
        #expect(model.shortcutNotes[.pause] == .init(text: SettingsModel.notRegisteredNote, isProblem: true))
    }

    @Test func panelShortcutsCanBeRecordedResetAndCheckedAgainstFixedAndGlobalKeys() {
        var panelChanges: [[PanelShortcutAction: KeyCombo]] = []
        model.onPanelShortcutChange = { panelChanges.append($0) }

        let controlShiftTab = KeyCombo(keyCode: kVK_Tab, modifiers: [.control, .shift])
        let controlTab = KeyCombo(keyCode: kVK_Tab, modifiers: [.control])
        let commandC = KeyCombo(keyCode: kVK_ANSI_C, modifiers: [.command])

        model.toggleRecording(.previousTab)
        #expect(model.recordingPanelShortcut == .previousTab)

        // 录成面板占用的 ⌘C、单按的 ←、↩：提示冲突，不保存，继续录制。
        model.recordKey(KeyCombo(keyCode: kVK_LeftArrow, modifiers: []))
        #expect(model.panelShortcutNotes[.previousTab] == .init(text: "和面板里的「选择卡片」快捷键相同", isProblem: true))
        model.recordKey(KeyCombo(keyCode: kVK_Return, modifiers: []))
        #expect(model.panelShortcutNotes[.previousTab] == .init(text: "和面板里的「粘贴」快捷键相同", isProblem: true))
        // `@` 候选列表开着时 Tab 先给候选列表（Codex 第二轮审计）。
        model.recordKey(KeyCombo(keyCode: kVK_Tab, modifiers: []))
        #expect(model.panelShortcutNotes[.previousTab] == .init(text: "和面板里的「选中候选项」快捷键相同", isProblem: true))
        model.recordKey(commandC)
        #expect(model.panelShortcutNotes[.previousTab] == .init(text: "和面板里的「拷贝」快捷键相同", isProblem: true))
        // ⌘← 是「选中第一张卡片」的（#90）。
        model.recordKey(PanelShortcutAction.firstCard.defaultCombo)
        #expect(model.panelShortcutNotes[.previousTab]?.text == "和「选中第一张卡片」的快捷键相同")
        #expect(settings.shortcut(for: .previousTab) == PanelShortcutAction.previousTab.defaultCombo)
        #expect(model.recordingPanelShortcut == .previousTab)

        // 录成 ⌃⇧Tab、⌃Tab 和 ⌥T。
        let optionT = KeyCombo(keyCode: kVK_ANSI_T, modifiers: [.option])
        model.recordKey(controlShiftTab)
        model.toggleRecording(.nextTab)
        model.recordKey(controlTab)
        model.toggleRecording(.showConversions)
        model.recordKey(optionT)
        #expect(settings.shortcut(for: .previousTab) == controlShiftTab)
        #expect(settings.shortcut(for: .nextTab) == controlTab)
        #expect(settings.shortcut(for: .showConversions) == optionT)
        var expected = PanelKeymap.defaultShortcuts
        expected[.previousTab] = controlShiftTab
        expected[.nextTab] = controlTab
        expected[.showConversions] = optionT
        #expect(panelChanges.last == expected)

        // 录成和全局快捷键相同的组合时保存并给出提醒。
        model.toggleRecording(.nextTab)
        model.recordKey(GlobalAction.panel.defaultCombo)
        #expect(settings.shortcut(for: .nextTab) == GlobalAction.panel.defaultCombo)
        #expect(model.panelShortcutNotes[.nextTab] == .init(
            text: "与全局快捷键「呼出或收起面板」冲突，会被优先拦截",
            isProblem: false
        ))

        // 恢复默认后回到 ⌘[、⌘]、⌘T。
        model.resetShortcut(.previousTab)
        model.resetShortcut(.nextTab)
        model.resetShortcut(.showConversions)
        #expect(settings.shortcut(for: .previousTab) == PanelShortcutAction.previousTab.defaultCombo)
        #expect(settings.shortcut(for: .nextTab) == PanelShortcutAction.nextTab.defaultCombo)
        #expect(settings.shortcut(for: .showConversions) == PanelShortcutAction.showConversions.defaultCombo)
        #expect(model.panelShortcutNotes.isEmpty)
    }
}

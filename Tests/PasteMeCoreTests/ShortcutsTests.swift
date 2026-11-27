import Foundation
import Testing
@testable import PasteMeCore

/// 全局快捷键的保存和录制时的检查（#50）。
@Suite final class ShortcutsTests {
    let suiteName = "PasteMeTests.Shortcuts.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }

    static let optionCommandK = KeyCombo(keyCode: 40, modifiers: [.option, .command])

    @Test func shortcutsStartAtTheirDefaults() {
        let settings = Settings(defaults: defaults)
        for action in GlobalAction.allCases {
            #expect(settings.shortcut(for: action) == action.defaultCombo)
        }
        #expect(GlobalAction.panel.defaultCombo == KeyCombo(keyCode: 9, modifiers: [.shift, .command]))
        #expect(GlobalAction.pasteDecoded.defaultCombo == KeyCombo(keyCode: 9, modifiers: [.control, .option, .command]))
        // 四个全局快捷键的默认组合互不重复。
        #expect(Set(GlobalAction.allCases.map(\.defaultCombo)).count == GlobalAction.allCases.count)

        for action in PanelShortcutAction.allCases {
            #expect(settings.shortcut(for: action) == action.defaultCombo)
        }
        // #90：切换标签是 ⌘[ ⌘]，⌘← ⌘→ 到开头、末尾，⌥← ⌥→ 翻一屏。
        #expect(PanelShortcutAction.previousTab.defaultCombo == KeyCombo(keyCode: 33, modifiers: [.command]))
        #expect(PanelShortcutAction.nextTab.defaultCombo == KeyCombo(keyCode: 30, modifiers: [.command]))
        #expect(PanelShortcutAction.firstCard.defaultCombo == KeyCombo(keyCode: 123, modifiers: [.command]))
        #expect(PanelShortcutAction.lastCard.defaultCombo == KeyCombo(keyCode: 124, modifiers: [.command]))
        #expect(PanelShortcutAction.previousPage.defaultCombo == KeyCombo(keyCode: 123, modifiers: [.option]))
        #expect(PanelShortcutAction.nextPage.defaultCombo == KeyCombo(keyCode: 124, modifiers: [.option]))
        #expect(PanelShortcutAction.showConversions.defaultCombo == KeyCombo(keyCode: 17, modifiers: [.command]))
        #expect(Set(PanelShortcutAction.allCases.map(\.defaultCombo)).count == PanelShortcutAction.allCases.count)
    }

    /// 升级到 #90 以后：没改过的命令跟着新的默认值走，改过的不动；用户给别的命令录过的组合正好是新命令的默认值时，
    /// 用户的设置优先，新命令没有快捷键。
    @Test func oldCustomPanelShortcutsAreKeptAndWinOverNewDefaults() {
        let commandLeft = KeyCombo(keyCode: 123, modifiers: [.command])
        let controlTab = KeyCombo(keyCode: 48, modifiers: [.control])
        let settings = Settings(defaults: defaults)
        settings.setShortcut(commandLeft, for: .previousTab)
        settings.setShortcut(controlTab, for: .nextTab)

        let reread = Settings(defaults: defaults)
        #expect(reread.shortcut(for: .previousTab) == commandLeft)
        #expect(reread.shortcut(for: .nextTab) == controlTab)
        #expect(reread.shortcut(for: .firstCard) == nil)
        #expect(reread.shortcut(for: .lastCard) == PanelShortcutAction.lastCard.defaultCombo)
        #expect(reread.shortcut(for: .nextPage) == PanelShortcutAction.nextPage.defaultCombo)

        // 用户把切换标签改回去以后，新命令拿回自己的默认值。
        settings.resetShortcut(for: .previousTab)
        #expect(Settings(defaults: defaults).shortcut(for: .firstCard) == commandLeft)
    }

    @Test func aRecordedShortcutPersists() {
        Settings(defaults: defaults).setShortcut(Self.optionCommandK, for: .panel)
        #expect(Settings(defaults: defaults).shortcut(for: .panel) == Self.optionCommandK)
        #expect(Settings(defaults: defaults).shortcut(for: .pause) == GlobalAction.pause.defaultCombo)
    }

    @Test func clearingAndResetting() {
        let settings = Settings(defaults: defaults)
        settings.setShortcut(nil, for: .pasteStack)
        #expect(Settings(defaults: defaults).shortcut(for: .pasteStack) == nil)
        settings.resetShortcut(for: .pasteStack)
        #expect(Settings(defaults: defaults).shortcut(for: .pasteStack) == GlobalAction.pasteStack.defaultCombo)
    }

    @Test func unreadableValuesFallBackToTheDefault() {
        defaults.set(["keyCode": "v"], forKey: "shortcut.panel")
        defaults.set("⇧⌘V", forKey: "shortcut.pause")
        #expect(Settings(defaults: defaults).shortcut(for: .panel) == GlobalAction.panel.defaultCombo)
        #expect(Settings(defaults: defaults).shortcut(for: .pause) == GlobalAction.pause.defaultCombo)
    }

    private func problem(_ combo: KeyCombo, for action: GlobalAction = .panel, reserved: Set<KeyCombo> = []) -> String? {
        let current = Dictionary(uniqueKeysWithValues: GlobalAction.allCases.map { ($0, $0.defaultCombo) })
        return ShortcutRules.problem(with: combo, for: action, current: current, isReservedBySystem: reserved.contains)
    }

    /// 任何单个键和只加 ⇧ 的组合都能录（#83）。键码：V 9、1 18、← 123、空格 49、esc 53、⌫ 51、F5 96。
    @Test func anySingleKeyOrShiftComboIsAccepted() {
        for keyCode in [9, 18, 123, 49, 53, 51, 96] {
            #expect(problem(KeyCombo(keyCode: keyCode, modifiers: [])) == nil)
        }
        #expect(problem(KeyCombo(keyCode: 9, modifiers: [.shift])) == nil)
        #expect(problem(KeyCombo(keyCode: 9, modifiers: [.control])) == nil)
        #expect(problem(Self.optionCommandK) == nil)
    }

    @Test func singleKeysStillClashWithOtherActionsAndTheSystem() {
        let f5 = KeyCombo(keyCode: 96, modifiers: [])
        var current = Dictionary(uniqueKeysWithValues: GlobalAction.allCases.map { ($0, $0.defaultCombo) })
        current[.pause] = f5
        #expect(ShortcutRules.problem(with: f5, for: .panel, current: current, isReservedBySystem: { _ in false })
            == "和「暂停或恢复记录」的快捷键相同")
        #expect(problem(f5, reserved: [f5]) == "系统已经用了这个组合")
    }

    @Test func twoActionsCannotShareAShortcut() {
        #expect(problem(GlobalAction.pause.defaultCombo, for: .panel) == "和「暂停或恢复记录」的快捷键相同")
        // 录回自己现在的组合不算重复。
        #expect(problem(GlobalAction.panel.defaultCombo, for: .panel) == nil)
    }

    @Test func systemShortcutsAreRejected() {
        let commandSpace = KeyCombo(keyCode: 49, modifiers: [.command])
        #expect(problem(commandSpace, reserved: [commandSpace]) == "系统已经用了这个组合")
    }

    @Test func panelShortcutsPersistClearResetAndValidate() {
        let commandLeftBracket = KeyCombo(keyCode: 33, modifiers: [.command])
        let commandC = KeyCombo(keyCode: 8, modifiers: [.command])
        let settings = Settings(defaults: defaults)

        settings.setShortcut(commandLeftBracket, for: .previousTab)
        #expect(Settings(defaults: defaults).shortcut(for: .previousTab) == commandLeftBracket)
        settings.setShortcut(nil, for: .previousTab)
        #expect(Settings(defaults: defaults).shortcut(for: .previousTab) == nil)
        settings.resetShortcut(for: .previousTab)
        #expect(Settings(defaults: defaults).shortcut(for: .previousTab) == PanelShortcutAction.previousTab.defaultCombo)

        defaults.set(["keyCode": "bad"], forKey: "panelShortcut.nextTab")
        #expect(Settings(defaults: defaults).shortcut(for: .nextTab) == PanelShortcutAction.nextTab.defaultCombo)

        let current = Dictionary(uniqueKeysWithValues: PanelShortcutAction.allCases.map { ($0, $0.defaultCombo) })
        #expect(ShortcutRules.problem(
            with: KeyCombo(keyCode: 33, modifiers: []),
            for: .previousTab,
            current: current,
            fixedTitle: { _ in nil },
            isReservedBySystem: { _ in false }
        ) == nil)
        #expect(ShortcutRules.problem(
            with: PanelShortcutAction.nextTab.defaultCombo,
            for: .previousTab,
            current: current,
            fixedTitle: { _ in nil },
            isReservedBySystem: { _ in false }
        ) == "和「切换到下一个标签」的快捷键相同")
        #expect(ShortcutRules.problem(
            with: commandC,
            for: .previousTab,
            current: current,
            fixedTitle: { $0 == commandC ? "拷贝" : nil },
            isReservedBySystem: { _ in false }
        ) == "和面板里的「拷贝」快捷键相同")
    }
}

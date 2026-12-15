import Carbon.HIToolbox
import PasteMeCore
import Testing
@testable import PasteMeApp

@Suite struct PanelKeymapTests {
    static let searching = PanelContext(focus: .search, queryIsEmpty: false, canUndoDelete: true)
    static let searchEmpty = PanelContext(focus: .search, queryIsEmpty: true, canUndoDelete: true)
    static let onCards = PanelContext(focus: .cards, queryIsEmpty: false, canUndoDelete: true)

    static let commandDelete = PanelKey(keyCode: kVK_Delete, command: true, characters: "\u{7f}")
    static let commandZ = PanelKey(keyCode: kVK_ANSI_Z, command: true, characters: "z")
    static let left = PanelKey(keyCode: kVK_LeftArrow, characters: "\u{F702}")
    static let right = PanelKey(keyCode: kVK_RightArrow, characters: "\u{F703}")

    private func action(_ key: PanelKey, _ context: PanelContext) -> PanelKeyAction {
        PanelKeymap.action(for: key, in: context)
    }

    // MARK: 焦点在搜索框

    @Test func commandDeleteInSearchFieldEditsTextInsteadOfDeletingClip() {
        #expect(action(Self.commandDelete, Self.searching) == .passThrough)
        #expect(action(Self.commandDelete, Self.searchEmpty) == .passThrough)
    }

    @Test func commandZInSearchFieldUndoesTyping() {
        #expect(action(Self.commandZ, Self.searching) == .passThrough)
    }

    @Test func arrowsMoveCursorWhenSearchHasText() {
        #expect(action(Self.left, Self.searching) == .passThrough)
        #expect(action(Self.right, Self.searching) == .passThrough)
    }

    @Test func arrowsSelectCardsWhenSearchIsEmpty() {
        #expect(action(Self.left, Self.searchEmpty) == .run(.moveSelection(by: -1)))
        #expect(action(Self.right, Self.searchEmpty) == .run(.moveSelection(by: 1)))
    }

    @Test func downArrowMovesFocusToCards() {
        #expect(action(PanelKey(keyCode: kVK_DownArrow), Self.searching) == .run(.focus(.cards)))
    }

    @Test func typingInSearchFieldPassesThrough() {
        #expect(action(PanelKey(keyCode: kVK_ANSI_A, characters: "a"), Self.searching) == .passThrough)
    }

    // MARK: 焦点在卡片列表

    @Test func commandDeleteOnCardsDeletesSelectedClip() {
        #expect(action(Self.commandDelete, Self.onCards) == .run(.deleteSelected))
    }

    @Test func commandZOnCardsUndoesDelete() {
        #expect(action(Self.commandZ, Self.onCards) == .run(.undoDelete))
    }

    @Test func commandZOnCardsWithNothingToUndoPassesThrough() {
        var context = Self.onCards
        context.canUndoDelete = false
        #expect(action(Self.commandZ, context) == .passThrough)
    }

    @Test func commandShiftZIsNotUndo() {
        var key = Self.commandZ
        key.shift = true
        #expect(action(key, Self.onCards) == .passThrough)
    }

    @Test func arrowsOnCardsMoveSelectionEvenWithSearchText() {
        #expect(action(Self.left, Self.onCards) == .run(.moveSelection(by: -1)))
        #expect(action(Self.right, Self.onCards) == .run(.moveSelection(by: 1)))
    }

    @Test func upArrowReturnsFocusToSearch() {
        #expect(action(PanelKey(keyCode: kVK_UpArrow), Self.onCards) == .run(.focus(.search)))
    }

    @Test func typingOnCardsGoesToSearchField() {
        #expect(action(PanelKey(keyCode: kVK_ANSI_A, characters: "a"), Self.onCards) == .focusSearchThenPassThrough)
        #expect(action(PanelKey(keyCode: kVK_ANSI_A, shift: true, characters: "A"), Self.onCards) == .focusSearchThenPassThrough)
        #expect(action(PanelKey(keyCode: kVK_Delete, characters: "\u{7f}"), Self.onCards) == .focusSearchThenPassThrough)
    }

    @Test func nonTextKeysOnCardsStayOnCards() {
        #expect(action(PanelKey(keyCode: kVK_Tab, characters: "\t"), Self.onCards) == .passThrough)
        #expect(action(PanelKey(keyCode: kVK_F5, characters: "\u{F708}"), Self.onCards) == .passThrough)
        #expect(action(PanelKey(keyCode: kVK_ANSI_A, command: true, characters: "a"), Self.onCards) == .passThrough)
    }

    // MARK: @ 的候选列表

    static let suggesting = PanelContext(focus: .search, queryIsEmpty: false, canUndoDelete: true, suggestionsShown: true)

    @Test func arrowsReturnAndEscapeWorkTheSuggestionList() {
        #expect(action(PanelKey(keyCode: kVK_DownArrow), Self.suggesting) == .run(.moveSuggestion(by: 1)))
        #expect(action(PanelKey(keyCode: kVK_UpArrow), Self.suggesting) == .run(.moveSuggestion(by: -1)))
        #expect(action(PanelKey(keyCode: kVK_Return, characters: "\r"), Self.suggesting) == .run(.acceptSuggestion))
        #expect(action(PanelKey(keyCode: kVK_Tab, characters: "\t"), Self.suggesting) == .run(.acceptSuggestion))
        #expect(action(PanelKey(keyCode: kVK_Escape, characters: "\u{1b}"), Self.suggesting) == .run(.dismissSuggestions))
    }

    @Test func otherKeysWorkAsUsualWhileSuggesting() {
        #expect(action(Self.left, Self.suggesting) == .passThrough)
        #expect(action(PanelKey(keyCode: kVK_ANSI_W, characters: "w"), Self.suggesting) == .passThrough)
        let commandTwo = PanelKey(keyCode: kVK_ANSI_2, command: true, characters: "2")
        #expect(action(commandTwo, Self.suggesting) == .run(.pasteAt(index: 1, .original)))
    }

    // MARK: 输入法组字

    @Test func keysGoToTheInputMethodWhileComposing() {
        var composing = Self.searchEmpty
        composing.composing = true
        composing.suggestionsShown = true
        #expect(action(PanelKey(keyCode: kVK_Return, characters: "\r"), composing) == .passThrough)
        #expect(action(PanelKey(keyCode: kVK_Escape, characters: "\u{1b}"), composing) == .passThrough)
        #expect(action(Self.left, composing) == .passThrough)
        #expect(action(PanelKey(keyCode: kVK_DownArrow), composing) == .passThrough)
    }

    // MARK: 两种焦点下相同

    @Test func escapeClearsSearchFirstThenCloses() {
        let escape = PanelKey(keyCode: kVK_Escape, characters: "\u{1b}")
        #expect(action(escape, Self.searching) == .run(.clearSearch))
        #expect(action(escape, Self.onCards) == .run(.clearSearch))
        #expect(action(escape, Self.searchEmpty) == .run(.close))
    }

    @Test func escapeClearsFiltersBeforeClosing() {
        let escape = PanelKey(keyCode: kVK_Escape, characters: "\u{1b}")
        var filtered = Self.searchEmpty
        filtered.filtersActive = true
        #expect(action(escape, filtered) == .run(.clearSearch))
    }

    @Test func returnPastesInBothFocuses() {
        let enter = PanelKey(keyCode: kVK_Return, characters: "\r")
        #expect(action(enter, Self.searching) == .run(.paste(.original)))
        #expect(action(enter, Self.onCards) == .run(.paste(.original)))
        var shiftEnter = enter
        shiftEnter.shift = true
        #expect(action(shiftEnter, Self.onCards) == .run(.paste(.plainText)))
    }

    @Test func commandDigitPastesNthItem() {
        let commandThree = PanelKey(keyCode: kVK_ANSI_3, command: true, characters: "3")
        #expect(action(commandThree, Self.searching) == .run(.pasteAt(index: 2, .original)))
        var shifted = commandThree
        shifted.shift = true
        shifted.characters = "#"
        #expect(action(shifted, Self.onCards) == .run(.pasteAt(index: 2, .plainText)))
    }

    @Test func hintsShowWithCommandOrShiftCommandOnly() {
        #expect(PanelKeymap.showsShortcutHints(command: true, option: false, control: false))
        #expect(!PanelKeymap.showsShortcutHints(command: false, option: false, control: false))
        #expect(!PanelKeymap.showsShortcutHints(command: true, option: true, control: false))
        #expect(!PanelKeymap.showsShortcutHints(command: true, option: false, control: true))
    }

    // MARK: 预览、Pinboard、新建（#9 #10）

    static let space = PanelKey(keyCode: kVK_Space, characters: " ")

    @Test func spaceOnCardsOpensThePreviewButTypesInTheSearchField() {
        #expect(action(Self.space, Self.onCards) == .run(.togglePreview))
        #expect(action(Self.space, Self.searching) == .passThrough)
    }

    @Test func spaceAndEscapeCloseThePreview() {
        var previewing = Self.onCards
        previewing.previewShown = true
        let escape = PanelKey(keyCode: kVK_Escape, characters: "\u{1b}")
        #expect(action(Self.space, previewing) == .run(.closePreview))
        #expect(action(escape, previewing) == .run(.closePreview))
        // 预览开着时照常换卡片、粘贴。
        #expect(action(Self.right, previewing) == .run(.moveSelection(by: 1)))
        #expect(action(PanelKey(keyCode: kVK_Return, characters: "\r"), previewing) == .run(.paste(.original)))

        // 打字进了搜索框以后，空格是空格，esc 先关预览。
        var searching = Self.searching
        searching.previewShown = true
        #expect(action(Self.space, searching) == .passThrough)
        #expect(action(escape, searching) == .run(.closePreview))
    }

    /// #90：⌘[ ⌘] 切换标签，搜索框里有文字时也能用（没有编辑文字的含义）。
    @Test func commandBracketsSwitchTabsEvenWhileSearching() {
        let commandLeftBracket = PanelKey(keyCode: kVK_ANSI_LeftBracket, command: true, characters: "[")
        let commandRightBracket = PanelKey(keyCode: kVK_ANSI_RightBracket, command: true, characters: "]")
        #expect(action(commandLeftBracket, Self.onCards) == .run(.switchTab(by: -1)))
        #expect(action(commandRightBracket, Self.searchEmpty) == .run(.switchTab(by: 1)))
        #expect(action(commandRightBracket, Self.searching) == .run(.switchTab(by: 1)))
    }

    /// #90：⌘← 到第一张，⌥← ⌥→ 翻一屏；搜索框里有文字时交给搜索框移动插入点，和 ← → 一样。
    @Test func commandAndOptionArrowsJumpLikeArrowsSelectCards() {
        let commandLeft = PanelKey(keyCode: kVK_LeftArrow, command: true, characters: "\u{F702}")
        let commandRight = PanelKey(keyCode: kVK_RightArrow, command: true, characters: "\u{F703}")
        let optionLeft = PanelKey(keyCode: kVK_LeftArrow, option: true, characters: "\u{F702}")
        let optionRight = PanelKey(keyCode: kVK_RightArrow, option: true, characters: "\u{F703}")
        #expect(action(commandLeft, Self.onCards) == .run(.selectFirst))
        #expect(action(optionLeft, Self.onCards) == .run(.movePage(by: -1)))
        #expect(action(optionRight, Self.onCards) == .run(.movePage(by: 1)))
        #expect(action(commandLeft, Self.searchEmpty) == .run(.selectFirst))
        for key in [commandLeft, commandRight, optionLeft, optionRight] {
            #expect(action(key, Self.searching) == .passThrough)
        }
        // ⌘→ 默认没有分配给命令，和 → 一样移一张（#69 的规则）；录成别的命令的快捷键时执行那个命令。
        #expect(action(commandRight, Self.onCards) == .run(.moveSelection(by: 1)))
        #expect(action(commandRight, Self.searchEmpty) == .run(.moveSelection(by: 1)))
        var shortcuts = PanelKeymap.defaultShortcuts
        shortcuts[.nextTab] = KeyCombo(keyCode: kVK_RightArrow, modifiers: [.command])
        #expect(PanelKeymap.action(for: commandRight, in: Self.onCards, shortcuts: shortcuts) == .run(.switchTab(by: 1)))
    }

    /// #83：面板内快捷键录成单个字母后，面板里按它执行命令，搜索框里有文字时也不再打进去。
    @Test func aSingleLetterPanelShortcutRunsInsteadOfTyping() {
        var shortcuts = PanelKeymap.defaultShortcuts
        shortcuts[.nextTab] = KeyCombo(keyCode: kVK_ANSI_Q, modifiers: [])
        let q = PanelKey(keyCode: kVK_ANSI_Q, characters: "q")
        #expect(PanelKeymap.action(for: q, in: Self.onCards, shortcuts: shortcuts) == .run(.switchTab(by: 1)))
        #expect(PanelKeymap.action(for: q, in: Self.searching, shortcuts: shortcuts) == .run(.switchTab(by: 1)))
        // 输入法组字时仍然交给输入法。
        var composing = Self.searching
        composing.composing = true
        #expect(PanelKeymap.action(for: q, in: composing, shortcuts: shortcuts) == .passThrough)
        // 没录成快捷键的字母照样打进搜索框。
        #expect(action(q, Self.onCards) == .focusSearchThenPassThrough)
    }

    @Test func commandLettersPinCreateEditShowInHistoryAndConvert() {
        func command(_ code: Int, _ character: String) -> PanelKey {
            PanelKey(keyCode: code, command: true, characters: character)
        }
        for context in [Self.onCards, Self.searching] {
            #expect(action(command(kVK_ANSI_P, "p"), context) == .run(.togglePinToTop))
            #expect(action(command(kVK_ANSI_N, "n"), context) == .run(.newText))
            #expect(action(command(kVK_ANSI_E, "e"), context) == .run(.editSelected))
            #expect(action(command(kVK_ANSI_J, "j"), context) == .run(.showInHistory))
            #expect(action(command(kVK_ANSI_T, "t"), context) == .run(.showConversions))
            #expect(action(command(kVK_ANSI_O, "o"), context) == .run(.openSelected))
        }
    }

    @Test func onlyPlainCommandOOpens() {
        // ⇧⌘O、⌥⌘O 不是打开（#51）。
        #expect(action(PanelKey(keyCode: kVK_ANSI_O, command: true, shift: true, characters: "O"), Self.onCards) != .run(.openSelected))
        #expect(action(PanelKey(keyCode: kVK_ANSI_O, command: true, option: true, characters: "ø"), Self.onCards) != .run(.openSelected))
    }

    // MARK: 在卡片标题栏里编辑标题（#33）、拷贝（#35）

    static let editingTitle = PanelContext(focus: .title, queryIsEmpty: true, canUndoDelete: true)
    static let commandR = PanelKey(keyCode: kVK_ANSI_R, command: true, characters: "r")
    static let commandC = PanelKey(keyCode: kVK_ANSI_C, command: true, characters: "c")

    @Test func commandROnCardsEditsTheTitleButNotInTheSearchField() {
        #expect(action(Self.commandR, Self.onCards) == .run(.renameSelected))
        #expect(action(Self.commandR, Self.searching) == .passThrough)
    }

    @Test func returnSavesAndEscapeCancelsTheTitle() {
        #expect(action(PanelKey(keyCode: kVK_Return), Self.editingTitle) == .run(.commitTitle))
        #expect(action(PanelKey(keyCode: kVK_ANSI_KeypadEnter), Self.editingTitle) == .run(.commitTitle))
        #expect(action(PanelKey(keyCode: kVK_Escape), Self.editingTitle) == .run(.cancelTitle))
        var previewShown = Self.editingTitle
        previewShown.previewShown = true
        #expect(action(PanelKey(keyCode: kVK_Escape), previewShown) == .run(.cancelTitle))
    }

    @Test func everyOtherKeyGoesIntoTheTitleField() {
        for key in [
            PanelKey(keyCode: kVK_ANSI_A, characters: "a"), Self.space, Self.left, Self.right,
            PanelKey(keyCode: kVK_UpArrow), PanelKey(keyCode: kVK_DownArrow), Self.commandDelete, Self.commandZ,
            Self.commandC, Self.commandR, PanelKey(keyCode: kVK_ANSI_P, command: true, characters: "p"),
            PanelKey(keyCode: kVK_ANSI_1, command: true, characters: "1"),
        ] {
            #expect(action(key, Self.editingTitle) == .passThrough, "\(key)")
        }
        // 输入法组字时 ↩ 是确认拼音。
        var composing = Self.editingTitle
        composing.composing = true
        #expect(action(PanelKey(keyCode: kVK_Return), composing) == .passThrough)
    }

    @Test func commandCOnCardsCopiesButCopiesTextInTheSearchField() {
        #expect(action(Self.commandC, Self.onCards) == .run(.copySelected))
        #expect(action(Self.commandC, Self.searching) == .passThrough)
        #expect(action(PanelKey(keyCode: kVK_ANSI_C, command: true, shift: true, characters: "c"), Self.onCards) == .passThrough)
    }

    // MARK: 可录制的面板快捷键（#69）

    @Test func customTabShortcutsReplaceCommandArrowsAndRespectSearchEditing() {
        let custom: [PanelShortcutAction: KeyCombo] = [
            .previousTab: KeyCombo(keyCode: kVK_ANSI_LeftBracket, modifiers: [.command]),
            .nextTab: KeyCombo(keyCode: kVK_ANSI_RightBracket, modifiers: [.command]),
            .showConversions: KeyCombo(keyCode: kVK_ANSI_D, modifiers: [.command]),
        ]
        let commandLeftBracket = PanelKey(keyCode: kVK_ANSI_LeftBracket, command: true, characters: "[")
        let commandRightBracket = PanelKey(keyCode: kVK_ANSI_RightBracket, command: true, characters: "]")
        let commandLeft = PanelKey(keyCode: kVK_LeftArrow, command: true, characters: "\u{F702}")
        let commandD = PanelKey(keyCode: kVK_ANSI_D, command: true, characters: "d")
        let commandT = PanelKey(keyCode: kVK_ANSI_T, command: true, characters: "t")

        // 录成 ⌘[ ⌘] 和 ⌘D 后，卡片上和有文字的搜索框里都能切换标签、打开转换菜单；原来的 ⌘T 不再触发。
        #expect(PanelKeymap.action(for: commandLeftBracket, in: Self.onCards, shortcuts: custom) == .run(.switchTab(by: -1)))
        #expect(PanelKeymap.action(for: commandRightBracket, in: Self.searching, shortcuts: custom) == .run(.switchTab(by: 1)))
        #expect(PanelKeymap.action(for: commandD, in: Self.onCards, shortcuts: custom) == .run(.showConversions))
        #expect(PanelKeymap.action(for: commandD, in: Self.searching, shortcuts: custom) == .run(.showConversions))
        #expect(PanelKeymap.action(for: commandT, in: Self.onCards, shortcuts: custom) == .passThrough)

        // 原来的 ⌘← 不再切换标签，按 ← → 的规则移动选择或插入点。
        #expect(PanelKeymap.action(for: commandLeft, in: Self.onCards, shortcuts: custom) == .run(.moveSelection(by: -1)))
        #expect(PanelKeymap.action(for: commandLeft, in: Self.searching, shortcuts: custom) == .passThrough)

        // 清除后都不切换标签。
        #expect(PanelKeymap.action(for: commandLeftBracket, in: Self.onCards, shortcuts: [:]) == .passThrough)
        #expect(PanelKeymap.action(for: commandLeft, in: Self.onCards, shortcuts: [:]) == .run(.moveSelection(by: -1)))

        // 如果录成在搜索框里有编辑含义的组合（如 ⌘A），搜索框有文字时仍交给搜索框。
        let editCombo: [PanelShortcutAction: KeyCombo] = [
            .nextTab: KeyCombo(keyCode: kVK_ANSI_A, modifiers: [.command]),
        ]
        let commandA = PanelKey(keyCode: kVK_ANSI_A, command: true, characters: "a")
        #expect(PanelKeymap.action(for: commandA, in: Self.onCards, shortcuts: editCombo) == .run(.switchTab(by: 1)))
        #expect(PanelKeymap.action(for: commandA, in: Self.searchEmpty, shortcuts: editCombo) == .run(.switchTab(by: 1)))
        #expect(PanelKeymap.action(for: commandA, in: Self.searching, shortcuts: editCombo) == .passThrough)
    }

    /// `@` 候选列表、预览开着时比面板内快捷键先处理的键，录制时也算面板固定按键（Codex 第三轮审查）。
    @Test func keysTheSuggestionsOrThePreviewTakeFirstCountAsFixed() {
        func title(_ keyCode: Int, _ modifiers: KeyCombo.Modifiers) -> String? {
            PanelKeymap.fixedShortcutTitle(for: KeyCombo(keyCode: keyCode, modifiers: modifiers))
        }
        #expect(title(kVK_Tab, [.shift]) == "选中候选项")
        #expect(title(kVK_UpArrow, [.shift]) == "在候选项之间移动")
        #expect(title(kVK_DownArrow, [.shift]) == "在候选项之间移动")
        #expect(title(kVK_Escape, [.shift]) == "关闭预览")
        #expect(title(kVK_Escape, [.command]) == "关闭预览")
        #expect(title(kVK_Space, [.shift]) == "关闭预览")
        #expect(title(kVK_Space, [.option]) == "关闭预览")
        // 按着 ⌘ 的空格、⌃Tab 这些候选列表和预览不处理，可以录。
        #expect(title(kVK_Space, [.command]) == nil)
        #expect(title(kVK_Tab, [.control]) == nil)
        #expect(title(kVK_UpArrow, [.option]) == nil)
    }

    /// 预览多个文件时只有不带 ⇧ 的 ⌥← ⌥→ 换文件：录成面板内快捷键的 ⇧⌥→ 照样执行（Codex 第四轮审查）。
    @Test func shiftOptionArrowsAreLeftToTheRecordedShortcut() {
        var context = Self.onCards
        context.previewShown = true
        context.previewHasSeveralFiles = true
        let optionRight = PanelKey(keyCode: kVK_RightArrow, option: true)
        let shiftOptionRight = PanelKey(keyCode: kVK_RightArrow, shift: true, option: true)
        let custom: [PanelShortcutAction: KeyCombo] = [.nextTab: KeyCombo(keyCode: kVK_RightArrow, modifiers: [.shift, .option])]
        #expect(PanelKeymap.fixedShortcutTitle(for: shiftOptionRight.keyCombo) == nil)
        #expect(PanelKeymap.action(for: optionRight, in: context, shortcuts: custom) == .run(.previewFile(by: 1)))
        #expect(PanelKeymap.action(for: shiftOptionRight, in: context, shortcuts: custom) == .run(.switchTab(by: 1)))
    }
}

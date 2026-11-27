import Foundation

/// 按键组合：虚拟键码（Carbon 的 `kVK_…`，按键的物理位置）加修饰键。全局快捷键用它（#50）。
public struct KeyCombo: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let control = Modifiers(rawValue: 1 << 3)
    }

    public var keyCode: Int
    public var modifiers: Modifiers

    public init(keyCode: Int, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

/// 有全局快捷键的功能（#50、#67）。
public enum GlobalAction: String, CaseIterable, Sendable {
    case panel
    case pasteDecoded
    case pause
    case pasteStack

    public var title: String {
        switch self {
        case .panel: "呼出或收起面板"
        case .pasteDecoded: "解码剪贴板并粘贴"
        case .pause: "暂停或恢复记录"
        case .pasteStack: "开启或退出 Paste Stack"
        }
    }

    /// 没改过时的快捷键。键码是 Carbon 的 `kVK_ANSI_V`（9）和 `kVK_ANSI_C`（8），这里不引入 Carbon。
    public var defaultCombo: KeyCombo {
        switch self {
        case .panel: KeyCombo(keyCode: 9, modifiers: [.command, .shift])
        // 不用 ⌥⌘V：访达用它把拷贝的文件“移到这里”。
        case .pasteDecoded: KeyCombo(keyCode: 9, modifiers: [.command, .option, .control])
        // 不用 ⌥⇧⌘V：很多应用用它“粘贴并匹配样式”。
        case .pause: KeyCombo(keyCode: 9, modifiers: [.command, .shift, .control])
        case .pasteStack: KeyCombo(keyCode: 8, modifiers: [.command, .shift, .control])
        }
    }
}

/// 面板里可以改快捷键的命令（#69）。以后加新的可录制面板命令时，在这里加一项并在 `PanelKeymap` 里映射到对应的命令。
public enum PanelShortcutAction: String, CaseIterable, Sendable {
    case previousTab
    case nextTab
    case showConversions
    /// 选中列表的第一张卡片（#90）。
    case firstCard
    /// 选中整个列表的最后一张卡片，「历史」还没读出来的部分也算（#90）。
    case lastCard
    /// 往前、往后跳一屏（#90）。
    case previousPage
    case nextPage

    public var title: String {
        switch self {
        case .previousTab: "切换到上一个标签"
        case .nextTab: "切换到下一个标签"
        case .showConversions: "打开转换菜单"
        case .firstCard: "选中第一张卡片"
        case .lastCard: "选中最后一张卡片"
        case .previousPage: "往前翻一屏"
        case .nextPage: "往后翻一屏"
        }
    }

    /// 没改过时的快捷键。键码是 Carbon 的 `kVK_ANSI_LeftBracket`（33）、`kVK_ANSI_RightBracket`（30）、
    /// `kVK_ANSI_T`（17）、`kVK_LeftArrow`（123）和 `kVK_RightArrow`（124）。
    /// 切换标签原来是 ⌘← ⌘→（#90 改成 ⌘[ ⌘]，⌘← ⌘→ 给了到开头、末尾）。
    public var defaultCombo: KeyCombo {
        switch self {
        case .previousTab: KeyCombo(keyCode: 33, modifiers: [.command])
        case .nextTab: KeyCombo(keyCode: 30, modifiers: [.command])
        case .showConversions: KeyCombo(keyCode: 17, modifiers: [.command])
        case .firstCard: KeyCombo(keyCode: 123, modifiers: [.command])
        case .lastCard: KeyCombo(keyCode: 124, modifiers: [.command])
        case .previousPage: KeyCombo(keyCode: 123, modifiers: [.option])
        case .nextPage: KeyCombo(keyCode: 124, modifiers: [.option])
        }
    }
}

/// 录下的新组合能不能用（#50、#69）。
///
/// 不限制用哪个键（#83）：单个字母、F 键、只加 ⇧ 的组合都可以。录成会打出字符的键以后，全局快捷键在所有应用里拦下这个键，
/// 面板内快捷键在面板里执行命令、不再输入到搜索框，这是用户自己的选择。只拒绝两个功能抢同一个键的情况。
public enum ShortcutRules {
    /// 全局快捷键的新组合有什么问题，可以用时为 nil。有问题时不保存。
    ///
    /// - Parameters:
    ///   - current: 各个功能现在的快捷键，清除了的不在里面。
    ///   - isReservedBySystem: 是不是系统设置「键盘快捷键」里打开着的组合。
    public static func problem(
        with combo: KeyCombo,
        for action: GlobalAction,
        current: [GlobalAction: KeyCombo],
        isReservedBySystem: (KeyCombo) -> Bool
    ) -> String? {
        if let other = GlobalAction.allCases.first(where: { $0 != action && current[$0] == combo }) {
            return "和「\(other.title)」的快捷键相同"
        }
        if isReservedBySystem(combo) {
            return "系统已经用了这个组合"
        }
        return nil
    }

    /// 面板内快捷键的新组合有什么问题，可以用时为 nil（#69）。有问题时不保存。
    ///
    /// - Parameters:
    ///   - current: 各个面板命令现在的快捷键，清除了的不在里面。
    ///   - fixedTitle: 面板里写死的快捷键占用的功能名（例如「拷贝」），没有占用时为 nil。
    ///   - isReservedBySystem: 是不是系统设置「键盘快捷键」里打开着的组合。
    public static func problem(
        with combo: KeyCombo,
        for action: PanelShortcutAction,
        current: [PanelShortcutAction: KeyCombo],
        fixedTitle: (KeyCombo) -> String?,
        isReservedBySystem: (KeyCombo) -> Bool
    ) -> String? {
        if let other = PanelShortcutAction.allCases.first(where: { $0 != action && current[$0] == combo }) {
            return "和「\(other.title)」的快捷键相同"
        }
        if let used = fixedTitle(combo) {
            return "和面板里的「\(used)」快捷键相同"
        }
        if isReservedBySystem(combo) {
            return "系统已经用了这个组合"
        }
        return nil
    }
}

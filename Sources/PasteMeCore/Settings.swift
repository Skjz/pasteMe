import Foundation

/// 光标（标出选中卡片的发光边框）的样式。
public enum CursorStyle: String, CaseIterable, Sendable {
    /// 光晕缓慢地变强变弱。
    case breathe
    /// 渐变描边沿边框旋转，外面有光晕。
    case flow
}

/// 面板开着时再按一次呼出面板的快捷键要做什么（#70）。
public enum PanelRepeatAction: String, CaseIterable, Sendable {
    /// 切换到下一个 Pinboard；没有 Pinboard 时仍然收起。
    case cyclePinboard
    /// 收起面板。
    case hidePanel
}

/// 自动清除多久以前的历史（#34）。只清除不在 Pinboard 里的条目，按最后一次使用的时间算。
public enum HistoryRetention: String, CaseIterable, Sendable {
    case never
    case day
    case week
    case month
    case quarter
    case year

    /// 保留的天数，`never` 为 nil。
    public var days: Int? {
        switch self {
        case .never: nil
        case .day: 1
        case .week: 7
        case .month: 30
        case .quarter: 90
        case .year: 365
        }
    }

    /// 早于这个时间的条目要清除。`never` 为 nil。
    public func cutoff(now: Date = Date()) -> Date? {
        days.map { now.addingTimeInterval(-Double($0) * 24 * 60 * 60) }
    }
}

/// 用户可以修改的开关，集中定义在这里。应用和 MCP 子进程读写同一个偏好域。
public struct Settings {
    private let defaults: UserDefaults

    /// 不传 `defaults` 时读写这一版的偏好域（`AppVariant.defaultsDomain`）。测试时传入一个独立的 `UserDefaults`。
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? Self.sharedDefaults()
    }

    /// 共享屏幕、录屏和截图时是否显示面板。默认 false，即对其他人隐藏。
    public var showDuringScreenSharing: Bool {
        get { defaults.bool(forKey: Key.showDuringScreenSharing) }
        nonmutating set { defaults.set(newValue, forKey: Key.showDuringScreenSharing) }
    }

    /// 面板上光标的样式。默认呼吸；存的值认不出来时也按呼吸处理。
    public var cursorStyle: CursorStyle {
        get { defaults.string(forKey: Key.cursorStyle).flatMap(CursorStyle.init(rawValue:)) ?? .breathe }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.cursorStyle) }
    }

    /// 面板和浮动窗口用 Liquid Glass 背景（#91，macOS 26 起）。默认 true；关掉后是不透明的背景，
    /// 窗口后面的内容不用实时模糊、折射，渲染开销小一些。
    public var usesLiquidGlass: Bool {
        get { defaults.object(forKey: Key.usesLiquidGlass) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.usesLiquidGlass) }
    }

    /// 面板开着时再按呼出快捷键的行为（#70）。默认切换到下一个 Pinboard，老用户升级后行为不变。
    public var panelRepeatAction: PanelRepeatAction {
        get { defaults.string(forKey: Key.panelRepeatAction).flatMap(PanelRepeatAction.init(rawValue:)) ?? .cyclePinboard }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.panelRepeatAction) }
    }

    /// 用户给来源应用加的别名，键是 bundle id。搜索时和应用的名字一样匹配（`AppNames`）。
    /// 写入时去掉首尾空白、空的和重复的别名，没有别名的应用不保存。
    public var appAliases: [String: [String]] {
        get { defaults.dictionary(forKey: Key.appAliases) as? [String: [String]] ?? [:] }
        nonmutating set {
            var cleaned: [String: [String]] = [:]
            for (bundleID, aliases) in newValue {
                let aliases = AppAlias.parse(aliases.joined(separator: "\n"))
                if !aliases.isEmpty { cleaned[bundleID] = aliases }
            }
            defaults.set(cleaned, forKey: Key.appAliases)
        }
    }

    /// 原样粘贴图片时也附带一个 PNG 文件（#12），和右键菜单里的「以文件粘贴」一样。默认 false：
    /// 有些聊天软件收到文件会当作附件发出去，而不是显示成图片。
    public var pasteImagesAsFiles: Bool {
        get { defaults.bool(forKey: Key.pasteImagesAsFiles) }
        nonmutating set { defaults.set(newValue, forKey: Key.pasteImagesAsFiles) }
    }

    /// 新建（⌘N）、编辑（⌘E）或转换得到的文本立即放进系统剪贴板，关掉面板后可直接 ⌘V 粘贴。默认 true。
    public var copyEditedToClipboard: Bool {
        get { defaults.object(forKey: Key.copyEditedToClipboard) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.copyEditedToClipboard) }
    }

    /// 复制被记录时播放提示音（#25）。默认 false：常驻后台的工具升级后突然开始出声会打扰用户，由用户自己打开。
    public var playsSoundOnRecord: Bool {
        get { defaults.bool(forKey: Key.playsSoundOnRecord) }
        nonmutating set { defaults.set(newValue, forKey: Key.playsSoundOnRecord) }
    }

    /// 复制链接后获取什么（#11）。默认关闭：获取会向对方网站发请求，要用户自己选；
    /// 「只取网站图标」不会打开复制的网址，「完整预览」会，一次性的链接在极少数情况下可能因此失效。
    /// 存的值认不出来时也按关闭处理。
    public var linkPreviewMode: LinkPreviewMode {
        get { defaults.string(forKey: Key.linkPreviewMode).flatMap(LinkPreviewMode.init(rawValue:)) ?? .off }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.linkPreviewMode) }
    }

    /// 自动清除多久以前的历史（#34）。默认不清除：升级后不能自己开始删用户的数据。存的值认不出来时也按不清除处理。
    public var historyRetention: HistoryRetention {
        get { defaults.string(forKey: Key.historyRetention).flatMap(HistoryRetention.init(rawValue:)) ?? .never }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.historyRetention) }
    }

    /// ⌘O 用什么打开文件（#51）。默认是文件自己默认的应用；存的值认不出来时也这样。
    /// 选的应用后来删掉了，打开时按系统默认的方式（`OpenPlan`）。
    public var fileApp: OpenApp {
        get { defaults.string(forKey: Key.fileApp).flatMap(OpenApp.init(rawValue:)) ?? .systemDefault }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.fileApp) }
    }

    /// ⌘O 用什么打开文件夹（#51）。默认访达，规则和 `fileApp` 一样。
    public var folderApp: OpenApp {
        get { defaults.string(forKey: Key.folderApp).flatMap(OpenApp.init(rawValue:)) ?? .systemDefault }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.folderApp) }
    }

    /// 全局快捷键（#50）。没改过时是默认值，清除了是 nil。存的值认不出来时也按默认值处理。
    public func shortcut(for action: GlobalAction) -> KeyCombo? {
        readShortcut(forKey: Key.shortcut(action), defaultCombo: action.defaultCombo)
    }

    /// 改成 `combo`；传 nil 是清除，这个功能就没有全局快捷键。
    public func setShortcut(_ combo: KeyCombo?, for action: GlobalAction) {
        writeShortcut(combo, forKey: Key.shortcut(action))
    }

    /// 恢复默认的快捷键。
    public func resetShortcut(for action: GlobalAction) {
        defaults.removeObject(forKey: Key.shortcut(action))
    }

    /// 面板内快捷键（#69）。没改过时是默认值，清除了是 nil。存的值认不出来时也按默认值处理。
    ///
    /// 没改过的命令跟着新版本的默认值走（#90 把切换标签从 ⌘← ⌘→ 改成了 ⌘[ ⌘]）。用户给别的命令录过的组合正好是
    /// 这个默认值时，用户的设置优先，这个命令没有快捷键。
    public func shortcut(for action: PanelShortcutAction) -> KeyCombo? {
        if defaults.object(forKey: Key.panelShortcut(action)) == nil {
            let taken = PanelShortcutAction.allCases.contains { other in
                other != action && defaults.object(forKey: Key.panelShortcut(other)) != nil
                    && readShortcut(forKey: Key.panelShortcut(other), defaultCombo: other.defaultCombo) == action.defaultCombo
            }
            if taken { return nil }
        }
        return readShortcut(forKey: Key.panelShortcut(action), defaultCombo: action.defaultCombo)
    }

    /// 改成 `combo`；传 nil 是清除。
    public func setShortcut(_ combo: KeyCombo?, for action: PanelShortcutAction) {
        writeShortcut(combo, forKey: Key.panelShortcut(action))
    }

    /// 恢复默认的面板内快捷键。
    public func resetShortcut(for action: PanelShortcutAction) {
        defaults.removeObject(forKey: Key.panelShortcut(action))
    }

    private func readShortcut(forKey key: String, defaultCombo: KeyCombo) -> KeyCombo? {
        guard let stored = defaults.dictionary(forKey: key) else { return defaultCombo }
        // 空的字典表示用户清除了这个快捷键。
        if stored.isEmpty { return nil }
        guard let keyCode = stored["keyCode"] as? Int, let modifiers = stored["modifiers"] as? Int else {
            return defaultCombo
        }
        return KeyCombo(keyCode: keyCode, modifiers: KeyCombo.Modifiers(rawValue: modifiers))
    }

    private func writeShortcut(_ combo: KeyCombo?, forKey key: String) {
        let value: [String: Int] = combo.map { ["keyCode": $0.keyCode, "modifiers": $0.modifiers.rawValue] } ?? [:]
        defaults.set(value, forKey: key)
    }

    /// 每天自动检查一次有没有新版本（ADR 0010）。默认 true：只向 GitHub 查最新的发布，不发送任何内容。
    public var checksForUpdates: Bool {
        get { defaults.object(forKey: Key.checksForUpdates) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.checksForUpdates) }
    }

    /// 自动安装更新（#86）：自动检查查到能安装的新版本时，在后台下载、验签，等 Mac 空闲时装好并重新打开。
    /// 默认 false：替换应用、重新打开要用户自己同意。只有打开了 `checksForUpdates` 时才起作用。
    public var installsUpdatesAutomatically: Bool {
        get { defaults.bool(forKey: Key.installsUpdatesAutomatically) }
        nonmutating set { defaults.set(newValue, forKey: Key.installsUpdatesAutomatically) }
    }

    /// 签名对不上或安装包里的应用不对的版本（#86），自动安装和手动安装时发现的都算。不再自动试它们，用户手动检查时照样提示。
    /// 记几个，不只一个：发布者撤掉较新的版本以后，查到的又是更早被拒绝的那个，它也不能再被推荐、下载。
    /// 加进来用 `refuseAutoInstall(of:)`，只留最近的 `refusedVersionsKept` 个。
    public var refusedAutoInstallVersions: [String] {
        get { defaults.stringArray(forKey: Key.refusedAutoInstallVersions) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Key.refusedAutoInstallVersions) }
    }

    /// 被拒绝的版本记几个。拒绝很少见，更早的那些也不会再被查到。
    public static let refusedVersionsKept = 10

    /// 记下又一个被拒绝的版本，排在最后；已经记着的挪到最后。
    public func refuseAutoInstall(of version: String) {
        let others = refusedAutoInstallVersions.filter { $0 != version }
        refusedAutoInstallVersions = Array((others + [version]).suffix(Self.refusedVersionsKept))
    }

    /// 自动安装被拒绝、还没给用户看警告的版本（#86）：等用户回来时弹，中间退出了下次打开接着等。
    /// 和 `refusedAutoInstallVersions` 分开记：手动安装时被拒绝的版本警告当场弹过，记下它不盖掉另一个版本等着弹的警告。
    public var refusalWarningVersion: String? {
        get { defaults.string(forKey: Key.refusalWarningVersion) }
        nonmutating set { defaults.set(newValue, forKey: Key.refusalWarningVersion) }
    }

    /// 等着弹的警告里被拒绝的原因：安装包里的应用哪里不对。nil 是签名对不上。
    public var refusalWarningReason: String? {
        get { defaults.string(forKey: Key.refusalWarningReason) }
        nonmutating set { defaults.set(newValue, forKey: Key.refusalWarningReason) }
    }

    /// 查到的、还没安装也没跳过的新版本（#85）。`Updater.available` 只在内存里，重启后据此马上再查一次，
    /// 菜单栏的圆点不会消失一天。
    public var availableUpdateVersion: String? {
        get { defaults.string(forKey: Key.availableUpdateVersion) }
        nonmutating set { defaults.set(newValue, forKey: Key.availableUpdateVersion) }
    }

    /// 已经用 Toast 说过「可以更新了」的版本：同一个版本只说一次。
    public var notifiedUpdateVersion: String? {
        get { defaults.string(forKey: Key.notifiedUpdateVersion) }
        nonmutating set { defaults.set(newValue, forKey: Key.notifiedUpdateVersion) }
    }

    /// 自动安装换应用前正在用的版本（#86）。新版本启动时读到它，说一声「已更新到」，然后清掉。
    public var updatedFromVersion: String? {
        get { defaults.string(forKey: Key.updatedFromVersion) }
        nonmutating set { defaults.set(newValue, forKey: Key.updatedFromVersion) }
    }

    /// 上一次成功检查更新的时间，没查过为 nil。
    public var lastUpdateCheck: Date? {
        get { defaults.object(forKey: Key.lastUpdateCheck) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Key.lastUpdateCheck) }
    }

    /// 用户点了「跳过这个版本」的版本号。自动检查不再提示它，手动检查照样提示。
    public var skippedUpdateVersion: String? {
        get { defaults.string(forKey: Key.skippedUpdateVersion) }
        nonmutating set { defaults.set(newValue, forKey: Key.skippedUpdateVersion) }
    }

    /// 辅助功能处理过的签名：授权过的、或者启动时清理过失效条目的 designated requirement（`StaleGrant`，ADR 0011）。
    public var accessibilityRequirement: String? {
        get { defaults.string(forKey: Key.accessibilityRequirement) }
        nonmutating set { defaults.set(newValue, forKey: Key.accessibilityRequirement) }
    }

    /// 改一个应用的别名，其他应用的不变。
    public func setAliases(_ aliases: [String], for bundleID: String) {
        var all = appAliases
        all[bundleID] = aliases
        appAliases = all
    }

    private enum Key {
        static let showDuringScreenSharing = "showDuringScreenSharing"
        static let cursorStyle = "cursorStyle"
        static let usesLiquidGlass = "usesLiquidGlass"
        static let panelRepeatAction = "panelRepeatAction"
        static let appAliases = "appAliases"
        static let pasteImagesAsFiles = "pasteImagesAsFiles"
        static let copyEditedToClipboard = "copyEditedToClipboard"
        static let linkPreviewMode = "linkPreviewMode"
        static let historyRetention = "historyRetention"
        static let playsSoundOnRecord = "playsSoundOnRecord"
        static let fileApp = "fileApp"
        static let folderApp = "folderApp"
        static let checksForUpdates = "checksForUpdates"
        static let lastUpdateCheck = "lastUpdateCheck"
        static let skippedUpdateVersion = "skippedUpdateVersion"
        static let installsUpdatesAutomatically = "installsUpdatesAutomatically"
        static let refusedAutoInstallVersions = "refusedAutoInstallVersions"
        static let updatedFromVersion = "updatedFromVersion"
        static let refusalWarningVersion = "refusalWarningVersion"
        static let availableUpdateVersion = "availableUpdateVersion"
        static let notifiedUpdateVersion = "notifiedUpdateVersion"
        static let refusalWarningReason = "refusalWarningReason"
        static let accessibilityRequirement = "accessibilityRequirement"

        static func shortcut(_ action: GlobalAction) -> String {
            "shortcut." + action.rawValue
        }

        static func panelShortcut(_ action: PanelShortcutAction) -> String {
            "panelShortcut." + action.rawValue
        }
    }

    /// 发布版读写 `io.github.skjz.PasteMe`，其余都读写 `io.github.skjz.PasteMe.dev`（ADR 0009）。
    /// 在应用包里运行时主 bundle id 就是这个偏好域，系统不接受把它当 suite 名（`UserDefaults(suiteName:)` 返回 nil），
    /// 这时 `.standard` 就是它；`swift run`、基准和测试没有这个 bundle id，用 suite（ADR 0006）。
    static func sharedDomain(bundleID: String?) -> (name: String, isStandard: Bool) {
        let name = AppVariant(bundleID: bundleID).defaultsDomain
        return (name, bundleID == name)
    }

    static func sharedDefaults() -> UserDefaults {
        let domain = sharedDomain(bundleID: Bundle.main.bundleIdentifier)
        if domain.isStandard { return .standard }
        return UserDefaults(suiteName: domain.name) ?? .standard
    }
}

import AppKit
import CryptoKit
import Observation
import PasteMeCore

/// 检查更新、安装并重新打开（ADR 0010）。
///
/// 自动检查（`checkIfDue`）在启动后和每小时调用一次，距上次检查满一天才真的去查；查到新版本时不弹窗打断用户，
/// 只显示一次 Toast，菜单栏图标加一个小圆点（#85），菜单栏菜单最前面放「更新到 PasteMe x.y.z…」。手动检查（菜单栏菜单、
/// 设置的「关于」页）直接打开更新窗口（#88），已经是最新时也说一声。用户点了安装才下载：下载、验证签名、换掉应用，
/// 然后退出、由一个小脚本等进程结束后重新打开新的应用。
///
/// 打开了「自动安装更新」（#86）时，自动检查查到能安装的新版本不提示：在后台下载、验签，等 Mac 空闲时（`isIdle`）
/// 装好并重新打开，新版本启动时说一声「已更新到」；一直不空闲时在退出 PasteMe 时装（`installBeforeQuit`）。
@MainActor
@Observable
final class Updater {
    /// 查到的、还没安装也没跳过的新版本。菜单栏菜单据此显示「更新到…」。
    private(set) var available: UpdateRelease? {
        didSet {
            // 记进设置：重启后还没装的话马上再查一次，圆点不会消失一天（#85）。不看有没有变：新启动的进程里它本来就是 nil，
            // 复查发现那一版撤回了时也要清掉记下的版本号，不然每次启动都去查。
            settings.availableUpdateVersion = available?.version.description
            guard available != oldValue else { return }
            onBadgeChange()
        }
    }
    /// 自动安装正在后台下载或等空闲（#86）：这时不提示，菜单栏图标也不加圆点。
    private(set) var isAutoInstalling = false {
        didSet { if isAutoInstalling != oldValue { onBadgeChange() } }
    }
    private(set) var isChecking = false
    private(set) var isInstalling = false
    /// 安装进行到哪一步，更新窗口（`UpdateWindowContent`）据此从介绍换成进度。
    private(set) var step: InstallStep?

    /// 菜单栏图标要不要加小圆点（#85）：有可以安装的新版本，又没有在后台自动安装它。
    var showsBadge: Bool { available != nil && !isAutoInstalling }
    /// `showsBadge` 可能变了，`AppDelegate` 据此换菜单栏图标。
    @ObservationIgnored var onBadgeChange: () -> Void = {}
    /// 自动安装等的空闲（#86）：面板、Paste Stack 都关着，没有还在后台算的转换（`busy`，例如大文件的哈希，
    /// 收起面板后还在算），`idleThreshold` 以上没有键盘鼠标操作。粘贴都在面板开着时或者刚按过键时发生，不另外看。
    /// 暂停记录时（`recordingPaused`）也不算：暂停的期限只在这个进程里，重新打开后会马上恢复记录，用户回来复制的东西就记下了。
    nonisolated static func isIdle(
        panelVisible: Bool, pasteStackActive: Bool, recordingPaused: Bool = false, busy: Bool, secondsSinceInput: TimeInterval
    ) -> Bool {
        !panelVisible && !pasteStackActive && !recordingPaused && !busy && secondsSinceInput >= idleThreshold
    }

    /// 多久没有键盘鼠标操作算空闲。
    nonisolated static let idleThreshold: TimeInterval = 5 * 60

    /// Mac 现在空闲、可以换应用重新打开了吗（#86），`AppDelegate` 按 `isIdle(panelVisible:…)` 接上。
    @ObservationIgnored var isIdle: () -> Bool = { false }
    /// 用户在电脑前：`since` 以后有过键盘鼠标操作。自动安装失败的警告、「已更新到」都等到这时再弹，不在用户离开时弹。
    /// `AppDelegate` 按 `isBack(secondsSinceInput:since:)` 接上。
    @ObservationIgnored var userIsBack: (_ since: Date) -> Bool = { _ in true }
    /// 「已更新到」从新版本启动时开始等用户回来；失败的警告从启动或被拒绝时开始等。分开记：后来的拒绝不推迟「已更新到」。
    @ObservationIgnored private var announcementSince = Date()
    @ObservationIgnored private var warningSince = Date()
    /// 弹出提示框、等用户点完。测试换掉它，不弹窗、只记下内容。
    @ObservationIgnored var runAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse = { alert in
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }

    /// 从 `since` 起有过键盘鼠标操作。只看最近几秒的话，用户点了一下就开始读东西，会一直被当作不在；
    /// 只看一个固定的时间窗口的话，用户离开前的最后几下也会被当作回来了。
    nonisolated static func isBack(secondsSinceInput: TimeInterval, since: Date, now: Date = Date()) -> Bool {
        secondsSinceInput < now.timeIntervalSince(since)
    }
    /// 等空闲时每隔多久看一次。测试设成 nil，自己调用 `tick()`。
    @ObservationIgnored var idleCheckInterval: TimeInterval? = 30

    enum InstallStep: Equatable {
        /// 正在下载 DMG：已经读到的字节数、总大小（服务器没给时为 nil）。
        case downloading(received: Int64, total: Int64?)
        /// 下载完了，正在检查安装包里的应用（换不了应用、只把安装包交给用户时）。
        case checking
        /// 下载完了，正在验证、挂载、换应用。这一步不能取消。
        case installing
    }

    /// 自动安装下载好、验过签名、等空闲时安装的安装包（#86）。`download.sha256` 是从验过签名的那份数据算的：
    /// 等空闲的这段时间里只留着文件，安装前再算一次，对不上就不装。
    struct PendingInstall {
        let release: UpdateRelease
        let download: VerifiedDownload
        let directory: URL
    }

    /// 下载、换应用、重新打开这几件事。测试换掉它们，不联网、不碰应用。
    struct Actions {
        /// 下载 DMG 和签名，验过签名后写进目录，返回 DMG 的位置和验签时那份数据的 SHA-256。
        var download: @MainActor (UpdateRelease, URL, @escaping @Sendable (Int64, Int64?) -> Void) async throws -> VerifiedDownload
        /// 在后台线程上从 DMG 里取出应用、检查、换掉正在运行的应用。
        var install: @Sendable (URL, AppVersion) throws -> Void
        /// 只检查 DMG 里的应用，不换（「下载安装包」）。
        var inspect: @Sendable (URL, AppVersion) throws -> Void
        /// 发布页上的「这一版的变化」（#88）。
        var whatsNew: @MainActor (UpdateRelease) async -> WhatsNew?
        /// 换好应用以后退出、重新打开新的。`interactive` 为 false（自动安装，用户可能不在）时，
        /// 重新打开用的脚本启动不了就只记日志、不退出、不弹窗，下次打开就是新版本。
        var relaunch: @MainActor (_ interactive: Bool) -> Void
        /// 这台 Mac 上换不了应用的原因，能换时为 nil。
        var unavailableReason: @MainActor () -> String?
        /// 应用在「应用程序」文件夹里（`/Applications` 或 `~/Applications`）。只有这时才自动安装：
        /// 从「下载」文件夹打开的副本虽然换得了，#86 要求照旧只提示。
        var isInApplicationsFolder: @MainActor () -> Bool
        /// 磁盘上这个应用现在的版本。用户可能在等自动安装的时候自己装了更新的版本，这时不能拿待装的旧版本把它换回去。
        var installedVersion: @MainActor () -> AppVersion?
    }

    /// 正在进行的检查，测试等它结束。
    @ObservationIgnored private(set) var checking: Task<Void, Never>?
    /// 最近开始的后台下载或安装（#86），测试等它结束。
    @ObservationIgnored private(set) var autoTask: Task<Void, Never>?
    /// 正在后台下载的版本和任务。关掉自动安装、查到更新的版本时取消它。
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var downloadingVersion: AppVersion?
    /// 每开始或取消一次后台下载加一：被取消的、旧的下载晚完成时，认出来不再改状态。
    @ObservationIgnored private var downloadGeneration = 0
    /// 正在换应用的自动安装。退出时要等它做完，不能换到一半退出。
    @ObservationIgnored private var autoInstallTask: Task<Void, Never>?
    /// 更新窗口介绍的是哪个版本、正在为哪个版本取「这一版的变化」。
    @ObservationIgnored private var windowVersion: AppVersion?
    @ObservationIgnored private var offerVersion: AppVersion?
    @ObservationIgnored private(set) var pending: PendingInstall?
    /// 已经换成了这个版本，等空闲时重新打开（#86）：安装的途中用户回来了，不在用户眼前重启。
    @ObservationIgnored private var awaitingRelaunch: UpdateRelease?
    var installedAwaitingRelaunch: Bool { awaitingRelaunch != nil }
    /// 正在退出（`installBeforeQuit`）：正在换应用的那个任务做完以后不再重新打开。
    @ObservationIgnored private var isQuitting = false
    /// 刚由自动安装换成了这个版本，等用户回来时说一声「已更新到」。
    @ObservationIgnored private(set) var pendingAnnouncement: AppVersion?
    @ObservationIgnored private(set) var installTask: Task<Void, Never>?
    @ObservationIgnored private var offerTask: Task<Void, Never>?
    @ObservationIgnored private var window: UpdateWindow?
    @ObservationIgnored private var idleTimer: Timer?

    @ObservationIgnored private let settings: Settings
    /// 查最新的发布。测试替换它，不联网。
    @ObservationIgnored private let latest: @MainActor () async throws -> UpdateRelease?
    @ObservationIgnored private var actions: Actions
    @ObservationIgnored private let current: AppVersion?
    @ObservationIgnored private let variant: AppVariant
    @ObservationIgnored private let toast: Toast

    init(
        settings: Settings,
        toast: Toast,
        client: UpdateClient = UpdateClient(),
        installer: UpdateInstaller = UpdateInstaller(app: Bundle.main.bundleURL),
        current: AppVersion? = .current,
        variant: AppVariant = .current,
        actions: Actions? = nil,
        latest: (@MainActor () async throws -> UpdateRelease?)? = nil
    ) {
        self.settings = settings
        self.toast = toast
        self.latest = latest ?? { try await client.latest() }
        self.actions = actions ?? Actions(
            download: { release, directory, progress in try await client.downloadVerified(release, into: directory, progress: progress) },
            install: { dmg, version in try installer.install(dmg: dmg, expecting: version) },
            inspect: { dmg, version in try UpdateInstaller.inspect(dmg: dmg, expecting: version) },
            whatsNew: { release in try? await client.whatsNew(for: release) },
            relaunch: { interactive in Updater.relaunch(app: installer.app, interactive: interactive) },
            unavailableReason: { installer.unavailableReason },
            isInApplicationsFolder: { UpdateInstaller.isInApplicationsFolder(installer.app) },
            installedVersion: { installer.installedVersion }
        )
        self.current = current
        self.variant = variant
    }

    /// 自动检查：只有发布版、打开了自动检查、距上次满一天时才查。
    func checkIfDue() {
        guard variant == .release, settings.checksForUpdates, UpdateSchedule.isDue(lastCheck: settings.lastUpdateCheck) else { return }
        checking = Task { await check(manual: false) }
    }

    /// 用户点了「检查更新…」。
    func checkNow() {
        checking = Task { await check(manual: true) }
    }

    private func check(manual: Bool) async {
        guard !isChecking, !isInstalling, let current else {
            if manual, current == nil { inform("没有版本号", "这个 PasteMe 不是打包出来的应用，查不了更新。") }
            return
        }
        isChecking = true
        defer { isChecking = false }
        let release: UpdateRelease?
        do {
            release = try await latest()
            settings.lastUpdateCheck = Date()
        } catch {
            NSLog("PasteMe: 检查更新失败：\(error)")
            if manual { inform("检查更新失败", "连不上 GitHub：\(error.localizedDescription)") }
            return
        }
        // 下载好、等着装的版本不再是查到的这一个（查到了更新的、发布被撤回、签名没了）：不装它。
        // 查到的是同一个能装的版本时不动；自动检查查到更新的会在下面重新下载。
        if let staged = pending?.release.version ?? downloadingVersion,
           release?.version != staged || release?.canInstall != true {
            cancelAutomaticInstall()
        }
        guard let release, release.isWorthOffering(current: current, skipped: settings.skippedUpdateVersion, manual: manual) else {
            available = nil
            if manual { inform("PasteMe \(current) 已经是最新版本", "") }
            return
        }
        // 磁盘上已经是这一版或者更新的了（自动安装换好了在等重启，或者用户自己装了）：不再提示安装，重新打开就是新版本。
        if let onDisk = actions.installedVersion(), onDisk >= release.version {
            available = nil
            if manual { inform("PasteMe \(onDisk) 已经装好了", "重新打开 PasteMe 就是新版本。") }
            return
        }
        // 自动安装时签名或安装包不对的版本（#86）：和没有签名的发布一样，不放进菜单、不加圆点；
        // 手动检查照样打开更新窗口，装的时候照样验签。
        if settings.refusedAutoInstallVersions.contains(release.version.description) {
            available = nil
            if manual { release.canInstall ? offer(release) : warnUnsigned(release) }
            return
        }
        // 没有签名的发布不放进菜单：自动检查不提示，手动检查只警告。
        guard release.canInstall else {
            available = nil
            if manual { warnUnsigned(release) }
            return
        }
        available = release
        if manual {
            offer(release)
        } else if prepareAutomaticInstall(release) {
            installInBackground(release)
        } else if !isAutoInstalling, settings.notifiedUpdateVersion != release.version.description {
            // 同一个版本只说一次；圆点和菜单项一直在。
            settings.notifiedUpdateVersion = release.version.description
            toast.show("PasteMe \(release.version) 可以更新了", detail: "在菜单栏菜单里更新", symbol: "arrow.down.circle")
        }
    }

    /// 打开更新窗口介绍新版本，问要不要安装（#88）。菜单栏菜单的「更新到…」也走这里。
    /// 先取发布页上的「这一版的变化」，取不到时用发布说明里的标题。
    ///
    /// 正在安装时只把进度窗口拿到前面，不重建：重建会把正在显示进度的窗口关掉。介绍同一个版本的窗口开着时也只拿到前面；
    /// 开着的是别的版本时换成这个版本的。「这一版的变化」最多等 5 秒。
    func offer(_ release: UpdateRelease) {
        guard release.canInstall else { return warnUnsigned(release) }
        if let window, isInstalling, window.isVisible {
            window.show()
            return
        }
        if let window, window.isVisible, windowVersion == release.version {
            window.show()
            return
        }
        if offerTask != nil {
            guard offerVersion != release.version else { return }
            offerTask?.cancel()
        }
        offerVersion = release.version
        offerTask = Task {
            let fetch = Task { await actions.whatsNew(release) }
            let timer = Task {
                try? await Task.sleep(for: .seconds(5))
                fetch.cancel()
            }
            let fetched = await fetch.value
            timer.cancel()
            guard !Task.isCancelled else { return }
            offerTask = nil
            offerVersion = nil
            if let window, isInstalling, window.isVisible {
                window.show()
                return
            }
            window?.close()
            let changes = fetched ?? WhatsNew.titles(fromReleaseNotes: release.notes)
            let window = UpdateWindow(
                updater: self,
                offer: UpdateOffer(release: release, current: current, changes: changes, unavailableReason: installReason(release))
            )
            self.window = window
            windowVersion = release.version
            window.show()
        }
    }

    /// 更新窗口里点了「安装并重新打开」或「下载安装包」：同一个窗口换成进度。
    func startInstall(_ release: UpdateRelease) {
        // `isInstalling` 要等任务开始跑才设上，连点两下时靠 `installTask` 挡住第二个。
        guard !isInstalling, installTask == nil else { return }
        installTask = Task { await install(release, replacing: installReason(release) == nil) }
    }

    /// 「跳过这个版本」：自动检查不再提示它，菜单栏的圆点和菜单项去掉。
    func skip(_ release: UpdateRelease) {
        settings.skippedUpdateVersion = release.version.description
        if available?.version == release.version { available = nil }
        // 还在下载的话，下载完时 `stillWanted` 会丢掉它。
        if let pending, pending.release.version == release.version {
            discard(pending)
            self.pending = nil
            isAutoInstalling = false
        }
        // 已经换好、在等重启的也不重启了，下次打开就是它。回到普通的提示，之后的版本照常显示圆点。
        if awaitingRelaunch?.version == release.version {
            awaitingRelaunch = nil
            isAutoInstalling = false
        }
    }

    /// 发布里没有签名：可能不是发布者传的（拿到 GitHub 发布权限的人故意不传 `.sig`），所以不给下载页面，
    /// 免得用户手动装上、在「隐私与安全性」里点「仍要打开」绕过校验。只有手动检查会走到这里。
    private func warnUnsigned(_ release: UpdateRelease) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "PasteMe \(release.version) 没有通过签名校验"
        alert.informativeText = "这次发布缺少发布者的签名，可能不是 PasteMe 的发布者传上去的。请不要下载安装它，等下一个版本，或者到 GitHub Issues 反馈。现在用的 PasteMe 不受影响。"
        alert.addButton(withTitle: "好")
        alert.addButton(withTitle: "跳过这个版本")
        if runAlert(alert) == .alertSecondButtonReturn {
            skip(release)
        }
    }

    /// 这台 Mac 上换不了应用的原因，能换时为 nil。这时只下载、验签，把安装包交给用户手动安装。
    private func installReason(_ release: UpdateRelease) -> String? {
        if variant != .release { return "开发版不自动更新" }
        return actions.unavailableReason()
    }

    /// 下载并验签。`replacing` 时换掉应用、重新打开；否则检查过 DMG 里的应用后放进「下载」文件夹打开。
    ///
    /// 失败时都不给发布页：发布页上的文件没有一个是验过的，让用户去手动下载等于绕过签名。
    private func install(_ release: UpdateRelease, replacing: Bool) async {
        guard !isInstalling else {
            // 自动安装抢在前面开始了，这次什么都没做：也要清掉 `installTask`，不然之后点安装都没反应。
            installTask = nil
            return
        }
        isInstalling = true
        step = .downloading(received: 0, total: nil)
        defer {
            isInstalling = false
            step = nil
            installTask = nil
        }
        var verified = false
        do {
            let directory = try Self.makeDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let dmg = try await actions.download(release, directory) { received, total in
                Task { @MainActor [weak self] in self?.downloaded(received, of: total) }
            }.file
            // 读完、验签、写盘的那一刻点了取消：下载照样返回了，这里接着认取消，不往下装。
            try Task.checkCancellation()
            verified = true
            guard replacing else {
                // 和自动替换一样，先看 DMG 里的应用对不对（bundle id、版本和 tag 一样、codesign），再交给用户。
                step = .checking
                let version = release.version
                let inspect = actions.inspect
                try await Task.detached { try inspect(dmg, version) }.value
                let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let kept = try VerifiedDMG.keep(dmg, in: downloads)
                window?.close()
                NSWorkspace.shared.open(kept)
                return
            }
            step = .installing
            let install = actions.install
            try await Task.detached { try install(dmg, release.version) }.value
        } catch is CancellationError {
            window?.close()
            return
        } catch let error as UpdateError where Self.isRefusal(error) {
            window?.close()
            refuseByHand(release)
            warn(version: release.version.description, reason: Self.refusalReason(error))
            return
        } catch {
            // 网络、挂载、拷贝、替换出错。不给发布页：手动安装只能走「下载安装包」，它总是先验签、再查内容。
            window?.close()
            NSLog("PasteMe: 更新失败：\(error)")
            inform(verified ? "没有装上 PasteMe \(release.version)" : "没有下载完 PasteMe \(release.version)",
                   "\(error)。现在用的 PasteMe 没有变，稍后再试一次。")
            return
        }
        actions.relaunch(true)
    }

    /// 签名对不上，或者签名对、里面的应用不对（比如拿一个旧版本的签名包顶着新的 tag）：不安装，也不再自动试。
    private static func isRefusal(_ error: UpdateError) -> Bool {
        switch error {
        case .badSignature, .unexpectedApp: true
        default: false
        }
    }

    /// 签名不对时为 nil，安装包里的应用不对时是原因。
    private static func refusalReason(_ error: UpdateError) -> String? {
        if case .unexpectedApp(let reason) = error { return reason }
        return nil
    }

    /// 签名只覆盖这一个文件，发布页上的别的文件没签过，所以也不给发布页。`reason` 为 nil 是签名对不上。
    private func warn(version: String, reason: String?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if let reason {
            alert.messageText = "PasteMe \(version) 的安装包不对"
            alert.informativeText = "\(reason)，没有安装。请不要手动下载安装这一版。现在用的 PasteMe 没有变。"
        } else {
            alert.messageText = "PasteMe \(version) 没有通过签名校验"
            alert.informativeText = "下载的安装包和发布者的签名对不上，没有安装。它可能被人换过，请不要手动下载安装这一版。现在用的 PasteMe 没有变。"
        }
        _ = runAlert(alert)
    }

    /// 手动安装时签名或安装包不对：刚告诉用户不要装这一版，后台下好的同一版也不能再装；自动检查也不再提示、不再下载它。
    /// 警告刚弹过：等着弹的就是这一版的话不再弹第二次；别的版本等着弹的警告留着。
    private func refuseByHand(_ release: UpdateRelease) {
        if pending?.release.version == release.version || downloadingVersion == release.version {
            cancelAutomaticInstall()
        }
        if available?.version == release.version { available = nil }
        let version = release.version.description
        settings.refuseAutoInstall(of: version)
        if settings.refusalWarningVersion == version {
            settings.refusalWarningVersion = nil
            settings.refusalWarningReason = nil
        }
    }

    /// 进度是从后台一条条送回主线程的，只往前走，晚到的旧进度不用。
    private func downloaded(_ received: Int64, of total: Int64?) {
        guard case .downloading(let shown, _) = step, received >= shown else { return }
        step = .downloading(received: received, total: total)
    }

    /// 更新窗口里点了取消或关掉了窗口。只有下载时能取消，开始换应用以后不行。
    func cancelInstall() {
        guard case .downloading = step else { return }
        installTask?.cancel()
    }

    // MARK: - 自动安装（#86）

    /// 自动检查查到的版本能不能在后台装：打开了开关、应用在「应用程序」文件夹里而且换得了、不是自动装失败过的版本，
    /// 也没有已经换好、在等重启的。和正在下载或等着装的版本不一样的，`check` 已经先把那一个取消了（`cancelAutomaticInstall`）；
    /// 剩下的是同一个版本，不重下。
    private func prepareAutomaticInstall(_ release: UpdateRelease) -> Bool {
        guard stillWanted(release), installReason(release) == nil, actions.isInApplicationsFolder(),
              awaitingRelaunch == nil, autoInstallTask == nil
        else { return false }
        if let staged = pending?.release.version ?? downloadingVersion {
            guard release.version > staged else { return false }
            cancelAutomaticInstall()
        }
        return true
    }

    /// 下载好了、要装之前再问一次：用户可能在这期间关掉了自动安装或自动检查，或者跳过了这个版本。
    private func stillWanted(_ release: UpdateRelease) -> Bool {
        let version = release.version.description
        return settings.checksForUpdates && settings.installsUpdatesAutomatically
            && settings.skippedUpdateVersion != version
            && !settings.refusedAutoInstallVersions.contains(version)
    }

    /// 在后台下载、验签，不开窗口、不提示，下载好以后等空闲。
    private func installInBackground(_ release: UpdateRelease) {
        isAutoInstalling = true
        downloadGeneration += 1
        let generation = downloadGeneration
        downloadingVersion = release.version
        let task = Task {
            let directory: URL
            do {
                directory = try Self.makeDirectory()
            } catch {
                finishDownload(generation, release, failure: error)
                return
            }
            do {
                let download = try await actions.download(release, directory) { _, _ in }
                // 下载途中被取消（关掉了开关、查到了更新的版本）或者不想要了：丢掉，不改别的状态。
                guard generation == downloadGeneration, stillWanted(release) else {
                    try? FileManager.default.removeItem(at: directory)
                    finishDownload(generation, release, failure: nil)
                    return
                }
                pending = PendingInstall(release: release, download: download, directory: directory)
                downloadingVersion = nil
                downloadTask = nil
                startIdleChecks()
            } catch {
                try? FileManager.default.removeItem(at: directory)
                finishDownload(generation, release, failure: error)
            }
        }
        downloadTask = task
        autoTask = task
    }

    /// 后台下载没有留下安装包。是被取消、被更新的下载顶替的，什么都不改；否则回到普通的提示，失败的按规则处理。
    private func finishDownload(_ generation: Int, _ release: UpdateRelease, failure: Error?) {
        guard generation == downloadGeneration else { return }
        downloadingVersion = nil
        downloadTask = nil
        if let failure {
            autoInstallFailed(release, failure)
        } else {
            isAutoInstalling = false
        }
    }

    /// 用户关掉了自动安装（或自动检查），或者要换成更新的版本：取消正在进行的下载，丢掉已经下好的安装包，
    /// 已经换好、在等重启的也不再重启（下次打开 PasteMe 就是新版本）。回到普通的提示，菜单栏出现圆点。
    /// 正在换应用的那一步停不下来，做完以后按 `stillWanted` 决定要不要重启。
    func cancelAutomaticInstall() {
        downloadGeneration += 1
        downloadTask?.cancel()
        downloadTask = nil
        downloadingVersion = nil
        if let pending {
            discard(pending)
            self.pending = nil
        }
        awaitingRelaunch = nil
        isAutoInstalling = false
    }

    /// 失败时不在用户离开时弹窗。签名、安装包不对：记住这个版本不再自动试、自动检查也不再提示它，
    /// 警告存进设置，等用户回来再弹（中间退出了，下次打开接着等）。
    /// 其余的（网络、挂载、替换）只记日志，下次自动检查时再试；菜单栏照样有圆点，用户可以手动安装。
    /// 用户已经不想要这个版本了（关掉了开关、跳过了它）时什么都不记。
    private func autoInstallFailed(_ release: UpdateRelease, _ error: Error) {
        isAutoInstalling = false
        guard stillWanted(release) else { return }
        if let error = error as? UpdateError, Self.isRefusal(error) {
            refuse(release.version.description, reason: Self.refusalReason(error))
        } else {
            NSLog("PasteMe: 自动安装更新失败，下次自动检查时再试：\(error)")
        }
    }

    private func refuse(_ version: String, reason: String?) {
        remember(refused: version, reason: reason)
        warningSince = Date()
        if available?.version.description == version { available = nil }
        startIdleChecks()
    }

    /// 自动安装时被拒绝：不再自动试这一版，警告存着等用户回来。等着弹的警告只有一条，后来被拒绝的版本换掉它：
    /// 查到的总是最新的发布，后来的这一版更要紧。
    private func remember(refused version: String, reason: String?) {
        settings.refuseAutoInstall(of: version)
        settings.refusalWarningVersion = version
        settings.refusalWarningReason = reason
    }

    /// 启动时接着上次没做完的事：没说的「已更新到」、没弹的警告、上次查到还没装的新版本。
    /// 说话和弹窗都等用户在电脑前（`tick()`）；还没装的新版本马上再查一次，不等一天，菜单栏的圆点接着在。
    func resumeAfterLaunch() {
        announcementSince = Date()
        warningSince = Date()
        if let from = settings.updatedFromVersion {
            if let current, let previous = AppVersion(from), current > previous {
                pendingAnnouncement = current
            } else {
                // 版本没变：退出时安装超时、或者没装上。
                settings.updatedFromVersion = nil
            }
        }
        if let known = settings.availableUpdateVersion.flatMap(AppVersion.init) {
            if variant == .release, settings.checksForUpdates, let current, known > current {
                // 这次没查成（断网）时不等一天：下一次每小时的自动检查接着查。查成了会重新记下时间。
                settings.lastUpdateCheck = nil
                checking = Task { await check(manual: false) }
            } else {
                settings.availableUpdateVersion = nil
            }
        }
        if pendingAnnouncement != nil || settings.refusalWarningVersion != nil {
            tick()
            startIdleChecks()
        }
    }

    /// 每隔一会儿看一次：用户回来了就说「已更新到」、弹出等着的警告；Mac 空闲了就装好下载好的版本，或者重新打开已经换好的。
    /// 「已更新到」真的说出来以后才清掉记下的旧版本号，中间退出了下次打开接着等。
    func tick() {
        if let version = pendingAnnouncement, userIsBack(announcementSince) {
            pendingAnnouncement = nil
            settings.updatedFromVersion = nil
            announce(version)
        }
        if let version = settings.refusalWarningVersion, userIsBack(warningSince) {
            let reason = settings.refusalWarningReason
            settings.refusalWarningVersion = nil
            settings.refusalWarningReason = nil
            warn(version: version, reason: reason)
        }
        if let staged = pending?.release ?? awaitingRelaunch, !stillWanted(staged) {
            cancelAutomaticInstall()
        }
        // 正在检查时不装：查回来的结果可能作废这个待装的版本（`check`）。手动安装排着队时也不装。
        if autoInstallTask == nil, installTask == nil, !isInstalling, !isChecking, isIdle() {
            if awaitingRelaunch != nil {
                awaitingRelaunch = nil
                actions.relaunch(false)
                relaunchDidNotQuit()
            } else if pending != nil {
                installPending()
            }
        }
        if pending == nil, awaitingRelaunch == nil, pendingAnnouncement == nil, settings.refusalWarningVersion == nil {
            idleTimer?.invalidate()
            idleTimer = nil
        }
    }

    private func startIdleChecks() {
        guard idleTimer == nil, let interval = idleCheckInterval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    /// 磁盘上的应用已经和待装的一样新或者更新（用户自己装了）：不装，免得把它换回旧版本。
    private func isAlreadyInstalled(_ pending: PendingInstall) -> Bool {
        guard let onDisk = actions.installedVersion() else { return false }
        return onDisk >= pending.release.version
    }

    /// 安装前核对文件、再换应用，都在后台线程上做：安装包最大 200 MB，算 SHA-256 也不能占着主线程。
    private nonisolated static func verifyAndInstall(
        _ pending: PendingInstall,
        with install: @escaping @Sendable (URL, AppVersion) throws -> Void
    ) throws {
        guard try pending.download.isUnchanged() else {
            throw UpdateError.commandFailed("安装包在等待安装时被改过")
        }
        try install(pending.download.file, pending.release.version)
    }

    /// 空闲时换应用。换应用前先记下正在用的版本，新版本启动时据此说「已更新到」；换完再看一次：还空闲、还想要才重启，
    /// 用户在这期间回来了就等下次空闲，关掉了自动安装就不重启（下次打开就是新版本）。
    private func installPending() {
        guard let pending else { return }
        self.pending = nil
        if isAlreadyInstalled(pending) {
            discard(pending)
            isAutoInstalling = false
            available = nil
            return
        }
        isInstalling = true
        settings.updatedFromVersion = current?.description
        let install = actions.install
        let task = Task {
            defer {
                isInstalling = false
                autoInstallTask = nil
            }
            do {
                try await Task.detached { try Self.verifyAndInstall(pending, with: install) }.value
                discard(pending)
            } catch {
                discard(pending)
                settings.updatedFromVersion = nil
                autoInstallFailed(pending.release, error)
                return
            }
            // 磁盘上已经是这一版了：菜单不再提示安装它。
            if available?.version == pending.release.version { available = nil }
            // 用户在等它做完好退出：不重新打开，下次打开就是新版本。换的途中跳过了这一版、关掉了开关：也不重新打开，
            // 回到普通的提示，之后的版本照常有圆点。
            guard stillWanted(pending.release), !isQuitting else {
                isAutoInstalling = false
                return
            }
            if isIdle() {
                // 先认为装完了再重启：重启会调用 `NSApp.terminate`，退出时（`needsTimeBeforeQuit`）不能还看到这个任务，
                // 不然它要等自己做完，一直等到超时。
                isInstalling = false
                autoInstallTask = nil
                actions.relaunch(false)
                relaunchDidNotQuit()
            } else {
                awaitingRelaunch = pending.release
                startIdleChecks()
            }
        }
        autoInstallTask = task
        autoTask = task
    }

    /// 有下载好、还没装的安装包。
    var hasPendingInstall: Bool { pending != nil }

    /// 退出前要不要先等一会儿：有下载好的安装包要装，或者正在换应用（换到一半退出，应用可能就坏了）。
    /// 正在检查时不装下载好的（见 `installBeforeQuit`）。
    var needsTimeBeforeQuit: Bool { (pending != nil && !isChecking) || autoInstallTask != nil }

    /// 要退出了（`applicationShouldTerminate` 里马上调用）：正在换应用的任务做完以后不再重新打开。
    /// 不等 `installBeforeQuit` 开始跑再记：系统让 PasteMe 退出时，排在它前面的安装任务可能先接着跑。
    func willQuit() {
        isQuitting = true
    }

    /// 退出 PasteMe 时：正在换应用的等它做完；下载好了却一直没有空闲的现在装上，下次打开就是新版本。
    /// 在后台做，最多等 `timeout` 秒，挂载卡住时也不会让 PasteMe 一直退不出去。
    func installBeforeQuit(timeout: TimeInterval = 60) async {
        isQuitting = true
        if let running = autoInstallTask {
            if await !Self.wait(for: running, timeout: timeout) {
                NSLog("PasteMe: 退出时等安装更新超过 \(Int(timeout)) 秒，先退出")
            }
            return
        }
        // 正在检查时不装下载好的：查回来的结果可能不再给出它（发布被撤回、签名没了）。下次打开会再查、再下载。
        guard let pending, !isInstalling, !isChecking else { return }
        guard stillWanted(pending.release) else {
            cancelAutomaticInstall()
            return
        }
        self.pending = nil
        if isAlreadyInstalled(pending) {
            discard(pending)
            return
        }
        isInstalling = true
        defer { isInstalling = false }
        settings.updatedFromVersion = current?.description
        let install = actions.install
        let result = await Self.run(timeout: timeout) { try Self.verifyAndInstall(pending, with: install) }
        switch result {
        case .success?:
            discard(pending)
        case .failure(let error)?:
            discard(pending)
            settings.updatedFromVersion = nil
            if let error = error as? UpdateError, Self.isRefusal(error) {
                remember(refused: pending.release.version.description, reason: Self.refusalReason(error))
            } else {
                NSLog("PasteMe: 退出时安装更新失败：\(error)")
            }
        case nil:
            // 超时：装到哪一步不知道。`updatedFromVersion` 留着，下次打开时版本没变就不会说「已更新到」。
            NSLog("PasteMe: 退出时安装更新超过 \(Int(timeout)) 秒，先退出")
        }
    }

    /// 等 `task` 做完，最多等 `timeout` 秒，做完了返回 true。计时用 GCD，不排在 Swift 并发的线程池里。
    private nonisolated static func wait(for task: Task<Void, Never>, timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task {
                await task.value
                once.resume(true)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                once.resume(false)
            }
        }
    }

    /// 在 GCD 的后台队列上做会阻塞的 `work`，最多等 `timeout` 秒；超时返回 nil，`work` 留在后台接着做。
    /// 不放进 Swift 并发的线程池：挂载卡住时会一直占着一个线程，线程池满了连计时都排不上。
    private nonisolated static func run(
        timeout: TimeInterval,
        _ work: @escaping @Sendable () throws -> Void
    ) async -> Result<Void, Error>? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                once.resume(Result { try work() })
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                once.resume(nil)
            }
        }
    }

    /// 「已更新到」：点它打开这一版的发布页。
    private func announce(_ version: AppVersion) {
        let page = URL(string: "https://github.com/Skjz/pasteMe/releases/tag/v\(version)")!
        toast.show("已更新到 PasteMe \(version)", detail: "点这里看这一版的发布说明", symbol: "checkmark.circle") {
            NSWorkspace.shared.open(page)
        }
    }

    #if DEBUG
    /// 看外观用（`PASTEME_FAKE_UPDATE=1`）：假装查到了 0.4.0，菜单栏图标加圆点，「更新到…」打开更新窗口，
    /// 变化取应用里的 `WhatsNew.json`。点安装时下载直接失败，不联网，不会装上任何东西。
    func pretendAvailable() {
        // 地址是 `.invalid` 的；下载也换掉，直接失败，配了代理时也不会把请求发出去。
        let page = URL(string: "https://pasteme.invalid/PasteMe-0.4.0.dmg")!
        actions.download = { _, _, _ in throw URLError(.cannotFindHost) }
        actions.whatsNew = { _ in
            Bundle.main.url(forResource: "WhatsNew", withExtension: "json")
                .flatMap { try? Data(contentsOf: $0) }
                .flatMap(WhatsNew.parse)
        }
        available = UpdateRelease(version: AppVersion("0.4.0")!, notes: "", page: page, dmg: page, signature: page)
    }
    #endif

    private func discard(_ pending: PendingInstall) {
        try? FileManager.default.removeItem(at: pending.directory)
    }

    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PasteMe-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 自动安装换好应用、`relaunch` 却回来了：重新打开用的 shell 没启动起来，PasteMe 不退出、接着运行，下次打开就是新版本。
    /// 不再算正在自动安装，之后查到的版本照常有圆点和提示。退出流程等着时（`.terminateLater`）回来也一样，那时没有要提示的版本。
    private func relaunchDidNotQuit() {
        isAutoInstalling = false
    }

    /// 应用已经换成新的了：交给一个等这个进程结束的 shell 去打开它，然后退出。shell 启动不了时：用户点的安装（`interactive`）
    /// 弹窗说一声再退出；自动安装只记日志、不退出，用户可能不在电脑前，下次打开就是新版本。shell 启动以后 `open` 失败的话，
    /// PasteMe 已经退出了，这里不知道，要用户自己打开，打开的就是新版本。
    private static func relaunch(app: URL, interactive: Bool) {
        let script = "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
        do {
            try process.run()
        } catch {
            guard interactive else {
                NSLog("PasteMe: 已经装好更新，重新打开失败，下次打开就是新版本：\(error)")
                return
            }
            let alert = NSAlert()
            alert.messageText = "PasteMe 已经更新"
            alert.informativeText = "请手动重新打开 PasteMe。"
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    private func inform(_ message: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        _ = runAlert(alert)
    }
}

/// 一个 continuation 只能恢复一次：先做完的那个恢复它，后到的什么都不做。
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
